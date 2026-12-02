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
            server: "127.0.0.1:16261".into(),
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
    // The round trip drives the mod's Lua with a real interpreter. Where
    // lua5.1 is not installed the test is skipped, unless
    // BETTERCHAT_REQUIRE_LUA is set (CI's Linux job sets it).
    let spawned = Command::new("lua5.1")
        .arg("tests/support/peer.lua")
        .arg(&dir)
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .spawn();
    let mut lua = match spawned {
        Ok(child) => child,
        Err(e)
            if e.kind() == std::io::ErrorKind::NotFound
                && std::env::var_os("BETTERCHAT_REQUIRE_LUA").is_none() =>
        {
            eprintln!("skipping the Lua round trip: lua5.1 is not installed");
            return;
        }
        Err(e) => panic!("cannot start lua5.1: {e}"),
    };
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
        relay.confirm_batch(
            std::slice::from_ref(&wrong_audience),
            GrantLifetime::Remembered
        ),
        Err("shared_destination_required")
    );
    let mut conflict = grant.clone();
    conflict.id = "conflict".into();
    assert_eq!(
        relay.confirm_batch(std::slice::from_ref(&conflict), GrantLifetime::Remembered),
        Err("grant_overlap")
    );
    assert_eq!(relay.revoke_grant("missing"), Err("grant_absent"));
    assert_eq!(relay.challenge, epoch);
    assert!(relay.active.as_ref().unwrap().confirmed);
    relay
        .confirm_batch(std::slice::from_ref(&grant), GrantLifetime::Remembered)
        .unwrap();
    relay.resume().unwrap();
    assert_eq!(
        relay.challenge, epoch,
        "reapplying existing rights preserves the live attachment"
    );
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
        relay.confirm_batch(std::slice::from_ref(&temporary), GrantLifetime::Session),
        Err("personal_destination_requires_pairing")
    );
    temporary.conversation = "8".into();
    let mut additional = temporary.clone();
    additional.id = "session-say".into();
    additional.stream = "say".into();
    let epoch = relay.epoch;
    let generation = relay.status.grants_generation;
    let bad_batch = [
        temporary.clone(),
        Grant {
            id: "overlap".into(),
            ..temporary.clone()
        },
    ];
    assert_eq!(
        relay.confirm_batch(&bad_batch, GrantLifetime::Session),
        Err("grant_overlap")
    );
    assert_eq!(
        relay.db.grants(&grant.session).unwrap().as_slice(),
        std::slice::from_ref(&grant)
    );
    assert_eq!(relay.epoch, epoch);
    assert_eq!(relay.status.grants_generation, generation);
    let mut batch = [temporary.clone(), additional];
    let inbound = dir.join("inbound.log");
    std::fs::remove_file(&inbound).unwrap();
    std::fs::create_dir(&inbound).unwrap();
    assert_eq!(
        relay.confirm_batch(&batch, GrantLifetime::Session),
        Err("grant_saved_stop_failed")
    );
    std::fs::remove_dir(inbound).unwrap();
    relay.tick().unwrap();
    let saved = relay.db.grants(&grant.session).unwrap();
    assert_eq!(saved.len(), 3);
    assert!(batch.iter().all(|row| saved.contains(row)));
    assert_eq!(relay.epoch, epoch + 1);
    assert_eq!(relay.status.grants_generation, generation + 1);
    for _ in 0..8 {
        step("tick");
        relay.tick().unwrap();
    }
    assert_eq!(relay.status.phase, "active");
    relay.confirm_batch(&batch, GrantLifetime::Session).unwrap();
    assert_eq!(relay.status.phase, "active");
    assert_eq!(relay.status.grants_generation, generation + 1);
    let epoch_before_edit = relay.epoch;
    for row in &mut batch {
        row.speak = false;
    }
    relay.confirm_batch(&batch, GrantLifetime::Session).unwrap();
    assert_eq!(relay.epoch, epoch_before_edit + 1);
    assert_eq!(relay.status.grants_generation, generation + 2);
    let saved = relay.db.grants(&grant.session).unwrap();
    assert!(batch.iter().all(|row| saved.contains(row)));
    for _ in 0..8 {
        step("tick");
        relay.tick().unwrap();
    }
    assert_eq!(relay.status.phase, "active");
    relay.revoke_grant(&temporary.id).unwrap();
    assert!(relay.status.stop_pending && !relay.status.paused);
    assert_eq!(relay.status.phase, "stop_requested");
    step("tick");
    relay.tick().unwrap();
    assert_eq!(relay.status.phase, "game_sending_stopped");
    assert!(relay.status.stop_acknowledged && !relay.status.stop_pending && !relay.status.paused);
    relay.pause().unwrap();
    assert_eq!(step("tick"), 1);
    relay.tick().unwrap();
    assert_eq!(relay.status.phase, "game_sending_stopped");
    relay.pause_requests.store(1, Ordering::Release);
    assert_eq!(relay.test_post(&grant), Err("paused"));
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
    relay.pause_requests.store(0, Ordering::Release);
    // Force a real replacement error by making the target a directory.
    relay.resume().unwrap();
    assert!(!relay.status.stop_acknowledged);
    relay.test_post(&grant).unwrap();
    let deadline = Instant::now() + Duration::from_secs(5);
    while posts.lock().unwrap().len() < 6 {
        assert!(Instant::now() < deadline);
        relay.events().unwrap();
        thread::sleep(Duration::from_millis(10));
    }
    assert!(matches!(
        relay.workers[&Service::Telegram].status(),
        ServiceStatus::Connected { paused: true, .. }
    ));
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
    assert_eq!(posted[5], "BetterChat connection test");
    assert_eq!(posted.len(), 6, "{posted:?}");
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
        PrivateState::initialize(
            &path,
            Limits {
                max_grants_per_pair: 1,
                ..Limits::default()
            },
        )
        .unwrap(),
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
    let hello = |game: &str, generation, challenge: &str| {
        policy::hello(Frame {
            attachment: game.into(),
            generation,
            first_sequence: 1,
            records: vec![fields(&["hello", "server", "account", challenge, "", ""])],
        })
        .unwrap()
    };
    assert_eq!(
        relay.confirm_batch(std::slice::from_ref(&grant), GrantLifetime::Session),
        Err("session_changed")
    );
    relay.observe(hello("first", 1, "")).unwrap();
    assert_eq!(
        relay.confirm_batch(std::slice::from_ref(&grant), GrantLifetime::Remembered),
        Err("identity_unverified")
    );
    relay.observe(hello("first", 2, &relay.challenge)).unwrap();
    assert!(relay.status.identity_fresh);

    relay
        .confirm_batch(std::slice::from_ref(&grant), GrantLifetime::Session)
        .unwrap();
    assert_eq!(
        relay.db.grants(&grant.session).unwrap(),
        vec![grant.clone()]
    );
    let generation = relay.status.grants_generation;
    assert_eq!(
        relay.confirm_batch(std::slice::from_ref(&grant), GrantLifetime::Remembered),
        Err("grant_id_conflict")
    );
    let mut remembered = grant.clone();
    remembered.id = "remember".into();
    assert_eq!(
        relay.confirm_batch(std::slice::from_ref(&remembered), GrantLifetime::Remembered),
        Err("grant_overlap")
    );
    assert_eq!(
        relay.db.saved_grants().unwrap()[0].lifetime,
        crate::state::GrantLifetime::Session
    );
    remembered.conversation = "independent-room".into();
    assert_eq!(
        relay.confirm_batch(std::slice::from_ref(&remembered), GrantLifetime::Remembered),
        Err("grant_capacity")
    );
    let old_challenge = relay.challenge.clone();
    relay.observe(hello("second", 1, &old_challenge)).unwrap();
    assert!(!relay.status.identity_fresh);
    assert_eq!(
        relay.confirm_batch(std::slice::from_ref(&grant), GrantLifetime::Session),
        Err("identity_unverified")
    );
    assert_ne!(relay.status.grants_generation, generation);
    relay.observe(hello("second", 2, &relay.challenge)).unwrap();
    assert!(relay.db.grants(&grant.session).unwrap().is_empty());
    relay
        .confirm_batch(std::slice::from_ref(&grant), GrantLifetime::Session)
        .unwrap();
    drop(relay);
    assert!(
        PrivateState::open(&path, Limits::default())
            .unwrap()
            .grants(&grant.session)
            .unwrap()
            .is_empty()
    );
}

