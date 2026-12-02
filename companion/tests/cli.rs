//! Exercise setup, private grant approval and restart at the process boundary.
#![cfg(target_os = "linux")]

use std::io::{BufRead, BufReader, Write};
use std::process::{Command, Stdio};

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
    writeln!(instance.stdin.take().unwrap(), "confirm {grant}\nquit").unwrap();
    assert!(instance.wait().unwrap().success());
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
    let ledger_dir = std::fs::read_dir(data.join("betterchat"))
        .unwrap()
        .next()
        .unwrap()
        .unwrap()
        .path();
    std::fs::remove_file(ledger_dir.join("relay.sqlite")).unwrap();
    assert!(!cli("run").output().unwrap().status.success());
    assert!(!cli("init").output().unwrap().status.success());
}
