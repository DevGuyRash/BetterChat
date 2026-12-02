//! Exercise setup, private grant approval and restart at the process boundary.
#![cfg(target_os = "linux")]

use betterchat_companion::wire::{Frame, decode, encode};
use std::io::{BufRead, BufReader, Write};
use std::process::{Command, Stdio};
use std::time::{Duration, Instant};

#[test]
fn first_run_lock_restart_and_missing_ledger() {
    let dir = tempfile::tempdir().unwrap();
    let data = dir.path().join("data");
    let exchange = dir.path().join("exchange");
    let cli = |mode: &str| {
        let mut c = Command::new(env!("CARGO_BIN_EXE_betterchat-companion"));
        c.env("XDG_DATA_HOME", &data).arg(mode).arg(&exchange);
        c
    };
    assert!(cli("init").output().unwrap().status.success());
    let mut instance = cli("run")
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .unwrap();
    let mut output = BufReader::new(instance.stdout.take().unwrap());
    let mut line = String::new();
    output.read_line(&mut line).unwrap();
    assert!(line.contains("ready"));
    let second = cli("run").output().unwrap();
    assert!(!second.status.success());
    assert_eq!(second.stderr, b"already_running\n");
    let grant = r#"{"id":"w","session":{"server":"server","account":"id"},"service":"telegram","installation":"7","conversation":"8","controller":"9","stream":"whisper","target":"Test User","mode":"notice","speak":true}"#;
    let mut input = instance.stdin.take().unwrap();
    let control = exchange.join("control-0.log");
    let hello = |generation, challenge: &str, attachment: &str| {
        let revision = if attachment.is_empty() { "0" } else { "1" };
        let record = ["hello", "server", "id", challenge, attachment, revision]
            .map(str::to_owned)
            .to_vec();
        std::fs::write(
            &control,
            encode(&Frame {
                attachment: "game".into(),
                generation,
                first_sequence: 1,
                records: vec![record],
            })
            .unwrap(),
        )
        .unwrap();
    };
    let mut wait_status = |input: &mut std::process::ChildStdin, expected: &[&str]| {
        let end = Instant::now() + Duration::from_secs(10);
        loop {
            writeln!(input, "status").unwrap();
            line.clear();
            output.read_line(&mut line).unwrap();
            if expected.iter().all(|field| line.contains(*field)) {
                break;
            }
            assert!(Instant::now() < end, "{line}");
            std::thread::sleep(Duration::from_millis(20));
        }
    };
    hello(1, "", "");
    wait_status(&mut input, &["account: \"id\""]);
    writeln!(input, "confirm {grant}\nconfirm-session {grant}").unwrap();
    wait_status(&mut input, &["identity_fresh: false"]);
    let inbound = exchange.join("inbound.log");
    let challenge = decode(&std::fs::read(&inbound).unwrap())
        .unwrap()
        .attachment;
    hello(2, &challenge, "");
    wait_status(
        &mut input,
        &["stop_acknowledged: true", "stop_pending: false"],
    );
    hello(3, &challenge, "unexpected-attachment");
    wait_status(
        &mut input,
        &["stop_acknowledged: false", "stop_pending: true"],
    );
    hello(4, &challenge, "");
    wait_status(
        &mut input,
        &["stop_acknowledged: true", "stop_pending: false"],
    );
    wait_status(&mut input, &["identity_fresh: true"]);
    writeln!(input, "confirm {grant}").unwrap();
    wait_status(&mut input, &["grants_generation: 1"]);
    let ledger_dir = std::fs::read_dir(data.join("betterchat"))
        .unwrap()
        .next()
        .unwrap()
        .unwrap()
        .path();
    let db = rusqlite::Connection::open(ledger_dir.join("relay.sqlite")).unwrap();
    let original: String = db
        .query_row("SELECT data FROM grants WHERE id='w'", [], |r| r.get(0))
        .unwrap();
    db.execute("UPDATE grants SET data='{' WHERE id='w'", [])
        .unwrap();
    writeln!(input, "confirm {grant}").unwrap();
    wait_status(&mut input, &["grants_generation: 1"]);
    db.execute("UPDATE grants SET data=?1 WHERE id='w'", [&original])
        .unwrap();
    // A reader in DELETE journal mode lets the delete execute but blocks its commit.
    db.execute_batch("BEGIN; SELECT id FROM grants").unwrap();
    writeln!(input, "revoke missing\nrevoke w").unwrap();
    wait_status(&mut input, &["grants_generation: 1"]);
    db.execute_batch("ROLLBACK").unwrap();
    writeln!(input, "quit").unwrap();
    drop(input);
    let result = instance.wait_with_output().unwrap();
    assert!(result.status.success());
    assert_eq!(
        std::str::from_utf8(&result.stderr).unwrap(),
        "identity_unverified\nidentity_unverified\nledger\ngrant_absent\nledger\n"
    );
    std::fs::remove_file(control).unwrap();
    std::fs::remove_file(inbound).unwrap();
    drop(db);
    // Reopen with a private D-Bus address at which no Secret Service can be reached.
    let bus = dir.path().join("absent.sock");
    let mut next = cli("run")
        .env(
            "DBUS_SESSION_BUS_ADDRESS",
            format!("unix:path={}", bus.display()),
        )
        .stderr(Stdio::piped())
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .spawn()
        .unwrap();
    writeln!(
        next.stdin.take().unwrap(),
        "binding telegram\npair telegram\nconfirm-session {grant}\ngrants {{\"server\":\"server\",\"account\":\"id\"}}\ncredential-status telegram-bot\nstatus\nquit"
    )
    .unwrap();
    let result = next.wait_with_output().unwrap();
    let out = String::from_utf8(result.stdout).unwrap();
    assert!(result.status.success());
    assert!(out.contains("Unpaired"));
    assert!(out.lines().any(|line| line == "Unavailable"), "{out}");
    assert_eq!(
        String::from_utf8(result.stderr).unwrap(),
        "provider_offline\nsession_changed\n"
    );
    assert!(out.contains(grant) && out.contains("paused: true"), "{out}");
    assert!(std::fs::read_dir(&exchange).unwrap().next().is_none());
    std::fs::remove_file(ledger_dir.join("relay.sqlite")).unwrap();
    assert!(!cli("run").output().unwrap().status.success());
    assert!(!cli("init").output().unwrap().status.success());
}
