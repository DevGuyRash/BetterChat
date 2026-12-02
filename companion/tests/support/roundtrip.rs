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
    generation: u32,
    provider: NoticeProvider,
}

struct NoticeProvider {
    base: String,
    posts: Arc<Mutex<Vec<String>>>,
    hold: Arc<AtomicBool>,
    done: Arc<AtomicBool>,
    thread: Option<thread::JoinHandle<()>>,
}

impl NoticeProvider {
    fn new() -> Self {
        let server = tiny_http::Server::http("127.0.0.1:0").unwrap();
        let base = format!("http://{}/", server.server_addr());
        let posts = Arc::new(Mutex::new(Vec::new()));
        let messages = posts.clone();
        let hold = Arc::new(AtomicBool::new(true));
        let held = hold.clone();
        let done = Arc::new(AtomicBool::new(false));
        let stopped = done.clone();
        let thread = thread::spawn(move || {
            let mut pending: Option<(tiny_http::Request, _)> = None;
            while !stopped.load(Ordering::Relaxed) {
                if !held.load(Ordering::Acquire)
                    && let Some((req, response)) = pending.take()
                {
                    let _ = req.respond(response);
                }
                let Some(mut req) = server.recv_timeout(Duration::from_millis(20)).unwrap() else {
                    continue;
                };
                let mut body = String::new();
                req.as_reader().read_to_string(&mut body).unwrap();
                let data: Value = serde_json::from_str(&body).unwrap_or(Value::Null);
                let (result, gate) = match req.url().rsplit('/').next().unwrap() {
                    "getMe" if req.url().starts_with("/fail/") => {
                        (json!({"id":7,"is_bot":false}), true)
                    }
                    "getMe" => (json!({"id":7,"is_bot":true}), false),
                    "getWebhookInfo" => (json!({"url":""}), false),
                    "sendMessage" => {
                        let mut sent = messages.lock().unwrap();
                        sent.push(data["text"].as_str().unwrap().to_string());
                        let n = sent.len();
                        (json!({"message_id":100+n,"chat":{"id":8}}), n == 1)
                    }
                    _ => {
                        thread::sleep(Duration::from_millis(5));
                        (json!([]), false)
                    }
                };
                let response = tiny_http::Response::from_string(
                    json!({"ok":true,"result":result}).to_string(),
                );
                if gate && held.load(Ordering::Acquire) {
                    assert!(pending.replace((req, response)).is_none());
                } else {
                    let _ = req.respond(response);
                }
            }
        });
        Self {
            base,
            posts,
            hold,
            done,
            thread: Some(thread),
        }
    }

    fn release(&self) {
        self.hold.store(false, Ordering::Release);
    }

    fn worker(&self, failing: bool) -> ProviderWorker {
        let base = format!("{}{}", self.base, if failing { "fail/" } else { "" });
        let client =
            Telegram::for_local_test(Secret::new("123:fixture".into()), now(), &base).unwrap();
        ProviderWorker::start_client(ProviderClient::Telegram(client)).unwrap()
    }

    fn count(&self, text: &str) -> usize {
        self.posts
            .lock()
            .unwrap()
            .iter()
            .filter(|post| *post == text)
            .count()
    }
}

impl Drop for NoticeProvider {
    fn drop(&mut self) {
        self.done.store(true, Ordering::Relaxed);
        if let Some(thread) = self.thread.take() {
            thread.join().unwrap();
        }
    }
}

const NOTICE_EVIDENCE: Capabilities = Capabilities {
    identity_and_bounded_read: true,
    exports: &["whisper"],
    sends: &["whisper"],
    services: &[Service::Telegram],
};

impl NoticeFixture {
    fn new() -> Self {
        let tmp = tempfile::tempdir().unwrap();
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
            target: Some("Exact".into()),
            mode: ExportMode::Notice,
            speak: true,
        };
        let mut db =
            PrivateState::initialize(&tmp.path().join("ledger"), Limits::default()).unwrap();
        db.approve_grant(&grant, now()).unwrap();
        let exchange = Exchange::open(tmp.path()).unwrap();
        let provider = NoticeProvider::new();
        let mut relay = Relay::new(db, exchange, NOTICE_EVIDENCE);
        relay.connect_worker(provider.worker(false));
        relay.resume().unwrap();
        let mut fixture = Self {
            tmp,
            relay,
            grant,
            command: String::new(),
            generation: 0,
            provider,
        };
        fixture.attach_game();
        let (_, attachment) = fixture.attachment();
        fixture
            .relay
            .db
            .record_post("g", &attachment, "posted-1", Some("Exact"), now())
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
            fixture.relay.db.accept_action(&reply, now()).unwrap()
        else {
            panic!("the fixture command must be accepted");
        };
        fixture.command = command.id;
        fixture.relay.tick().unwrap();
        let snapshot = fixture.snapshot();
        let sent: Vec<_> = snapshot
            .records
            .iter()
            .filter(|row| row[0] == "send")
            .collect();
        assert_eq!(sent.len(), 1);
        assert_eq!(sent[0][1], fixture.command);
        assert_eq!(sent[0][4], reply.text);
        fixture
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

