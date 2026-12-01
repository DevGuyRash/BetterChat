use super::*;
use crate::{
    credentials::Secret,
    providers::{ProviderClient, Telegram},
    state::{ExportMode, Limits},
};
use serde_json::{Value, json};
use std::{
    io::{BufRead, BufReader, Write},
    process::{Command, Stdio},
    sync::{
        Arc, Mutex,
        atomic::{AtomicBool, Ordering},
    },
    thread,
};

#[test]
fn whisper_notification_and_phone_reply_through_lua_and_file_exchange() {
    let tmp = tempfile::tempdir().unwrap();
    let dir = tmp.path().join("exchange");
    std::fs::create_dir(&dir).unwrap();
    let server = tiny_http::Server::http("127.0.0.1:0").unwrap();
    let base = format!("http://{}/", server.server_addr());
    let posts = Arc::new(Mutex::new(Vec::new()));
    let messages = posts.clone();
    let done = Arc::new(AtomicBool::new(false));
    let stopped = done.clone();
    let reply = Arc::new(AtomicBool::new(false));
    let offer = reply.clone();
    let provider = thread::spawn(move || {
        while !stopped.load(Ordering::Relaxed) {
            let Some(mut req) = server.recv_timeout(Duration::from_millis(20)).unwrap() else {
                continue;
            };
            let mut body = String::new();
            req.as_reader().read_to_string(&mut body).unwrap();
            let data: Value = serde_json::from_str(&body).unwrap_or(Value::Null);
            let result = match req.url().rsplit('/').next().unwrap() {
                "getMe" => json!({"id":7,"is_bot":true}),
                "getWebhookInfo" => json!({"url":""}),
                "sendMessage" => {
                    let mut sent = messages.lock().unwrap();
                    sent.push(data["text"].as_str().unwrap().to_string());
                    json!({"message_id":100+sent.len(),"chat":{"id":8}})
                }
                "getUpdates"
                    if offer.load(Ordering::Relaxed)
                        && data["offset"].as_i64().unwrap_or(0) < 53 =>
                {
                    // Two provider updates refer to the same canonical incoming message.
                    let message = json!({"message_id":11,"from":{"id":9,"is_bot":false},"date":now(),"chat":{"id":8},"reply_to_message":{"message_id":101,"chat":{"id":8}},"text":"reply from phone"});
                    json!([{"update_id":51,"message":message},{"update_id":52,"message":message}])
                }
                "getUpdates" => {
                    thread::sleep(Duration::from_millis(5));
                    json!([])
                }
                other => panic!("unexpected fixture method {other}"),
            };
            let _ = req.respond(tiny_http::Response::from_string(
                json!({"ok":true,"result":result}).to_string(),
            ));
        }
    });
    let grant = Grant {
        id: "g".into(),
        session: SessionKey {
            server: "server1".into(),
            account: "acct1".into(),
        },
        service: Service::Telegram,
        installation: "7".into(),
        conversation: "8".into(),
        controller: "9".into(),
        stream: "whisper".into(),
        target: None,
        mode: ExportMode::Notice,
        speak: true,
    };
    let mut db = PrivateState::initialize(&tmp.path().join("ledger"), Limits::default()).unwrap();
    db.approve_grant(&grant, now()).unwrap();
    let mut relay = Relay::new(
        db,
        Exchange::open(&dir).unwrap(),
        Capabilities {
            identity_and_bounded_read: true,
            exports: &["whisper"],
            sends: &["whisper"],
            services: &[Service::Telegram],
        },
    );
    let client = Telegram::for_local_test(Secret::new("123:fixture".into()), now(), &base).unwrap();
    let service = ProviderWorker::start_client(ProviderClient::Telegram(client)).unwrap();
    let deadline = Instant::now() + Duration::from_secs(5);
    while !matches!(service.status(), ServiceStatus::Connected { .. }) {
        assert!(
            Instant::now() < deadline,
            "fixture provider did not connect"
        );
        thread::sleep(Duration::from_millis(5));
    }
    relay.workers.insert(Service::Telegram, service);
    relay.resume().unwrap();
    let mut lua = Command::new("lua5.1")
        .arg("tests/support/peer.lua")
        .arg(&dir)
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .spawn()
        .unwrap();
    let mut input = lua.stdin.take().unwrap();
    let mut output = BufReader::new(lua.stdout.take().unwrap());
    let mut step = |cmd: &str| {
        writeln!(input, "{cmd}").unwrap();
        input.flush().unwrap();
        let mut n = String::new();
        output.read_line(&mut n).unwrap();
        n.trim().parse::<u32>().unwrap()
    };
    for _ in 0..8 {
        assert_eq!(step("tick"), 0);
        relay.tick().unwrap();
    }
    assert_eq!(relay.status.phase, "active");
    step("observe");
    let mut attempts = 0;
    for _ in 0..150 {
        attempts = step("tick");
        relay.tick().unwrap();
        if posts.lock().unwrap().len() == 1 && relay.posted.is_empty() {
            reply.store(true, Ordering::Relaxed);
        }
        if posts
            .lock()
            .unwrap()
            .iter()
            .any(|p| p.ends_with("handed to the game"))
        {
            break;
        }
        thread::sleep(Duration::from_millis(20));
    }
    relay.pause().unwrap();
    assert_eq!(step("tick"), 1);
    relay.tick().unwrap();
    assert_eq!(relay.status.phase, "game_sending_stopped");
    drop(input);
    assert!(lua.wait().unwrap().success());
    drop(relay);
    done.store(true, Ordering::Relaxed);
    provider.join().unwrap();
    assert_eq!(attempts, 1);
    let posted = posts.lock().unwrap();
    assert_eq!(posted.len(), 3, "{posted:?}");
    assert_eq!(posted[0], "New whisper from Test User");
    assert!(posted[1].ends_with("queued"));
    assert!(posted[2].ends_with("handed to the game"), "{posted:?}");
    assert!(!format!("{posted:?}").contains("private game body"));
}
