mod provider_support;

use betterchat_companion::{
    credentials::Secret,
    providers::{
        Discord, IncomingReply, OutgoingMessage, ProviderError, Receipt, Service, Slack, Telegram,
    },
};
use futures_util::{SinkExt, StreamExt};
use provider_support::{Step, Task, http};
use serde_json::{Value, json};
use std::time::Duration;
use tokio::net::{TcpListener, TcpStream};
use tokio_tungstenite::{WebSocketStream, tungstenite::Message};

fn secret(value: &str) -> Secret {
    Secret::new(value.to_owned())
}
fn outgoing(conversation: &str, text: &str) -> OutgoingMessage {
    OutgoingMessage {
        conversation: conversation.to_owned(),
        text: text.to_owned(),
        idempotency_key: "operation-123".to_owned(),
    }
}
async fn ws_send(socket: &mut WebSocketStream<TcpStream>, value: Value) {
    socket
        .send(Message::Text(value.to_string().into()))
        .await
        .unwrap();
}
async fn ws_read(socket: &mut WebSocketStream<TcpStream>) -> Value {
    loop {
        match socket.next().await.unwrap().unwrap() {
            Message::Text(text) => return serde_json::from_str(&text).unwrap(),
            Message::Ping(_) | Message::Pong(_) => socket.flush().await.unwrap(),
            frame => panic!("unexpected frame {frame:?}"),
        }
    }
}

#[tokio::test]
async fn discord_posts_safe_content_with_duplicate_suppression_and_exact_ids() {
    let fixture = http(vec![
        Step::new(
            "GET",
            "/users/@me",
            json!({"id":"9007199254740993","bot":true}),
        )
        .auth("Bot fixture-discord"),
        Step::new(
            "POST",
            "/channels/9007199254740995/messages",
            json!({"id":"9007199254740997"}),
        )
        .auth("Bot fixture-discord")
        .check(|body| {
            // Discord Message Resource, Allowed Mentions and Message Flags.
            assert_eq!(body["allowed_mentions"]["parse"], json!([]));
            assert_eq!(body["allowed_mentions"]["replied_user"], false);
            for list in ["roles", "users"] {
                assert!(
                    body["allowed_mentions"][list]
                        .as_array()
                        .is_none_or(Vec::is_empty)
                );
            }
            assert_ne!(body["flags"].as_u64().unwrap() & (1 << 2), 0);
            assert!(!body["content"].as_str().unwrap().contains("<@123>"));
            assert_eq!(body["enforce_nonce"], true);
            assert_eq!(body["nonce"], "operation-123");
        }),
    ])
    .await;
    let mut client = Discord::for_local_test(secret("fixture-discord"), &fixture.base).unwrap();
    let posted = client
        .send_message(&outgoing(
            "9007199254740995",
            "*hi* @everyone <@123> https://example.com",
        ))
        .await
        .unwrap();
    assert_eq!(client.installation(), Some("9007199254740993"));
    assert_eq!(posted.message_id, "9007199254740997");
    fixture.task.finish().await;
}

fn discord_reply() -> Value {
    json!({"id":"9007199254741001","channel_id":"9007199254740995","type":19,"author":{"id":"9007199254741003","username":"Forged display label","bot":false},"content":"reply body","timestamp":"2026-01-01T00:00:00.000000+00:00","edited_timestamp":null,"message_reference":{"type":0,"message_id":"9007199254740997","channel_id":"9007199254740995"}})
}