    fn hold_feedback(&self) {
        // Feedback survives the Pause that precedes Core shutdown.
        assert!(self.relay.send(
            &self.grant,
            &nonce(),
            "occupant".into(),
            now() + 120,
            PostKind::Feedback(None)
        ));
        self.wait_for_post("occupant");
    }

    fn wait_for_post(&self, text: &str) {
        let deadline = Instant::now() + Duration::from_secs(5);
        while self.provider.count(text) == 0 {
            assert!(
                Instant::now() < deadline,
                "provider did not get the expected post"
            );
            thread::sleep(Duration::from_millis(2));
        }
    }

    fn notice_text(&self) -> String {
        format!("BetterChat request {}: handed to the game", self.command)
    }

    fn notice_count(&self) -> usize {
        self.provider.count(&self.notice_text())
    }

    fn ledger(&self) -> rusqlite::Connection {
        rusqlite::Connection::open(self.tmp.path().join("ledger")).unwrap()
    }

    fn reported(&self) -> bool {
        self.ledger()
            .query_row(
                "SELECT reported FROM commands WHERE id=?1",
                [&self.command],
                |row| row.get(0),
            )
            .unwrap()
    }

    fn snapshot(&self) -> Frame {
        self.relay.exchange.read("inbound.log").unwrap().unwrap()
    }

    fn tick(&mut self) -> Frame {
        self.relay.tick().unwrap();
        let snapshot = self.snapshot();
        assert!(
            snapshot.records.iter().all(|row| row[0] != "send"),
            "the command already handed to the game must not be published again"
        );
        snapshot
    }

    fn attachment(&self) -> (String, String) {
        let snapshot = self.snapshot();
        (snapshot.attachment, snapshot.records[0][2].clone())
    }

    fn report_outcome(&mut self) {
        let (challenge, attachment) = self.attachment();
        self.hello(
            &challenge,
            &attachment,
            Some(fields(&["result", &self.command, "handed_to_game"])),
        );
        assert_eq!(
            self.relay.db.status(&self.command).unwrap(),
            Some(CommandStatus::HandedToGame)
        );
    }

    fn hello(&mut self, challenge: &str, attachment: &str, result: Option<Record>) -> Frame {
        self.generation += 1;
        let frame = Frame {
            attachment: "fixture-game".into(),
            generation: self.generation,
            first_sequence: 1,
            records: [
                fields(&[
                    "hello",
                    &self.grant.session.server,
                    &self.grant.session.account,
                    challenge,
                    attachment,
                    if attachment.is_empty() { "0" } else { "1" },
                ]),
                fields(&["select", "whisper", "Exact", "notice", "1"]),
            ]
            .into_iter()
            .chain(result)
            .collect(),
        };
        std::fs::write(
            self.tmp.path().join("control-0.log"),
            crate::wire::encode(&frame).unwrap(),
        )
        .unwrap();
        self.tick()
    }

    fn attach_game(&mut self) {
        let challenge = self.hello("", "", None).attachment;
        let mut policy = self.hello(&challenge, "", None);
        if policy.records[0][2].is_empty() {
            policy = self.hello(&challenge, "", None);
        }
        let attachment = &policy.records[0][2];
        assert!(!attachment.is_empty(), "game received an attachment");
        self.hello(&challenge, attachment, None);
        self.wait_for_unpaused_worker();
    }

    fn replace_worker_and_reattach(&mut self, poll_gap: bool, old_posts: usize) {
        self.relay.disconnect_worker(Service::Telegram).unwrap();
        assert_eq!(
            self.notice_count(),
            old_posts,
            "notice sends before the old worker joined"
        );
        if poll_gap {
            self.tick();
        }
        self.provider.release();
        self.relay.connect_worker(self.provider.worker(false));
        self.attach_game();
    }