#[test]
fn game_reports_apply_only_to_the_command_in_the_published_snapshot() {
    let tmp = tempfile::tempdir().unwrap();
    let grant = Grant {
        audience: Default::default(),
        id: "route".into(),
        session: SessionKey {
            server: "server".into(),
            account: "account".into(),
        },
        service: Service::Slack,
        installation: "workspace:bot".into(),
        conversation: "channel".into(),
        controller: "user".into(),
        stream: "general".into(),
        target: None,
        mode: ExportMode::Body,
        speak: true,
    };
    let mut db = PrivateState::initialize(&tmp.path().join("ledger"), Limits::default()).unwrap();
    db.approve_grant(&grant, now()).unwrap();
    let mut relay = Relay::new(
        db,
        Exchange::open(tmp.path()).unwrap(),
        Capabilities {
            identity_and_bounded_read: true,
            exports: &["general"],
            sends: &["general"],
            services: &[Service::Slack],
        },
    );
    relay.resume().unwrap();
    let control = |relay: &mut Relay, generation, attachment: &str, results: Vec<Record>| {
        let mut records = vec![
            fields(&[
                "hello",
                "server",
                "account",
                &relay.challenge,
                attachment,
                if attachment.is_empty() { "0" } else { "1" },
            ]),
            fields(&["select", "general", "", "body", "1"]),
        ];
        records.extend(results);
        relay
            .observe(
                policy::hello(Frame {
                    attachment: "game".into(),
                    generation,
                    first_sequence: 1,
                    records,
                })
                .unwrap(),
            )
            .unwrap();
    };
    control(&mut relay, 1, "", vec![]);
    control(&mut relay, 2, "", vec![]);
    let attachment = relay.active.as_ref().unwrap().id.clone();
    control(&mut relay, 3, &attachment, vec![]);
    relay
        .db
        .record_post(&grant.id, &attachment, "post", None, now())
        .unwrap();
    for message in ["first", "second", "third"] {
        let reply = crate::providers::IncomingReply {
            service: grant.service,
            installation: grant.installation.clone(),
            conversation: grant.conversation.clone(),
            controller: grant.controller.clone(),
            reply_to: "post".into(),
            message_id: message.into(),
            timestamp_unix: now(),
            text: message.into(),
        };
        relay
            .handle_event(
                grant.service,
                WorkerEvent::Incoming {
                    receipt_id: 1,
                    reply,
                    paused: false,
                },
            )
            .unwrap();
    }
    let queue = relay.db.pending(&attachment, now()).unwrap();
    assert_eq!(queue.len(), 3);
    let published_bodies = |relay: &Relay| {
        relay
            .exchange
            .read("inbound.log")
            .unwrap()
            .unwrap()
            .records
            .into_iter()
            .filter(|row| row[0] == "send")
            .map(|row| row[4].clone())
            .collect::<Vec<_>>()
    };
    relay.tick().unwrap();
    assert_eq!(published_bodies(&relay), ["first"]);
    control(
        &mut relay,
        4,
        &attachment,
        vec![
            fields(&["result", &queue[1].id, "rejected"]),
            fields(&["result", &queue[0].id, "handed_to_game"]),
        ],
    );
    assert_eq!(
        relay.db.status(&queue[0].id).unwrap(),
        Some(CommandStatus::HandedToGame)
    );
    assert_eq!(
        relay.db.status(&queue[1].id).unwrap(),
        Some(CommandStatus::Queued)
    );
    relay.tick().unwrap();
    assert_eq!(published_bodies(&relay), ["second"]);
    control(
        &mut relay,
        5,
        &attachment,
        vec![fields(&["result", &queue[1].id, "handed_to_game"])],
    );
    let gate = relay.pause_requests.clone();
    // pending() is reading the third command after tick's initial pause check.
    crate::blocked_commit::while_commit_is_blocked(
        &tmp.path().join("ledger"),
        || relay.tick().unwrap(),
        || gate.store(1, Ordering::Release),
    );
    assert_eq!(published_bodies(&relay), ["second"]);
    relay.pause().unwrap();
    assert_eq!(
        relay.db.status(&queue[2].id).unwrap(),
        Some(CommandStatus::Cancelled)
    );
}