#[tokio::test]
async fn discord_gateway_filters_edits_bots_forwards_and_preserves_redelivery_identity() {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let address = format!("ws://{}", listener.local_addr().unwrap());
    let ws = Task::spawn(async move {
        let (socket, _) = listener.accept().await.unwrap();
        let mut socket = tokio_tungstenite::accept_async(socket).await.unwrap();
        ws_send(
            &mut socket,
            json!({"op":10,"d":{"heartbeat_interval":60000}}),
        )
        .await;
        let identify = ws_read(&mut socket).await;
        assert_eq!(identify["op"], 2);
        assert_eq!(identify["d"]["token"], "fixture-discord");
        let intents = identify["d"]["intents"].as_u64().unwrap();
        for bit in [9, 12] {
            assert_ne!(intents & (1 << bit), 0);
        } // GUILD_MESSAGES and DIRECT_MESSAGES
        assert_eq!(intents & (1 << 15), 0); // MESSAGE_CONTENT is privileged.
        ws_send(
            &mut socket,
            json!({"op":0,"t":"READY","s":1,"d":{"user":{"id":"123"},"session_id":"session-a"}}),
        )
        .await;
        ws_send(&mut socket, json!({"op":1,"d":null})).await;
        // The client's own first heartbeat may come at any moment after Hello (a random part of
        // the interval, possibly almost none) and carries no sequence yet; the answer to this
        // request is the one with the sequence.
        let mut heartbeat = ws_read(&mut socket).await;
        while heartbeat == json!({"op":1,"d":null}) {
            heartbeat = ws_read(&mut socket).await;
        }
        assert_eq!(heartbeat, json!({"op":1,"d":1}));
        ws_send(&mut socket, json!({"op":11})).await;
        for (id, channel) in [("21", "31"), ("22", "32")] {
            ws_send(&mut socket, json!({"op":0,"t":"MESSAGE_CREATE","s":2,"d":{"id":id,"channel_id":channel,"type":0,"content":"BC-0123456789abcdef","author":{"id":"7"},"timestamp":"2026-01-01T00:00:00Z"}})).await;
        }
        let mut bot = discord_reply();
        bot["author"]["bot"] = json!(true);

        let mut forwarded = discord_reply();
        forwarded["message_reference"]["type"] = json!(1);
        let mut cross_conversation = discord_reply();
        cross_conversation["message_reference"]["channel_id"] = json!("777");
        for (i, message) in [
            bot,
            forwarded,
            cross_conversation,
            discord_reply(),
            discord_reply(),
        ]
        .into_iter()
        .enumerate()
        {
            ws_send(
                &mut socket,
                json!({"op":0,"t":"MESSAGE_CREATE","s":i+2,"d":message}),
            )
            .await;
        }
        ws_send(
            &mut socket,
            json!({"op":0,"t":"MESSAGE_UPDATE","s":8,"d":discord_reply()}),
        )
        .await;
        ws_send(&mut socket, json!({"op":7,"d":null})).await;
    });
    let fixture = http(vec![
        Step::new("GET", "/users/@me", json!({"id":"123","bot":true})).auth("Bot fixture-discord"),
        Step::new("GET", "/gateway/bot", json!({"url":address})).auth("Bot fixture-discord"),
        Step::new(
            "GET",
            "/channels/31",
            json!({"type":3,"id":"31","recipients":[{"id":"7"},{"id":"8"}]}),
        )
        .auth("Bot fixture-discord"),
        Step::new(
            "GET",
            "/channels/32",
            json!({"type":1,"id":"32","recipients":[{"id":"7"}]}),
        )
        .auth("Bot fixture-discord"),
    ])
    .await;
    let mut client = Discord::for_local_test(secret("fixture-discord"), &fixture.base).unwrap();
    client.connect().await.unwrap();
    let paired = client.next_reply().await.unwrap();
    assert_eq!(
        (
            paired.reply.reply_to.as_str(),
            paired.reply.conversation.as_str(),
            paired.reply.controller.as_str()
        ),
        ("", "32", "7")
    );
    client.acknowledge(paired.receipt).await.unwrap();
    let first = client.next_reply().await.unwrap();
    assert_eq!(
        first.reply,
        IncomingReply {
            service: Service::Discord,
            installation: "123".into(),
            conversation: "9007199254740995".into(),
            controller: "9007199254741003".into(),
            reply_to: "9007199254740997".into(),
            message_id: "9007199254741001".into(),
            timestamp_unix: 1_767_225_600,
            text: "reply body".into()
        }
    );
    client.acknowledge(first.receipt).await.unwrap();
    assert_eq!(client.next_reply().await.unwrap().reply, first.reply);
    assert_eq!(
        client.next_reply().await.unwrap_err(),
        ProviderError::Disconnected
    );
    client.close();
    fixture.task.finish().await;
    ws.finish().await;
}

