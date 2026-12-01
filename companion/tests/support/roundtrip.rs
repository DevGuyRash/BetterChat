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
    let injected = Arc::new(Mutex::new(None::<Value>));
    let injection = injected.clone();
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
                "getUpdates" if injection.lock().unwrap().is_some() => {
                    let update = injection.lock().unwrap().clone().unwrap();
                    if data["offset"].as_i64().unwrap_or(0) > update["update_id"].as_i64().unwrap()
                    {
                        injection.lock().unwrap().take();
                        json!([])
                    } else {
                        json!([update])
                    }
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
        audience: crate::state::Audience::Personal,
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
    let mut db = PrivateState::initialize(
        &tmp.path().join("ledger"),
        Limits {
            max_mappings: 1,
            ..Limits::default()
        },
    )
    .unwrap();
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
    let code = relay.begin_pairing(Service::Telegram).unwrap();
    *injected.lock().unwrap() = Some(
        json!({"update_id":48,"message":{"message_id":10,"from":{"id":9,"is_bot":false},"date":now(),"chat":{"id":8,"type":"private"},"text":code}}),
    );
    let deadline = Instant::now() + Duration::from_secs(5);
    while injected.lock().unwrap().is_some() {
        assert!(Instant::now() < deadline);
        relay.tick().unwrap();
        thread::sleep(Duration::from_millis(10));
    }
    let binding = &relay.bindings[&Service::Telegram];
    assert_eq!(
        (
            &*binding.installation,
            &*binding.conversation,
            &*binding.controller
        ),
        ("7", "8", "9")
    );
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
    let epoch = relay.challenge.clone();
    let mut wrong_audience = grant.clone();
    wrong_audience.audience = crate::state::Audience::Shared;
    assert_eq!(
        relay.confirm_route(&wrong_audience, false),
        Err("shared_destination_required")
    );
    let mut conflict = grant.clone();
    conflict.id = "conflict".into();
    assert_eq!(relay.confirm_route(&conflict, false), Err("grant_rejected"));
    assert_eq!(relay.revoke_grant("missing"), Err("revoke_rejected"));
    assert_eq!(relay.challenge, epoch);
    assert!(relay.active.as_ref().unwrap().confirmed);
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
    // A second successful provider post fills the one-entry reverse mapping table.
    step("observe");
    let deadline = Instant::now() + Duration::from_secs(5);
    while relay.status.companion_drops == 0 {
        assert!(Instant::now() < deadline);
        step("tick");
        relay.tick().unwrap();
        thread::sleep(Duration::from_millis(10));
    }
    assert_eq!(relay.status.phase, "active");
    assert!(
        relay
            .status
            .recent_transfers
            .iter()
            .any(|(_, _, outcome)| *outcome == "posted_without_reply_mapping")
    );
    let mut temporary = grant.clone();
    temporary.id = "session".into();
    temporary.stream = "general".into();
    temporary.audience = crate::state::Audience::Personal;
    temporary.conversation = "99".into();
    assert_eq!(
        relay.confirm_route(&temporary, true),
        Err("personal_destination_requires_pairing")
    );
    temporary.conversation = "8".into();
    relay.confirm_route(&temporary, true).unwrap();
    assert_eq!(relay.db.grants(&grant.session).unwrap().len(), 2);
    relay.revoke_grant(&temporary.id).unwrap();
    assert_eq!(relay.status.phase, "stop_requested");
    step("tick");
    relay.tick().unwrap();
    assert_eq!(relay.status.phase, "game_sending_stopped");
    assert!(relay.status.stop_acknowledged);
    relay.pause().unwrap();
    assert_eq!(step("tick"), 1);
    relay.tick().unwrap();
    assert_eq!(relay.status.phase, "game_sending_stopped");
    *injected.lock().unwrap() = Some(
        json!({"update_id":53,"message":{"message_id":12,"from":{"id":9,"is_bot":false},"date":now(),"chat":{"id":8},"reply_to_message":{"message_id":101,"chat":{"id":8}},"text":"paused reply"}}),
    );
    let deadline = Instant::now() + Duration::from_secs(5);
    while posts.lock().unwrap().len() < 5 {
        assert!(Instant::now() < deadline);
        step("tick");
        relay.tick().unwrap();
        thread::sleep(Duration::from_millis(10));
    }
    assert!(posts.lock().unwrap()[4].ends_with("paused"));
    // Force a real replacement error by making the target a directory.
    relay.resume().unwrap();
    let snapshot = dir.join("inbound.log");
    std::fs::remove_file(&snapshot).unwrap();
    std::fs::create_dir(&snapshot).unwrap();
    relay.poll();
    assert!(!relay.status.paused);
    std::fs::remove_dir(&snapshot).unwrap();
    relay.poll();
    assert!(snapshot.is_file());
    assert!(!relay.status.paused);
    std::fs::remove_file(&snapshot).unwrap();
    std::fs::create_dir(&snapshot).unwrap();
    for _ in 0..3 {
        relay.poll();
    }
    assert!(relay.status.paused);
    let stopped_epoch = relay.challenge.clone();
    for _ in 0..5 {
        relay.poll();
    }
    assert_eq!(relay.challenge, stopped_epoch);
    // A failed durable decision must release the provider receipt. The next DM proves receive progress.
    relay.db.approve_grant(&grant, now() + 100).unwrap();
    relay.workers[&Service::Telegram].set_paused(false).unwrap();
    *injected.lock().unwrap() = Some(
        json!({"update_id":54,"message":{"message_id":13,"from":{"id":9,"is_bot":false},"date":now(),"chat":{"id":8},"reply_to_message":{"message_id":101,"chat":{"id":8}},"text":"ledger clock failure"}}),
    );
    let deadline = Instant::now() + Duration::from_secs(5);
    loop {
        assert!(Instant::now() < deadline);
        if relay.events() == Err("ledger") {
            break;
        }
        thread::sleep(Duration::from_millis(10));
    }
    let next_code = relay.begin_pairing(Service::Telegram).unwrap();
    *injected.lock().unwrap() = Some(
        json!({"update_id":55,"message":{"message_id":14,"from":{"id":17,"is_bot":false},"date":now(),"chat":{"id":17,"type":"private"},"text":next_code}}),
    );
    while !relay.bindings.contains_key(&Service::Telegram) {
        assert!(Instant::now() < deadline);
        relay.events().unwrap();
        thread::sleep(Duration::from_millis(10));
    }
    assert_eq!(relay.bindings[&Service::Telegram].controller, "17");
    drop(input);
    assert!(lua.wait().unwrap().success());
    drop(relay);
    done.store(true, Ordering::Relaxed);
    provider.join().unwrap();
    assert_eq!(attempts, 1);
    let posted = posts.lock().unwrap();
    assert_eq!(posted.len(), 5, "{posted:?}");
    assert_eq!(posted[0], "New whisper from Test User");
    assert!(posted[1].ends_with("queued"));
    assert!(posted[2].ends_with("handed to the game"), "{posted:?}");
    assert!(!format!("{posted:?}").contains("private game body"));
}