#[test]
fn repeated_pause_reports_a_failed_ledger_write_without_rotating_the_challenge() {
    let tmp = tempfile::tempdir().unwrap();
    let mut db = PrivateState::initialize(&tmp.path().join("ledger"), Limits::default()).unwrap();
    db.pause(now() + 120).unwrap();
    let mut relay = Relay::new(db, Exchange::open(tmp.path()).unwrap(), BUILD_EVIDENCE);
    relay.resume().unwrap();
    assert_eq!(relay.pause(), Err("ledger"));
    let challenge = relay.challenge.clone();
    assert!(relay.status.paused);
    assert!(!relay.db.is_paused().unwrap());
    assert_eq!(relay.pause(), Err("ledger"));
    assert_eq!(relay.challenge, challenge);
}

#[test]
fn polling_with_an_open_game_reader() {
    use std::fs::{self, OpenOptions};
    use std::io::Read;

    let tmp = tempfile::tempdir().unwrap();
    let dir = tmp.path().join("exchange");
    fs::create_dir(&dir).unwrap();
    let db = PrivateState::initialize(&tmp.path().join("ledger"), Limits::default()).unwrap();
    let mut relay = Relay::new(db, Exchange::open(&dir).unwrap(), BUILD_EVIDENCE);
    relay.resume().unwrap();
    let hello = Frame {
        attachment: "game".into(),
        generation: 1,
        first_sequence: 1,
        records: vec![fields(&["hello", "server", "account", "", "", ""])],
    };
    fs::write(
        dir.join("control-0.log"),
        crate::wire::encode(&hello).unwrap(),
    )
    .unwrap();
    relay.poll();
    assert_eq!(relay.status.error, None);

    let snapshot = dir.join("inbound.log");
    let old = fs::read(&snapshot).unwrap();
    let mut options = OpenOptions::new();
    options.read(true);
    #[cfg(windows)]
    {
        use std::os::windows::fs::OpenOptionsExt;
        // OpenJDK java.io winFileHandleOpen: FILE_SHARE_READ | FILE_SHARE_WRITE.
        options.share_mode(1 | 2);
    }
    let mut reader = options.open(&snapshot).unwrap();
    relay.poll();
    #[cfg(windows)]
    {
        assert_eq!(relay.status.error, Some("exchange_replace"));
        assert!(!relay.status.paused);
        assert_eq!(fs::read(&snapshot).unwrap(), old);
        assert_eq!(fs::read_dir(&dir).unwrap().count(), 2);
    }
    #[cfg(unix)]
    {
        assert_eq!(relay.status.error, None);
        let new = crate::wire::decode(&fs::read(&snapshot).unwrap()).unwrap();
        assert!(new.generation > crate::wire::decode(&old).unwrap().generation);
    }
    let mut held = Vec::new();
    reader.read_to_end(&mut held).unwrap();
    assert_eq!(held, old);
    drop(reader);
    relay.poll();
    assert_eq!(relay.status.error, None);
    assert!(!relay.status.paused);
    let current = fs::read(&snapshot).unwrap();
    assert!(
        crate::wire::decode(&current).unwrap().generation
            > crate::wire::decode(&old).unwrap().generation
    );

    #[cfg(windows)]
    {
        let reader = options.open(&snapshot).unwrap();
        for attempt in 1..=3 {
            relay.poll();
            assert_eq!(relay.status.error, Some("exchange_replace"));
            assert_eq!(relay.status.paused, attempt == 3);
            assert_eq!(fs::read(&snapshot).unwrap(), current);
            assert_eq!(fs::read_dir(&dir).unwrap().count(), 2);
        }
        assert!(relay.db.is_paused().unwrap());
        drop(reader);
        relay.poll();
        assert_eq!(relay.status.error, None);
        assert!(relay.status.paused);
        let stop = crate::wire::decode(&fs::read(&snapshot).unwrap()).unwrap();
        assert_ne!(
            stop.attachment,
            crate::wire::decode(&current).unwrap().attachment
        );
        assert_eq!(stop.records, vec![fields(&["policy", "game", "", "0"])]);
    }
}