#[tokio::test]
async fn slack_posts_plain_text_without_mentions_or_previews_and_verifies_installation() {
    let fixture = http(vec![
        Step::new(
            "POST",
            "/auth.test",
            json!({"ok":true,"team_id":"T1","bot_id":"B1","user_id":"UBOT"}),
        )
        .auth("Bearer fixture-bot"),
        Step::new(
            "POST",
            "/chat.postMessage",
            json!({"ok":true,"channel":"C1","ts":"1767225600.000101"}),
        )
        .auth("Bearer fixture-bot")
        .check(|body| {
            // Slack formatting-message-text: decode exactly its three control entities for display.
            let text = body["text"].as_str().unwrap();
            assert!(!text.contains("<@"));
            assert_eq!(
                text.replace("&lt;", "<")
                    .replace("&gt;", ">")
                    .replace("&amp;", "&"),
                "<@U1> & *literal*"
            );
            assert_eq!(body["mrkdwn"], false);
            assert_eq!(body["unfurl_links"], false);
            assert_eq!(body["unfurl_media"], false);
        }),
    ])
    .await;
    let mut client =
        Slack::for_local_test(secret("fixture-app"), secret("fixture-bot"), &fixture.base).unwrap();
    let posted = client
        .send_message(&outgoing("C1", "<@U1> & *literal*"))
        .await
        .unwrap();
    assert_eq!(client.installation(), Some("T1:B1"));
    assert_eq!(posted.message_id, "1767225600.000101");
    fixture.task.finish().await;
}

fn slack_envelope(id: &str, event: Value) -> Value {
    json!({"envelope_id":id,"type":"events_api","accepts_response_payload":false,"payload":{"type":"event_callback","team_id":"T1","event_id":"Ev1","event":event}})
}
fn slack_reply() -> Value {
    json!({"type":"message","channel":"C1","user":"U1","ts":"1767225601.000001","thread_ts":"1767225600.000101","text":"one &lt; two &amp; three"})
}

#[tokio::test]
async fn slack_socket_acknowledges_transport_after_durable_decision_and_keeps_retries_stable() {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let address = format!("ws://{}", listener.local_addr().unwrap());
    let ws = Task::spawn(async move {
        let (socket, _) = listener.accept().await.unwrap();
        let mut socket = tokio_tungstenite::accept_async(socket).await.unwrap();
        ws_send(&mut socket, json!({"type":"hello","num_connections":1})).await;
        let mut edit = slack_reply();
        edit["subtype"] = json!("message_changed");
        ws_send(&mut socket, slack_envelope("edit", edit)).await;
        assert_eq!(ws_read(&mut socket).await, json!({"envelope_id":"edit"}));
        let mut forwarded = slack_reply();
        forwarded["subtype"] = json!("message_replied");
        ws_send(&mut socket, slack_envelope("nested", forwarded)).await;
        assert_eq!(ws_read(&mut socket).await, json!({"envelope_id":"nested"}));
        ws_send(&mut socket, slack_envelope("first", slack_reply())).await;
        assert_eq!(ws_read(&mut socket).await, json!({"envelope_id":"first"}));
        ws_send(&mut socket, slack_envelope("retry", slack_reply())).await;
        assert_eq!(ws_read(&mut socket).await, json!({"envelope_id":"retry"}));
        ws_send(
            &mut socket,
            json!({"type":"disconnect","reason":"refresh_requested"}),
        )
        .await;
    });
    let fixture = http(vec![
        Step::new(
            "POST",
            "/auth.test",
            json!({"ok":true,"team_id":"T1","bot_id":"B1"}),
        )
        .auth("Bearer fixture-bot"),
        Step::new(
            "POST",
            "/apps.connections.open",
            json!({"ok":true,"url":address}),
        )
        .auth("Bearer fixture-app"),
    ])
    .await;
    let mut client =
        Slack::for_local_test(secret("fixture-app"), secret("fixture-bot"), &fixture.base).unwrap();
    client.connect().await.unwrap();
    let first = client.next_reply().await.unwrap();
    assert_eq!(
        first.reply,
        IncomingReply {
            service: Service::Slack,
            installation: "T1:B1".into(),
            conversation: "C1".into(),
            controller: "U1".into(),
            reply_to: "1767225600.000101".into(),
            message_id: "1767225601.000001".into(),
            timestamp_unix: 1_767_225_601,
            text: "one < two & three".into()
        }
    );
    assert_eq!(
        client.next_reply().await.unwrap_err(),
        ProviderError::PendingAcknowledgement
    );
    assert_eq!(
        client
            .acknowledge(Receipt::Slack("wrong".into()))
            .await
            .unwrap_err(),
        ProviderError::Protocol
    );
    client.acknowledge(first.receipt).await.unwrap();
    let retry = client.next_reply().await.unwrap();
    assert_eq!(retry.reply, first.reply);
    client.acknowledge(retry.receipt).await.unwrap();
    assert_eq!(
        client.next_reply().await.unwrap_err(),
        ProviderError::Disconnected
    );
    fixture.task.finish().await;
    ws.finish().await;
}