#[test]
fn approval_ends_with_the_game_incarnation_or_companion_process() {
    let tmp = tempfile::tempdir().unwrap();
    let path = tmp.path().join("ledger");
    let mut relay = Relay::new(
        PrivateState::initialize(&path, Limits::default()).unwrap(),
        Exchange::open(tmp.path()).unwrap(),
        BUILD_EVIDENCE,
    );
    let grant = Grant {
        id: "session-only".into(),
        audience: Default::default(),
        session: SessionKey {
            server: "server".into(),
            account: "account".into(),
        },
        installation: "bot".into(),
        conversation: "group".into(),
        controller: "user".into(),
        service: Service::Slack,
        stream: "general".into(),
        target: None,
        mode: ExportMode::Notice,
        speak: false,
    };
    let hello = |game: &str| {
        policy::hello(Frame {
            attachment: game.into(),
            generation: 1,
            first_sequence: 1,
            records: vec![fields(&["hello", "server", "account", "", "", ""])],
        })
        .unwrap()
    };
    assert_eq!(relay.confirm_route(&grant, true), Err("session_changed"));
    relay.observe(hello("first")).unwrap();
    relay.confirm_route(&grant, true).unwrap();
    assert_eq!(
        relay.db.grants(&grant.session).unwrap(),
        vec![grant.clone()]
    );
    relay.observe(hello("second")).unwrap();
    assert!(relay.db.grants(&grant.session).unwrap().is_empty());
    relay.confirm_route(&grant, true).unwrap();
    drop(relay);
    assert!(
        PrivateState::open(&path, Limits::default())
            .unwrap()
            .grants(&grant.session)
            .unwrap()
            .is_empty()
    );
}