struct NoticeFixture {
    tmp: tempfile::TempDir,
    relay: Relay,
    grant: Grant,
    command: String,
    base: String,
    posts: Arc<Mutex<Vec<String>>>,
    hold: Arc<AtomicBool>,
    done: Arc<AtomicBool>,
    provider: Option<thread::JoinHandle<()>>,
}

impl NoticeFixture {
    /// A confirmed attachment with one rejected game command whose outcome is unreported, and a
    /// Telegram worker whose first `sendMessage` is held until `hold` is cleared.
    fn new() -> Self {
        let tmp = tempfile::tempdir().unwrap();
        let server = tiny_http::Server::http("127.0.0.1:0").unwrap();
        let base = format!("http://{}/", server.server_addr());
        let posts = Arc::new(Mutex::new(Vec::new()));
        let messages = posts.clone();
        let hold = Arc::new(AtomicBool::new(true));
        let held = hold.clone();
        let done = Arc::new(AtomicBool::new(false));
        let stopped = done.clone();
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
                        let n = sent.len();
                        drop(sent);
                        let until = Instant::now() + Duration::from_secs(5);
                        while n == 1 && held.load(Ordering::Relaxed) && Instant::now() < until {
                            thread::sleep(Duration::from_millis(2));
                        }
                        json!({"message_id":100+n,"chat":{"id":8}})
                    }
                    _ => {
                        thread::sleep(Duration::from_millis(5));
                        json!([])
                    }
                };
                let _ = req.respond(tiny_http::Response::from_string(
                    json!({"ok":true,"result":result}).to_string(),
                ));
            }
        });
        let session = SessionKey {
            server: "127.0.0.1:16261".into(),
            account: "acct1".into(),
        };
        let grant = Grant {
            audience: crate::state::Audience::Personal,
            id: "g".into(),
            session: session.clone(),
            service: Service::Telegram,
            installation: "7".into(),
            conversation: "8".into(),
            controller: "9".into(),
            stream: "whisper".into(),
            target: Some("Exact".into()),
            mode: ExportMode::Notice,
            speak: true,
        };
        let mut db =
            PrivateState::initialize(&tmp.path().join("ledger"), Limits::default()).unwrap();
        db.approve_grant(&grant, now()).unwrap();
        let attachment = |id: &str| crate::state::Attachment {
            id: id.into(),
            session: session.clone(),
            created_at: now(),
            export_streams: vec!["whisper".into()],
            send_streams: vec!["whisper".into()],
        };
        db.attach(&attachment("attachment"), now()).unwrap();
        db.resume().unwrap();
        db.record_post("g", "attachment", "posted-1", Some("Exact"), now())
            .unwrap();
        let reply = crate::providers::IncomingReply {
            service: Service::Telegram,
            installation: "7".into(),
            conversation: "8".into(),
            controller: "9".into(),
            reply_to: "posted-1".into(),
            message_id: "phone-1".into(),
            timestamp_unix: now(),
            text: "hello Exact".into(),
        };
        let crate::state::AcceptDecision::Accepted(command) =
            db.accept_action(&reply, now()).unwrap()
        else {
            panic!("the fixture command must be accepted");
        };
        db.transition(&command.id, crate::state::CommandStatus::Rejected, now())
            .unwrap();
        let exchange = Exchange::open(tmp.path()).unwrap();
        let mut relay = Relay::new(
            db,
            exchange,
            Capabilities {
                identity_and_bounded_read: true,
                exports: &["whisper"],
                sends: &["whisper"],
                services: &[Service::Telegram],
            },
        );
        let worker = Self::start_worker(&base);
        worker.set_paused(false).unwrap();
        relay.connect_worker(worker).unwrap();
        let mut selection = crate::policy::Selection::new();
        selection.insert(
            ("whisper".into(), "Exact".into()),
            crate::policy::Permission {
                level: 1,
                speak: true,
            },
        );
        relay.active = Some(Active {
            id: "attachment".into(),
            selection: selection.clone(),
            grants: vec![grant.clone()],
            effective: selection,
            confirmed: true,
        });
        relay.status.paused = false;
        let fixture = Self {
            tmp,
            relay,
            grant,
            command: command.id,
            base,
            posts,
            hold,
            done,
            provider: Some(provider),
        };
        fixture.wait_for_unpaused_worker();
        fixture
    }

    fn start_worker(base: &str) -> ProviderWorker {
        let client =
            Telegram::for_local_test(Secret::new("123:fixture".into()), now(), base).unwrap();
        ProviderWorker::start_client(ProviderClient::Telegram(client)).unwrap()
    }

    fn wait_for_unpaused_worker(&self) {
        let deadline = Instant::now() + Duration::from_secs(5);
        while !matches!(
            self.relay.workers[&Service::Telegram].status(),
            ServiceStatus::Connected { paused: false, .. }
        ) {
            assert!(
                Instant::now() < deadline,
                "worker did not connect and unpause"
            );
            thread::sleep(Duration::from_millis(2));
        }
    }

    fn hold_chat(&self) {
        // The first request occupies the worker, so the notice queues behind it.
        assert!(self.relay.send(
            &self.grant,
            &nonce(),
            "occupant".into(),
            now() + 120,
            PostKind::Chat
        ));
        self.wait_for_post("occupant");
    }

    fn wait_for_post(&self, text: &str) {
        let deadline = Instant::now() + Duration::from_secs(5);
        while !self.posts.lock().unwrap().iter().any(|p| p == text) {
            assert!(
                Instant::now() < deadline,
                "provider did not get the expected post"
            );
            thread::sleep(Duration::from_millis(2));
        }
    }

    fn notice_text(&self) -> String {
        format!("BetterChat request {}: rejected", self.command)
    }

    fn notice_sent(&self) -> bool {
        self.posts.lock().unwrap().contains(&self.notice_text())
    }

    fn tick(&mut self) -> Option<Frame> {
        self.relay.tick().unwrap();
        let snapshot = self.relay.exchange.read("inbound.log").unwrap();
        if let Some(frame) = &snapshot {
            assert!(frame.records.iter().all(|row| row[0] != "send"));
        }
        snapshot
    }

    fn hello(&mut self, generation: u32, challenge: &str, attachment: &str) -> Frame {
        let frame = Frame {
            attachment: "fixture-game".into(),
            generation,
            first_sequence: 1,
            records: vec![
                fields(&[
                    "hello",
                    &self.grant.session.server,
                    &self.grant.session.account,
                    challenge,
                    attachment,
                    if attachment.is_empty() { "0" } else { "1" },
                ]),
                fields(&["select", "whisper", "Exact", "notice", "1"]),
            ],
        };
        std::fs::write(
            self.tmp.path().join("control-0.log"),
            crate::wire::encode(&frame).unwrap(),
        )
        .unwrap();
        self.tick().unwrap()
    }

    fn replace_worker_and_reattach(&mut self, poll_gap: bool) {
        let service = Service::Telegram;
        self.relay.disconnect_worker(service).unwrap();
        if poll_gap {
            self.tick();
        }
        self.hold.store(false, Ordering::Relaxed);
        self.relay
            .connect_worker(Self::start_worker(&self.base))
            .unwrap();

        let challenge = self.hello(1, "", "").attachment;
        self.hello(2, &challenge, "");
        let policy = self.hello(3, &challenge, "");
        let attachment = &policy.records[0][2];
        assert!(!attachment.is_empty(), "game received an attachment");
        self.hello(4, &challenge, attachment);
        self.wait_for_unpaused_worker();
    }

    fn assert_one_notice_after_replacement(&mut self) {
        self.tick();
        // This post queues behind any outcome notice from the replacement worker.
        self.relay.test_post(&self.grant).unwrap();
        self.wait_for_post("BetterChat connection test");
        self.tick();
        assert_eq!(
            self.posts
                .lock()
                .unwrap()
                .iter()
                .filter(|p| **p == self.notice_text())
                .count(),
            1
        );
    }
}