fn telegram_identity() -> Vec<Step> {
    vec![
        Step::new(
            "POST",
            "/bot123:fixture/getMe",
            json!({"ok":true,"result":{"id":123,"is_bot":true,"first_name":"Fixture"}}),
        ),
        Step::new(
            "POST",
            "/bot123:fixture/getWebhookInfo",
            json!({"ok":true,"result":{"url":"","pending_update_count":0}}),
        ),
    ]
}
fn telegram_update(id: i64, date: i64, message_id: i64) -> Value {
    json!({"update_id":id,"message":{"message_id":message_id,"date":date,"from":{"id":9007199254740993_i64,"is_bot":false,"first_name":"Untrusted label"},"chat":{"id":-100123,"type":"supergroup"},"text":"typed reply","reply_to_message":{"message_id":7,"date":100,"chat":{"id":-100123,"type":"supergroup"},"from":{"id":123,"is_bot":true}}}})
}

#[tokio::test]
async fn telegram_confirms_offsets_only_after_decision_and_filters_stale_edited_forwarded_messages()
{
    let mut steps = telegram_identity();
    let mut edited = telegram_update(11, 2000, 21);
    edited["edited_message"] = edited["message"].take();
    let mut forwarded = telegram_update(12, 2000, 22);
    forwarded["message"]["forward_origin"] =
        json!({"type":"user","date":1500,"sender_user":{"id":777,"is_bot":false}});
    steps.push(Step::new("POST","/bot123:fixture/getUpdates",json!({"ok":true,"result":[telegram_update(10,999,20),edited,forwarded,telegram_update(13,2000,23),telegram_update(14,2001,24)]})).body(json!({"timeout":25,"limit":100,"allowed_updates":["message"]})));
    steps.extend(telegram_identity());
    steps.push(
        Step::new(
            "POST",
            "/bot123:fixture/getUpdates",
            json!({"ok":true,"result":[telegram_update(15,2002,25)]}),
        )
        .body(json!({"timeout":25,"limit":100,"allowed_updates":["message"],"offset":15})),
    );
    let fixture = http(steps).await;
    let mut client = Telegram::for_local_test(secret("123:fixture"), 1000, &fixture.base).unwrap();
    client.connect().await.unwrap();
    let first = client.next_reply().await.unwrap();
    assert_eq!(first.receipt, Receipt::Telegram(13));
    assert_eq!(
        first.reply,
        IncomingReply {
            service: Service::Telegram,
            installation: "123".into(),
            conversation: "-100123".into(),
            controller: "9007199254740993".into(),
            reply_to: "7".into(),
            message_id: "23".into(),
            timestamp_unix: 2000,
            text: "typed reply".into()
        }
    );
    assert_eq!(
        client.next_reply().await.unwrap_err(),
        ProviderError::PendingAcknowledgement
    );
    assert_eq!(
        client.acknowledge(Receipt::Telegram(14)).await.unwrap_err(),
        ProviderError::Protocol
    );
    client.close();
    client.connect().await.unwrap();
    let redelivered = client.next_reply().await.unwrap();
    assert_eq!(redelivered.receipt, Receipt::Telegram(13));
    assert_eq!(redelivered.reply, first.reply);
    client.acknowledge(redelivered.receipt).await.unwrap();
    let second = client.next_reply().await.unwrap();
    assert_eq!(second.receipt, Receipt::Telegram(14));
    client.acknowledge(second.receipt).await.unwrap();
    assert_eq!(client.next_reply().await.unwrap().reply.message_id, "25");
    fixture.task.finish().await;
}