    fn fence_posts(&mut self) {
        let deadline = Instant::now() + Duration::from_secs(10);
        let (challenge, attachment) = self.attachment();
        let id = loop {
            self.hello(&challenge, &attachment, None);
            match self.relay.test_post(&self.grant) {
                Ok(id) => break id,
                Err("test_rejected") => (),
                Err(reason) => panic!("connection test failed: {reason}"),
            }
            assert!(
                Instant::now() < deadline,
                "no capacity for a connection test"
            );
            thread::sleep(Duration::from_millis(2));
        };
        loop {
            self.hello(&challenge, &attachment, None);
            if self
                .relay
                .status
                .recent_transfers
                .iter()
                .any(|(_, sent_id, state)| sent_id == &id && *state == "posted")
            {
                break;
            }
            assert!(Instant::now() < deadline, "connection test did not finish");
            thread::sleep(Duration::from_millis(2));
        }
    }

    fn assert_one_notice(&mut self) {
        // Each connection test confirms that all earlier requests on this worker have finished.
        self.fence_posts();
        self.fence_posts();
        assert_eq!(
            self.notice_count(),
            1,
            "one outcome notice reaches the controller"
        );
        assert!(self.reported());
        assert_eq!(
            self.relay.db.status(&self.command).unwrap(),
            Some(CommandStatus::HandedToGame)
        );
    }
}

#[test]
fn an_outcome_notice_queued_before_a_pause_still_reaches_the_controller() {
    let mut f = NoticeFixture::new();
    f.hold_feedback();
    f.report_outcome();
    assert!(f.reported());
    f.relay.pause().unwrap();
    assert!(f.relay.status.paused);
    f.provider.release();
    f.wait_for_post(&f.notice_text());
    f.relay.resume().unwrap();
    f.attach_game();
    f.assert_one_notice();
}

#[test]
fn an_outcome_notice_refused_by_a_non_pause_cut_is_reported_again_later() {
    let mut f = NoticeFixture::new();
    f.hold_feedback();
    f.report_outcome();
    f.relay.revoke_attachment().unwrap();
    f.provider.release();
    let deadline = Instant::now() + Duration::from_secs(5);
    while f.reported() {
        f.tick();
        assert!(
            Instant::now() < deadline,
            "the cut did not reopen the notice"
        );
        thread::sleep(Duration::from_millis(2));
    }
    assert_eq!(f.notice_count(), 0);
    f.attach_game();
    f.assert_one_notice();
}

#[test]
fn a_replacement_worker_delivers_the_old_workers_queued_notice() {
    for poll_gap in [false, true] {
        let mut f = NoticeFixture::new();
        f.hold_feedback();
        f.report_outcome();
        assert!(
            f.reported(),
            "the notice was claimed while feedback occupied the worker"
        );
        f.replace_worker_and_reattach(poll_gap, 0);
        f.assert_one_notice();
    }
}

#[test]
fn a_notice_in_flight_during_replacement_is_never_repeated() {
    for poll_gap in [false, true] {
        let mut f = NoticeFixture::new();
        f.report_outcome();
        f.wait_for_post(&f.notice_text());
        f.replace_worker_and_reattach(poll_gap, 1);
        f.assert_one_notice();
    }
}

#[test]
fn a_provider_failure_reopens_a_queued_notice_while_the_worker_is_still_registered() {
    let mut f = NoticeFixture::new();
    let service = Service::Telegram;
    f.relay.connect_worker(f.provider.worker(true));
    f.report_outcome();

    // Admit at the worker boundary while its authentication result is held. The
    // relay normally submits while connected, just before a failure or recovery.
    assert_eq!(
        f.relay.db.take_outcomes(&f.grant, now()).unwrap(),
        [(f.command.clone(), CommandStatus::HandedToGame)]
    );
    let (started, send_started) = oneshot::channel();
    let id = nonce();
    f.relay.workers[&service]
        .submit(
            OutgoingJob {
                id: id.clone(),
                expected_installation: f.grant.installation.clone(),
                expires_unix: now() + 120,
                message: OutgoingMessage {
                    conversation: f.grant.conversation.clone(),
                    idempotency_key: id.clone(),
                    text: f.notice_text(),
                },
            },
            true,
            None,
            Some(started),
        )
        .unwrap();
    f.relay.notices.push(OutcomeNotice {
        grant_id: f.grant.id.clone(),
        command_id: f.command.clone(),
        send_started,
    });

    f.provider.release();
    let deadline = Instant::now() + Duration::from_secs(5);
    while !matches!(
        f.relay.workers[&service].status(),
        ServiceStatus::Disconnected { category } if category == "provider authentication failed"
    ) {
        assert!(Instant::now() < deadline, "provider worker did not stop");
        thread::sleep(Duration::from_millis(2));
    }
    assert!(f.reported());
    f.tick();
    assert!(
        !f.reported(),
        "poll reopens the notice before the worker is removed"
    );
    assert!(
        f.relay
            .status
            .recent_transfers
            .contains(&(service, id, "rejected"))
    );
    assert_eq!(f.notice_count(), 0);

    let (challenge, attachment) = f.attachment();
    f.relay.connect_worker(f.provider.worker(false));
    f.hello(&challenge, &attachment, None);
    f.wait_for_unpaused_worker();
    f.assert_one_notice();
}

