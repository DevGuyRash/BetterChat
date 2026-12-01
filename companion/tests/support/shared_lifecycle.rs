use super::*;
use crate::state::{ExportMode, Limits};
use crate::wire;

#[test]
fn shared_lifecycle_admission_contract() {
    let corpus = include_str!("../../../protocol/fixtures/lifecycle.tsv");
    let mut exercised = 0;
    for line in corpus.lines().filter(|line| !line.starts_with('#')) {
        let case: Vec<_> = line.split('\t').collect();
        assert_eq!(case.len(), 5, "lifecycle fixture columns");
        let temporary = tempfile::tempdir().unwrap();
        let exchange_directory = temporary.path().join("exchange");
        std::fs::create_dir(&exchange_directory).unwrap();
        let session = SessionKey {
            server: "server".into(),
            account: "account".into(),
        };
        let grant = Grant {
            audience: Default::default(),
            id: "grant".into(),
            session: session.clone(),
            service: Service::Discord,
            installation: "9007199254740993".into(),
            conversation: "conversation".into(),
            controller: "controller".into(),
            stream: "whisper".into(),
            target: Some("Exact User".into()),
            mode: ExportMode::Body,
            speak: true,
        };
        let mut database =
            PrivateState::initialize(&temporary.path().join("ledger"), Limits::default()).unwrap();
        database.approve_grant(&grant, now()).unwrap();
        database
            .attach(
                &Attachment {
                    id: "current".into(),
                    session,
                    created_at: now(),
                    export_streams: vec!["whisper".into()],
                    send_streams: vec!["whisper".into()],
                },
                now(),
            )
            .unwrap();
        database.resume().unwrap();
        let mut relay = Relay::new(
            database,
            Exchange::open(&exchange_directory).unwrap(),
            BUILD_EVIDENCE,
        );
        let hello = policy::hello(Frame {
            attachment: "game".into(),
            generation: 2,
            first_sequence: 1,
            records: vec![
                fields(&[
                    "hello",
                    "server",
                    "account",
                    &relay.challenge,
                    "current",
                    "1",
                ]),
                fields(&["select", "whisper", "Exact User", "body", "1"]),
            ],
        })
        .unwrap();
        relay.active = Some(Active {
            id: "current".into(),
            effective: hello.selection.clone(),
            selection: hello.selection.clone(),
            grants: vec![grant],
            confirmed: true,
        });
        relay.peer = Some(Peer {
            hello,
            seen: Instant::now(),
        });
        relay.status.paused = false;
        let make_frame = |attachment: &str, generation: u32| Frame {
            attachment: attachment.into(),
            generation,
            first_sequence: 1,
            records: vec![fields(&[
                "chat",
                "whisper",
                "Exact User",
                "Author",
                "fixture message",
                "body",
                &now().to_string(),
            ])],
        };
        let write_frame = |frame: &Frame| {
            std::fs::write(
                exchange_directory.join("outbox-0.log"),
                wire::encode(frame).unwrap(),
            )
            .unwrap()
        };
        write_frame(&make_frame("current", 2));
        relay.tick().unwrap();
        // No provider worker is installed: every newly admitted export increments this visible drop count.
        let initial = relay.status.companion_drops;
        assert_eq!(
            initial,
            case[3].parse::<u64>().unwrap(),
            "{}: initial effects",
            case[0]
        );
        write_frame(&make_frame(case[1], case[2].parse().unwrap()));
        relay.tick().unwrap();
        assert_eq!(
            relay.status.companion_drops - initial,
            case[4].parse::<u64>().unwrap(),
            "{}: replay effects",
            case[0]
        );
        exercised += 1;
    }
    assert_eq!(exercised, 3);
}