impl Drop for NoticeFixture {
    fn drop(&mut self) {
        self.hold.store(false, Ordering::Relaxed);
        self.done.store(true, Ordering::Relaxed);
        if let Some(p) = self.provider.take() {
            let _ = p.join();
        }
    }
}

#[test]
fn an_outcome_notice_queued_before_a_pause_still_reaches_the_controller() {
    let mut f = NoticeFixture::new();
    f.hold_chat();
    f.relay.events().unwrap();
    assert_eq!(f.relay.notices.len(), 1, "the notice is submitted");
    // A Pause lands while the notice is queued; its application is what `Core::pause` requests.
    f.relay.pause().unwrap();
    assert!(f.relay.status.paused);
    f.hold.store(false, Ordering::Relaxed);
    let deadline = Instant::now() + Duration::from_secs(5);
    while !f.notice_sent() {
        assert!(Instant::now() < deadline, "{:?}", f.posts.lock().unwrap());
        f.relay.events().unwrap();
        thread::sleep(Duration::from_millis(5));
    }
    while !f.relay.notices.is_empty() {
        assert!(Instant::now() < deadline);
        f.relay.events().unwrap();
        thread::sleep(Duration::from_millis(5));
    }
    let count = f
        .posts
        .lock()
        .unwrap()
        .iter()
        .filter(|p| p.starts_with("BetterChat request"))
        .count();
    assert_eq!(count, 1, "the notice is sent exactly once");
    // It was delivered, so the outcome is not reported again after a new attachment.
    let session = f.grant.session.clone();
    f.relay
        .db
        .attach(
            &crate::state::Attachment {
                id: "later".into(),
                session,
                created_at: now(),
                export_streams: vec!["whisper".into()],
                send_streams: vec!["whisper".into()],
            },
            now(),
        )
        .unwrap();
    f.relay.db.resume().unwrap();
    assert!(
        f.relay
            .db
            .take_outcomes(&f.grant, now())
            .unwrap()
            .is_empty()
    );
}