#[tokio::test]
async fn telegram_sends_without_parse_mode_or_link_previews_and_preserves_signed_chat_ids() {
    let mut steps = telegram_identity();
    steps.push(
        Step::new(
            "POST",
            "/bot123:fixture/sendMessage",
            json!({"ok":true,"result":{"message_id":9007199254740995_i64,"chat":{"id":-100123}}}),
        )
        .check(|body| {
            // Bot API sendMessage interprets markup via parse_mode or explicit entities.
            assert_eq!(body["chat_id"], "-100123");
            assert!(body.get("parse_mode").is_none() && body.get("entities").is_none());
            let text = body["text"].as_str().unwrap();
            assert!(text.starts_with("<b>literal</b>") && !text.contains("@name"));
            assert_eq!(body["link_preview_options"]["is_disabled"], true);
        }),
    );
    let fixture = http(steps).await;
    let mut client = Telegram::for_local_test(secret("123:fixture"), 1000, &fixture.base).unwrap();
    assert_eq!(
        client
            .send_message(&outgoing("-100123", "<b>literal</b> @name"))
            .await
            .unwrap()
            .message_id,
        "9007199254740995"
    );
    fixture.task.finish().await;
}

#[tokio::test]
async fn telegram_refuses_an_existing_webhook_without_deleting_it() {
    let mut steps = telegram_identity();
    steps[1].response = json!({"ok":true,"result":{"url":"https://owner.example/webhook","pending_update_count":5}});
    let fixture = http(steps).await;
    let mut client = Telegram::for_local_test(secret("123:fixture"), 1000, &fixture.base).unwrap();
    assert_eq!(
        client.connect().await.unwrap_err(),
        ProviderError::WebhookConfigured
    );
    assert_eq!(
        client.next_reply().await.unwrap_err(),
        ProviderError::Disconnected
    );
    fixture.task.finish().await;
}

#[tokio::test]
async fn provider_send_failures_are_redacted_and_never_retried() {
    let discord = http(vec![
        Step::new("GET", "/users/@me", json!({"id":"123","bot":true})).auth("Bot fixture-discord"),
        Step::new(
            "POST",
            "/channels/456/messages",
            json!({"retry_after":1.25}),
        )
        .auth("Bot fixture-discord")
        .status(429),
    ])
    .await;
    let mut client = Discord::for_local_test(secret("fixture-discord"), &discord.base).unwrap();
    assert_eq!(
        client
            .send_message(&outgoing("456", "hello"))
            .await
            .unwrap_err(),
        ProviderError::RateLimited {
            retry_after: Some(2)
        }
    );
    discord.task.finish().await;
    let slack = http(vec![
        Step::new(
            "POST",
            "/auth.test",
            json!({"ok":true,"team_id":"T1","bot_id":"B1"}),
        )
        .auth("Bearer fixture-bot"),
        Step::new(
            "POST",
            "/chat.postMessage",
            json!({"ok":false,"error":"fatal_error","detail":"fixture-bot"}),
        )
        .auth("Bearer fixture-bot"),
    ])
    .await;
    let mut client =
        Slack::for_local_test(secret("fixture-app"), secret("fixture-bot"), &slack.base).unwrap();
    assert_eq!(
        client
            .send_message(&outgoing("C1", "hello"))
            .await
            .unwrap_err(),
        ProviderError::Ambiguous
    );
    slack.task.finish().await;
    let mut steps = telegram_identity();
    steps.push(Step::new("POST", "/bot123:fixture/sendMessage", Value::Null).dropped());
    let telegram = http(steps).await;
    let mut client = Telegram::for_local_test(secret("123:fixture"), 1000, &telegram.base).unwrap();
    let error = client
        .send_message(&outgoing("-100123", "private body"))
        .await
        .unwrap_err();
    assert_eq!(error, ProviderError::Ambiguous);
    assert!(!format!("{error:?} {error}").contains("123:fixture"));
    assert!(!format!("{:?}", outgoing("-100123", "private body")).contains("private body"));
    telegram.task.finish().await;
}