#[test]
fn closing_core_persists_only_unsent_notices_for_the_next_launch() {
    for started in [false, true] {
        let mut f = NoticeFixture::new();
        if !started {
            f.hold_feedback();
        }
        f.report_outcome();
        assert!(f.reported());
        if started {
            f.wait_for_post(&f.notice_text());
        }

        let core = crate::Core::start_worker(f.relay, tempfile::tempfile().unwrap()).unwrap();
        drop(core);
        assert_eq!(
            f.provider.count(&format!(
                "BetterChat request {}: handed to the game",
                f.command
            )),
            usize::from(started)
        );

        let db = PrivateState::open(&f.tmp.path().join("ledger"), Limits::default()).unwrap();
        let exchange = Exchange::open(f.tmp.path()).unwrap();
        f.relay = Relay::new(db, exchange, NOTICE_EVIDENCE);
        assert_eq!(f.reported(), started, "shutdown persists the correct claim");
        f.provider.release();
        f.relay.connect_worker(f.provider.worker(false));
        f.relay.resume().unwrap();
        f.attach_game();
        f.assert_one_notice();
    }
}

#[test]
fn a_notice_refused_by_a_full_queue_is_reported_once_capacity_returns() {
    let mut f = NoticeFixture::new();
    f.hold_feedback();
    for _ in 1..crate::service::MAX_OUTSTANDING_JOBS {
        f.relay.test_post(&f.grant).unwrap();
    }
    assert_eq!(f.relay.test_post(&f.grant), Err("test_rejected"));
    f.report_outcome();
    assert!(f.reported());
    assert_eq!(f.notice_count(), 0);

    f.provider.release();
    f.assert_one_notice();
}

#[test]
fn a_failed_notice_reopen_does_not_fail_provider_lifecycle_operations() {
    let mut f = NoticeFixture::new();
    f.hold_feedback();
    f.report_outcome();
    let ledger = f.ledger();
    ledger
        .execute_batch(
            "CREATE TRIGGER fail_notice_reopen BEFORE UPDATE OF reported ON commands
         WHEN NEW.reported=0
         BEGIN SELECT RAISE(ABORT, 'fixture reopen failure'); END;",
        )
        .unwrap();

    f.relay.disconnect_worker(Service::Telegram).unwrap();
    assert!(!f.relay.workers.contains_key(&Service::Telegram));
    assert_eq!(f.notice_count(), 0);
    assert_eq!(f.relay.tick(), Err("ledger"));
    assert!(f.reported());
    f.relay.disconnect_worker(Service::Discord).unwrap();
    f.provider.release();
    f.relay.connect_worker(f.provider.worker(false));
    assert!(f.relay.workers.contains_key(&Service::Telegram));

    ledger
        .execute_batch("DROP TRIGGER fail_notice_reopen")
        .unwrap();
    f.attach_game();
    f.assert_one_notice();
}

#[test]
fn installing_a_worker_preserves_the_current_attachment_and_pairing() {
    let mut f = NoticeFixture::new();
    f.report_outcome();
    f.wait_for_post(&f.notice_text());
    let (challenge, attachment) = f.attachment();
    let pairing = f.relay.begin_pairing(Service::Telegram).unwrap();

    f.relay.connect_worker(f.provider.worker(false));
    assert_eq!(f.relay.challenge, challenge);
    assert_eq!(f.relay.active.as_ref().unwrap().id, attachment);
    assert_eq!(f.relay.pairing[&Service::Telegram].code, pairing);

    f.provider.release();
    f.hello(&challenge, &attachment, None);
    f.wait_for_unpaused_worker();
    f.assert_one_notice();
}