#[test]
fn an_outcome_notice_refused_by_a_non_pause_cut_is_reported_again_later() {
    let mut f = NoticeFixture::new();
    f.hold_chat();
    f.relay.events().unwrap();
    // Resuming or revoking ends the approval the notice was queued under; it is refused unsent.
    f.relay.cut().unwrap();
    f.hold.store(false, Ordering::Relaxed);
    let deadline = Instant::now() + Duration::from_secs(5);
    while !f.relay.notices.is_empty() {
        assert!(Instant::now() < deadline);
        f.relay.events().unwrap();
        thread::sleep(Duration::from_millis(5));
    }
    assert!(!f.notice_sent(), "nothing was sent for the ended approval");
    let session = f.grant.session.clone();
    f.relay
        .db
        .attach(
            &crate::state::Attachment {
                id: "later".into(),
                session,
                created_at: now(),
                export_streams: vec!["whisper".into()],
                send_streams: vec!["whisper".into()],
            },
            now(),
        )
        .unwrap();
    f.relay.db.resume().unwrap();
    assert_eq!(
        f.relay.db.take_outcomes(&f.grant, now()).unwrap(),
        vec![(f.command.clone(), crate::state::CommandStatus::Rejected)]
    );
}

#[test]
fn a_worker_replaced_before_the_next_poll_releases_its_queued_notice() {
    let mut f = NoticeFixture::new();
    f.hold_chat();
    f.tick();
    assert_eq!(
        f.relay.notices.len(),
        1,
        "the notice is waiting behind chat"
    );
    assert!(!f.notice_sent());
    f.replace_worker_and_reattach(false);
    f.assert_one_notice_after_replacement();
}

#[test]
fn a_notice_in_flight_during_replacement_is_never_repeated() {
    for poll_gap in [false, true] {
        let mut f = NoticeFixture::new();
        f.tick();
        f.wait_for_post(&f.notice_text());
        // The provider has the request, and its response is still held.
        f.replace_worker_and_reattach(poll_gap);
        f.assert_one_notice_after_replacement();
    }
}