#[tokio::test]
async fn telegram_http_rate_limit_reads_json_cooldown_and_does_not_retry() {
    let mut steps = telegram_identity();
    steps.push(Step::new("POST","/bot123:fixture/sendMessage",json!({"ok":false,"error_code":429,"description":"too many requests","parameters":{"retry_after":7}})).status(429));
    let fixture = http(steps).await;
    let mut client = Telegram::for_local_test(secret("123:fixture"), 1000, &fixture.base).unwrap();
    assert_eq!(
        client
            .send_message(&outgoing("-100123", "hello"))
            .await
            .unwrap_err(),
        ProviderError::RateLimited {
            retry_after: Some(7)
        }
    );
    fixture.task.finish().await;
}

#[tokio::test]
async fn cancelling_telegram_long_poll_does_not_confirm_unseen_updates() {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let base = format!("http://{}/", listener.local_addr().unwrap());
    let (poll_started_tx, poll_started_rx) = tokio::sync::oneshot::channel();
    let (release_tx, release_rx) = tokio::sync::oneshot::channel();
    let task = Task::spawn(async move {
        for step in telegram_identity() {
            let (mut socket, _) = listener.accept().await.unwrap();
            let request = provider_support::read_request(&mut socket).await;
            assert_eq!(request.path, step.path);
            provider_support::respond(&mut socket, 200, &[], &step.response.to_string()).await;
        }
        let (mut first, _) = listener.accept().await.unwrap();
        let request = provider_support::read_request(&mut first).await;
        assert!(request.body.get("offset").is_none());
        poll_started_tx.send(()).unwrap();
        release_rx.await.unwrap();
        drop(first);
        let (mut second, _) = listener.accept().await.unwrap();
        let request = provider_support::read_request(&mut second).await;
        assert!(request.body.get("offset").is_none());
        provider_support::respond(
            &mut second,
            200,
            &[],
            &json!({"ok":true,"result":[telegram_update(42,2000,99)]}).to_string(),
        )
        .await;
    });
    let mut client = Telegram::for_local_test(secret("123:fixture"), 1000, &base).unwrap();
    client.connect().await.unwrap();
    tokio::select! { result=client.next_reply()=>panic!("poll unexpectedly completed: {result:?}"), _=poll_started_rx=>{} }
    release_tx.send(()).unwrap();
    assert_eq!(
        tokio::time::timeout(Duration::from_secs(5), client.next_reply())
            .await
            .unwrap()
            .unwrap()
            .reply
            .message_id,
        "99"
    );
    task.finish().await;
}

#[test]
fn fixture_endpoints_cannot_send_credentials_to_remote_hosts_and_inputs_are_bounded() {
    assert!(Discord::for_local_test(secret("fixture"), "http://example.com/").is_err());
    assert!(
        Slack::for_local_test(
            secret("fixture"),
            secret("fixture"),
            "https://slack.com/api/"
        )
        .is_err()
    );
    assert!(
        Telegram::for_local_test(secret("123:fixture"), 0, "http://127.0.0.1:1/?token=bad")
            .is_err()
    );
    assert!(Discord::new(secret("unsafe\nheader")).is_err());
    assert!(Telegram::new(secret("123:secret/../file"), 0).is_err());
}

#[tokio::test]
async fn discord_resumes_the_same_authenticated_session_after_gateway_reconnect() {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let address = format!("ws://{}", listener.local_addr().unwrap());
    let resume_address = address.clone();
    let ws = Task::spawn(async move {
        let (socket, _) = listener.accept().await.unwrap();
        let mut socket = tokio_tungstenite::accept_async(socket).await.unwrap();
        ws_send(
            &mut socket,
            json!({"op":10,"d":{"heartbeat_interval":60000}}),
        )
        .await;
        assert_eq!(ws_read(&mut socket).await["op"], 2);
        ws_send(&mut socket, json!({"op":0,"t":"READY","s":9,"d":{"user":{"id":"123"},"session_id":"session-stable","resume_gateway_url":resume_address}})).await;
        ws_send(&mut socket, json!({"op":7,"d":null})).await;
        drop(socket);
        let (socket, _) = listener.accept().await.unwrap();
        let mut socket = tokio_tungstenite::accept_async(socket).await.unwrap();
        ws_send(
            &mut socket,
            json!({"op":10,"d":{"heartbeat_interval":60000}}),
        )
        .await;
        assert_eq!(
            ws_read(&mut socket).await,
            json!({"op":6,"d":{"token":"fixture-discord","session_id":"session-stable","seq":9}})
        );
        ws_send(
            &mut socket,
            json!({"op":0,"t":"MESSAGE_CREATE","s":10,"d":discord_reply()}),
        )
        .await;
    });
    let fixture = http(vec![
        Step::new("GET", "/users/@me", json!({"id":"123","bot":true})).auth("Bot fixture-discord"),
        Step::new("GET", "/gateway/bot", json!({"url":address})).auth("Bot fixture-discord"),
    ])
    .await;
    let mut client = Discord::for_local_test(secret("fixture-discord"), &fixture.base).unwrap();
    client.connect().await.unwrap();
    assert_eq!(
        client.next_reply().await.unwrap_err(),
        ProviderError::Disconnected
    );
    client.connect().await.unwrap();
    assert_eq!(
        client.next_reply().await.unwrap().reply.message_id,
        "9007199254741001"
    );
    client.close();
    fixture.task.finish().await;
    ws.finish().await;
}

#[tokio::test]
async fn provider_http_and_websocket_inputs_stop_at_the_transport_byte_bound() {
    let fixture = http(vec![
        Step::new(
            "GET",
            "/users/@me",
            json!({"id":"123","bot":true,"padding":"x".repeat(256*1024)}),
        )
        .auth("Bot fixture-discord"),
    ])
    .await;
    let mut client = Discord::for_local_test(secret("fixture-discord"), &fixture.base).unwrap();
    assert_eq!(
        client
            .send_message(&outgoing("456", "hello"))
            .await
            .unwrap_err(),
        ProviderError::Protocol
    );
    fixture.task.finish().await;
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let address = format!("ws://{}", listener.local_addr().unwrap());
    let ws = Task::spawn(async move {
        let (socket, _) = listener.accept().await.unwrap();
        let mut socket = tokio_tungstenite::accept_async(socket).await.unwrap();
        ws_send(
            &mut socket,
            json!({"op":10,"d":{"heartbeat_interval":60000}}),
        )
        .await;
        assert_eq!(ws_read(&mut socket).await["op"], 2);
        let _ = socket
            .send(Message::Text("x".repeat(256 * 1024 + 1).into()))
            .await;
    });
    let fixture = http(vec![
        Step::new("GET", "/users/@me", json!({"id":"123","bot":true})).auth("Bot fixture-discord"),
        Step::new("GET", "/gateway/bot", json!({"url":address})).auth("Bot fixture-discord"),
    ])
    .await;
    let mut client = Discord::for_local_test(secret("fixture-discord"), &fixture.base).unwrap();
    client.connect().await.unwrap();
    assert_eq!(
        client.next_reply().await.unwrap_err(),
        ProviderError::Disconnected
    );
    client.close();
    fixture.task.finish().await;
    ws.finish().await;
}
