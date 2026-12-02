use betterchat_companion::providers::{IncomingReply, Service};
use betterchat_companion::state::{
    AcceptDecision, Attachment, Command, CommandStatus, ExportMode, Grant, Limits, PrivateState,
    SessionKey, StateError,
};
use std::fs;
use std::path::Path;
use tempfile::TempDir;

const NOW: i64 = 1_000;

fn pair() -> SessionKey {
    SessionKey {
        server: "server-id".into(),
        account: "account-id".into(),
    }
}

fn grant() -> Grant {
    Grant {
        audience: Default::default(),
        id: "grant-1".into(),
        session: pair(),
        service: Service::Discord,
        installation: "9007199254740993".into(),
        conversation: "conversation-1".into(),
        controller: "controller-1".into(),
        stream: "whisper".into(),
        target: Some("Exact User".into()),
        mode: ExportMode::Body,
        speak: true,
    }
}

fn attachment(id: &str, created_at: i64) -> Attachment {
    Attachment {
        id: id.into(),
        session: pair(),
        created_at,
        export_streams: vec!["whisper".into()],
        send_streams: vec!["whisper".into()],
    }
}

fn reply(id: &str, timestamp: i64) -> IncomingReply {
    IncomingReply {
        service: Service::Discord,
        installation: "9007199254740993".into(),
        conversation: "conversation-1".into(),
        controller: "controller-1".into(),
        reply_to: "posted-1".into(),
        message_id: id.into(),
        timestamp_unix: timestamp,
        text: "hello Exact User".into(),
    }
}

fn setup(limits: Limits) -> (TempDir, PrivateState) {
    let temp = tempfile::tempdir().unwrap();
    let mut state = PrivateState::initialize(&temp.path().join("state.sqlite"), limits).unwrap();
    state.approve_grant(&grant(), NOW).unwrap();
    state.attach(&attachment("attachment-1", NOW), NOW).unwrap();
    state.resume().unwrap();
    state
        .record_post(
            "grant-1",
            "attachment-1",
            "posted-1",
            Some("Exact User"),
            NOW,
        )
        .unwrap();
    (temp, state)
}

fn accepted(decision: AcceptDecision) -> Command {
    match decision {
        AcceptDecision::Accepted(command) => command,
        other => panic!("expected accepted action, got {other:?}"),
    }
}

fn rejected(decision: AcceptDecision, reason: &str) {
    assert!(
        matches!(decision, AcceptDecision::Rejected(actual) if actual == reason),
        "{decision:?}"
    );
}

#[test]
fn initialization_is_explicit_and_never_overwrites_private_authority() {
    let temp = tempfile::tempdir().unwrap();
    let path = temp.path().join("state.sqlite");
    assert!(matches!(
        PrivateState::open(&path, Limits::default()),
        Err(StateError::Missing)
    ));
    assert!(!path.exists());
    let mut state = PrivateState::initialize(&path, Limits::default()).unwrap();
    assert!(state.is_paused().unwrap());
    state.approve_grant(&grant(), NOW).unwrap();
    drop(state);
    assert!(matches!(
        PrivateState::initialize(&path, Limits::default()),
        Err(StateError::AlreadyExists)
    ));
    let state = PrivateState::open(&path, Limits::default()).unwrap();
    assert_eq!(state.grants(&pair()).unwrap(), vec![grant()]);
    let mut other = pair();
    other.account = "different-account".into();
    assert!(state.grants(&other).unwrap().is_empty());
}

#[test]
fn missing_empty_corrupt_and_unsupported_ledgers_do_not_reinitialize() {
    let temp = tempfile::tempdir().unwrap();
    for (name, contents) in [
        ("empty", b"".as_slice()),
        ("corrupt", b"not a sqlite ledger".as_slice()),
    ] {
        let path = temp.path().join(name);
        fs::write(&path, contents).unwrap();
        private_permissions(&path);
        assert!(PrivateState::open(&path, Limits::default()).is_err());
        assert!(matches!(
            PrivateState::initialize(&path, Limits::default()),
            Err(StateError::AlreadyExists)
        ));
    }
    let path = temp.path().join("unsupported");
    drop(PrivateState::initialize(&path, Limits::default()).unwrap());
    let db = rusqlite::Connection::open(&path).unwrap();
    db.pragma_update(None, "user_version", 999).unwrap();
    drop(db);
    assert!(matches!(
        PrivateState::open(&path, Limits::default()),
        Err(StateError::Uninitialized)
    ));
}

#[test]
fn accepted_action_is_durable_deduplicated_and_never_reassigned_after_restart() {
    let (temp, mut state) = setup(Limits::default());
    let action = reply("message-1", NOW);
    let command = accepted(state.accept_action(&action, NOW).unwrap());
    assert_eq!(command.attachment, "attachment-1");
    assert_eq!(command.stream, "whisper");
    assert_eq!(command.target.as_deref(), Some("Exact User"));
    assert_eq!(command.expires_at, NOW + 120);
    assert_eq!(state.pending("attachment-1", NOW).unwrap().len(), 1);
    state
        .mark_published(std::slice::from_ref(&command.id))
        .unwrap();
    drop(state);

    let mut state =
        PrivateState::open(&temp.path().join("state.sqlite"), Limits::default()).unwrap();
    assert!(state.is_paused().unwrap());
    assert_eq!(
        state.status(&command.id).unwrap(),
        Some(CommandStatus::OutcomeUnknown)
    );
    assert!(state.pending("attachment-1", NOW).unwrap().is_empty());
    state
        .attach(&attachment("attachment-2", NOW + 1), NOW + 1)
        .unwrap();
    state.resume().unwrap();
    state
        .record_post(
            "grant-1",
            "attachment-2",
            "posted-2",
            Some("Exact User"),
            NOW + 1,
        )
        .unwrap();
    let mut redelivery = action;
    redelivery.reply_to = "posted-2".into();
    redelivery.timestamp_unix = NOW + 1;
    match state.accept_action(&redelivery, NOW + 1).unwrap() {
        AcceptDecision::Duplicate { command_id, status } => {
            assert_eq!(command_id, command.id);
            assert_eq!(status, CommandStatus::OutcomeUnknown);
        }
        other => panic!("redelivery was reassigned: {other:?}"),
    }
    assert!(state.pending("attachment-2", NOW + 1).unwrap().is_empty());
    let mut fresh = reply("message-2", NOW + 1);
    fresh.reply_to = "posted-2".into();
    assert_eq!(
        accepted(state.accept_action(&fresh, NOW + 1).unwrap()).attachment,
        "attachment-2"
    );
}

#[test]
fn replies_require_the_exact_authenticated_controller_and_original_mapping() {
    let (_temp, mut state) = setup(Limits::default());
    let mut wrong = reply("wrong-controller", NOW);
    wrong.controller = "same display name, different id".into();
    rejected(state.accept_action(&wrong, NOW).unwrap(), "not_authorized");
    let mut wrong = reply("wrong-installation", NOW);
    wrong.installation = "9007199254740992".into();
    rejected(state.accept_action(&wrong, NOW).unwrap(), "unknown_reply");
    let mut wrong = reply("wrong-conversation", NOW);
    wrong.conversation = "conversation-2".into();
    rejected(state.accept_action(&wrong, NOW).unwrap(), "unknown_reply");
    let mut wrong = reply("wrong-provider", NOW);
    wrong.service = Service::Slack;
    rejected(state.accept_action(&wrong, NOW).unwrap(), "unknown_reply");
    let mut wrong = reply("forwarded-label", NOW);
    wrong.reply_to = "quoted posted-1".into();
    rejected(state.accept_action(&wrong, NOW).unwrap(), "unknown_reply");
    assert!(state.pending("attachment-1", NOW).unwrap().is_empty());
    accepted(
        state
            .accept_action(&reply("real-controller", NOW), NOW)
            .unwrap(),
    );
}

#[test]
fn freshness_and_attachment_creation_are_independent_gates() {
    let (_temp, mut state) = setup(Limits::default());
    rejected(
        state.accept_action(&reply("old", NOW - 121), NOW).unwrap(),
        "stale_action",
    );
    rejected(
        state.accept_action(&reply("future", NOW + 6), NOW).unwrap(),
        "stale_action",
    );
    rejected(
        state
            .accept_action(&reply("previous-attachment", NOW - 1), NOW)
            .unwrap(),
        "predates_attachment",
    );
    let skewed = accepted(
        state
            .accept_action(&reply("provider-five-seconds-ahead", NOW + 5), NOW)
            .unwrap(),
    );
    assert_eq!(skewed.expires_at, NOW + 120);
    let command = accepted(state.accept_action(&reply("fresh", NOW), NOW).unwrap());
    assert!(state.pending("attachment-1", NOW + 120).unwrap().is_empty());
    rejected(
        state
            .accept_action(&reply("exact-age-limit", NOW), NOW + 120)
            .unwrap(),
        "stale_action",
    );
    assert!(state.pending("attachment-1", NOW + 121).unwrap().is_empty());
    assert_eq!(
        state.status(&command.id).unwrap(),
        Some(CommandStatus::Expired)
    );
    assert!(matches!(
        state
            .accept_action(&reply("fresh", NOW), NOW + 121)
            .unwrap(),
        AcceptDecision::Duplicate {
            status: CommandStatus::Expired,
            ..
        }
    ));
    assert!(matches!(
        state.pending("attachment-1", NOW),
        Err(StateError::ClockRollback)
    ));
}

#[test]
fn pause_distinguishes_unpublished_cancellation_from_uncertain_exposure() {
    let (_temp, mut state) = setup(Limits::default());
    let unpublished = accepted(
        state
            .accept_action(&reply("unpublished", NOW), NOW)
            .unwrap(),
    );
    let exposed = accepted(state.accept_action(&reply("exposed", NOW), NOW).unwrap());
    state
        .mark_published(std::slice::from_ref(&exposed.id))
        .unwrap();
    state.pause(NOW).unwrap();
    assert_eq!(
        state.status(&unpublished.id).unwrap(),
        Some(CommandStatus::Cancelled)
    );
    assert_eq!(
        state.status(&exposed.id).unwrap(),
        Some(CommandStatus::OutcomeUnknown)
    );
    state.resume().unwrap();
    assert!(state.pending("attachment-1", NOW).unwrap().is_empty());
    rejected(
        state
            .accept_action(&reply("after-resume", NOW), NOW)
            .unwrap(),
        "attachment_inactive",
    );
    assert!(matches!(
        state.transition(&exposed.id, CommandStatus::HandedToGame, NOW),
        Err(StateError::InvalidTransition)
    ));
}

#[test]
fn grant_changes_and_revocation_retire_existing_attachment_authority() {
    let (_temp, mut state) = setup(Limits::default());
    let command = accepted(state.accept_action(&reply("pending", NOW), NOW).unwrap());
    state.approve_grant(&grant(), NOW).unwrap();
    assert_eq!(state.pending("attachment-1", NOW).unwrap().len(), 1);
    let mut changed = grant();
    changed.controller = "replacement-controller".into();
    assert_eq!(
        state.approve_grant(&changed, NOW),
        Err(StateError::GrantIdConflict)
    );
    state.revoke_grant(&changed.id, NOW).unwrap();
    state.approve_grant(&changed, NOW).unwrap();
    assert_eq!(
        state.status(&command.id).unwrap(),
        Some(CommandStatus::Cancelled)
    );
    assert!(state.pending("attachment-1", NOW).unwrap().is_empty());
    assert_eq!(
        state.record_post(
            "grant-1",
            "attachment-1",
            "new-post",
            Some("Exact User"),
            NOW
        ),
        Err(StateError::Inactive)
    );
    state.attach(&attachment("attachment-2", NOW), NOW).unwrap();
    state
        .record_post(
            "grant-1",
            "attachment-2",
            "posted-2",
            Some("Exact User"),
            NOW,
        )
        .unwrap();
    let mut old = reply("old-controller", NOW);
    old.reply_to = "posted-2".into();
    rejected(state.accept_action(&old, NOW).unwrap(), "not_authorized");
    old.controller = "replacement-controller".into();
    accepted(state.accept_action(&old, NOW).unwrap());
    state.revoke_grant("grant-1", NOW).unwrap();
    assert!(state.grants(&pair()).unwrap().is_empty());
    assert!(state.pending("attachment-2", NOW).unwrap().is_empty());
}

#[test]
fn pending_and_ledger_capacity_never_displace_an_accepted_action() {
    let limits = Limits {
        max_pending: 1,
        max_ledger: 2,
        ledger_ttl: 125,
        ..Limits::default()
    };
    let (_temp, mut state) = setup(limits);
    let first = accepted(state.accept_action(&reply("first", NOW), NOW).unwrap());
    rejected(
        state.accept_action(&reply("second", NOW), NOW).unwrap(),
        "queue_full",
    );
    assert_eq!(state.pending("attachment-1", NOW).unwrap()[0].id, first.id);
    state
        .transition(&first.id, CommandStatus::Rejected, NOW)
        .unwrap();
    rejected(
        state.accept_action(&reply("second", NOW), NOW).unwrap(),
        "capacity_fenced",
    );
    rejected(
        state
            .accept_action(&reply("other-same-second", NOW), NOW)
            .unwrap(),
        "capacity_fenced",
    );
    let second = accepted(
        state
            .accept_action(&reply("new-second", NOW + 1), NOW + 1)
            .unwrap(),
    );
    state
        .transition(&second.id, CommandStatus::Rejected, NOW + 1)
        .unwrap();
    rejected(
        state
            .accept_action(&reply("third", NOW + 2), NOW + 2)
            .unwrap(),
        "queue_full",
    );
    match state.accept_action(&reply("first", NOW), NOW + 2).unwrap() {
        AcceptDecision::Duplicate { command_id, status } => {
            assert_eq!(command_id, first.id);
            assert_eq!(status, CommandStatus::Rejected);
        }
        other => panic!("ledger entry was displaced: {other:?}"),
    }
    let later = accepted(
        state
            .accept_action(&reply("later", NOW + 126), NOW + 126)
            .unwrap(),
    );
    assert_ne!(later.id, first.id);
    assert_ne!(later.id, second.id);
}

#[test]
fn capacity_rejection_remains_fenced_after_restart_and_does_not_replace_accepted_dedup() {
    let limits = Limits {
        max_pending: 1,
        ..Limits::default()
    };
    let (temp, mut state) = setup(limits.clone());
    let first = accepted(
        state
            .accept_action(&reply("accepted-before-overflow", NOW), NOW)
            .unwrap(),
    );
    let rejected_action = reply("rejected-before-restart", NOW);
    rejected(
        state.accept_action(&rejected_action, NOW).unwrap(),
        "queue_full",
    );
    drop(state);
    let mut state = PrivateState::open(&temp.path().join("state.sqlite"), limits).unwrap();
    state.attach(&attachment("attachment-2", NOW), NOW).unwrap();
    state.resume().unwrap();
    state
        .record_post(
            "grant-1",
            "attachment-2",
            "posted-1",
            Some("Exact User"),
            NOW,
        )
        .unwrap();
    rejected(
        state.accept_action(&rejected_action, NOW).unwrap(),
        "capacity_fenced",
    );
    assert!(state.pending("attachment-2", NOW).unwrap().is_empty());
    match state
        .accept_action(&reply("accepted-before-overflow", NOW), NOW)
        .unwrap()
    {
        AcceptDecision::Duplicate { command_id, status } => {
            assert_eq!(command_id, first.id);
            assert_eq!(status, CommandStatus::Cancelled);
        }
        other => panic!("accepted duplicate lost its outcome: {other:?}"),
    }
    let fresh = accepted(
        state
            .accept_action(&reply("fresh-after-restart", NOW + 1), NOW + 1)
            .unwrap(),
    );
    assert_eq!(fresh.attachment, "attachment-2");
}

#[test]
fn capacity_fence_is_global_and_conservatively_rejects_older_fresh_arrivals() {
    let limits = Limits {
        max_pending: 1,
        ..Limits::default()
    };
    let (_temp, mut state) = setup(limits);
    let mut slack_grant = grant();
    slack_grant.id = "slack-grant".into();
    slack_grant.service = Service::Slack;
    slack_grant.installation = "slack-installation".into();
    state.approve_grant(&slack_grant, NOW).unwrap();
    state.attach(&attachment("attachment-2", NOW), NOW).unwrap();
    state
        .record_post(
            "grant-1",
            "attachment-2",
            "posted-1",
            Some("Exact User"),
            NOW,
        )
        .unwrap();
    state
        .record_post(
            "slack-grant",
            "attachment-2",
            "slack-post",
            Some("Exact User"),
            NOW,
        )
        .unwrap();
    let first = accepted(state.accept_action(&reply("first", NOW), NOW).unwrap());
    rejected(
        state
            .accept_action(&reply("future-capacity-rejection", NOW + 5), NOW)
            .unwrap(),
        "queue_full",
    );
    state
        .transition(&first.id, CommandStatus::Rejected, NOW)
        .unwrap();
    rejected(
        state
            .accept_action(&reply("arrived-later-but-older", NOW + 1), NOW + 1)
            .unwrap(),
        "capacity_fenced",
    );
    let mut slack_reply = reply("other-provider-after-overflow", NOW + 1);
    slack_reply.service = Service::Slack;
    slack_reply.installation = "slack-installation".into();
    slack_reply.reply_to = "slack-post".into();
    rejected(
        state.accept_action(&slack_reply, NOW + 1).unwrap(),
        "capacity_fenced",
    );
    rejected(
        state
            .accept_action(&reply("same-fence-timestamp", NOW + 5), NOW + 5)
            .unwrap(),
        "capacity_fenced",
    );
    accepted(
        state
            .accept_action(&reply("strictly-newer", NOW + 6), NOW + 6)
            .unwrap(),
    );
}

#[test]
fn mapping_capacity_and_ttl_do_not_overwrite_a_live_reply_destination() {
    let limits = Limits {
        max_mappings: 1,
        mapping_ttl: 2,
        ..Limits::default()
    };
    let (_temp, mut state) = setup(limits);
    assert_eq!(
        state.record_post(
            "grant-1",
            "attachment-1",
            "posted-2",
            Some("Exact User"),
            NOW
        ),
        Err(StateError::Capacity)
    );
    accepted(state.accept_action(&reply("first", NOW), NOW).unwrap());
    state
        .record_post(
            "grant-1",
            "attachment-1",
            "posted-2",
            Some("Exact User"),
            NOW + 3,
        )
        .unwrap();
    rejected(
        state
            .accept_action(&reply("old-map", NOW + 3), NOW + 3)
            .unwrap(),
        "unknown_reply",
    );
    let mut new_reply = reply("new-map", NOW + 3);
    new_reply.reply_to = "posted-2".into();
    accepted(state.accept_action(&new_reply, NOW + 3).unwrap());
}

#[test]
fn private_grants_are_bounded_per_exact_pair_including_updates() {
    let temp = tempfile::tempdir().unwrap();
    let mut state =
        PrivateState::initialize(&temp.path().join("state.sqlite"), Limits::default()).unwrap();
    for index in 0..16 {
        let mut current = grant();
        current.id = format!("grant-{index}");
        current.conversation = format!("conversation-{index}");
        state.approve_grant(&current, NOW).unwrap();
    }
    let mut edit = grant();
    edit.id = "grant-0".into();
    edit.conversation = "conversation-0".into();
    edit.speak = false;
    state.approve_grant(&edit, NOW).unwrap();
    let mut extra = grant();
    extra.id = "seventeenth".into();
    extra.conversation = "unique-capacity-conversation".into();
    assert_eq!(state.approve_grant(&extra, NOW), Err(StateError::Capacity));
    extra.session.account = "other-account".into();
    state.approve_grant(&extra, NOW).unwrap();
    extra.session = pair();
    assert_eq!(
        state.approve_grant(&extra, NOW),
        Err(StateError::GrantIdConflict)
    );
    assert_eq!(state.grants(&pair()).unwrap().len(), 16);
    drop(state);
    let mut state = PrivateState::open(
        &temp.path().join("state.sqlite"),
        Limits {
            max_grants_per_pair: 15,
            ..Limits::default()
        },
    )
    .unwrap();
    let mut over_limit = edit.clone();
    over_limit.speak = true;
    assert_eq!(
        state.approve_grant(&over_limit, NOW),
        Err(StateError::Capacity)
    );
    assert!(state.grants(&pair()).unwrap().contains(&edit));
}

#[test]
fn text_bounds_controls_and_terminal_cleanup_apply_to_the_real_artifact() {
    let (temp, mut state) = setup(Limits::default());
    let mut oversized = reply("too-large", NOW);
    oversized.text = "x".repeat(2049);
    rejected(
        state.accept_action(&oversized, NOW).unwrap(),
        "invalid_action",
    );
    for text in [
        "line\nbreak",
        "tab\there",
        "carriage\rreturn",
        "null\0byte",
        "delete\u{7f}",
    ] {
        let mut control = reply("control", NOW);
        control.text = text.into();
        rejected(
            state.accept_action(&control, NOW).unwrap(),
            "invalid_action",
        );
    }
    let mut valid = reply("maximum", NOW);
    valid.text = "é".repeat(1024);
    let command = accepted(state.accept_action(&valid, NOW).unwrap());
    assert_eq!(
        state.pending("attachment-1", NOW).unwrap()[0].text.len(),
        2048
    );
    assert!(!format!("{command:?}").contains(&valid.text));
    assert_eq!(
        state.transition(&command.id, CommandStatus::HandedToGame, NOW),
        Err(StateError::InvalidTransition)
    );
    state
        .mark_published(std::slice::from_ref(&command.id))
        .unwrap();
    state
        .transition(&command.id, CommandStatus::HandedToGame, NOW)
        .unwrap();
    state
        .transition(&command.id, CommandStatus::HandedToGame, NOW)
        .unwrap();
    assert!(state.pending("attachment-1", NOW).unwrap().is_empty());
    assert_eq!(
        state.transition(&command.id, CommandStatus::Queued, NOW),
        Err(StateError::InvalidTransition)
    );
    drop(state);
    let persisted = fs::read(temp.path().join("state.sqlite")).unwrap();
    assert!(
        !persisted
            .windows(valid.text.len())
            .any(|w| w == valid.text.as_bytes())
    );
}

#[test]
fn private_targets_are_exact_and_bounded() {
    let temp = tempfile::tempdir().unwrap();
    let mut state =
        PrivateState::initialize(&temp.path().join("state.sqlite"), Limits::default()).unwrap();
    let mut invalid = grant();
    invalid.stream = "faction".into();
    invalid.target = None;
    assert_eq!(state.approve_grant(&invalid, NOW), Err(StateError::Invalid));
    invalid.target = Some("x".repeat(129));
    assert_eq!(state.approve_grant(&invalid, NOW), Err(StateError::Invalid));
    invalid.target = Some("x".repeat(128));
    state.approve_grant(&invalid, NOW).unwrap();
    assert_eq!(
        state.grants(&pair()).unwrap()[0].target.as_deref(),
        Some("x".repeat(128).as_str())
    );
}

#[test]
fn terminal_notifications_survive_restart_and_are_claimed_only_once() {
    let (temp, mut state) = setup(Limits::default());
    let command = accepted(
        state
            .accept_action(&reply("phone-reply", NOW), NOW)
            .unwrap(),
    );
    state
        .mark_published(std::slice::from_ref(&command.id))
        .unwrap();
    drop(state);
    let mut state =
        PrivateState::open(&temp.path().join("state.sqlite"), Limits::default()).unwrap();
    assert!(state.take_outcomes(&grant(), NOW).unwrap().is_empty());
    state.attach(&attachment("attachment-2", NOW), NOW).unwrap();
    assert!(state.take_outcomes(&grant(), NOW).unwrap().is_empty());
    state.resume().unwrap();
    assert_eq!(
        state.take_outcomes(&grant(), NOW).unwrap(),
        vec![(command.id.clone(), CommandStatus::OutcomeUnknown)]
    );
    assert!(state.take_outcomes(&grant(), NOW).unwrap().is_empty());
    assert!(state.pending("attachment-2", NOW).unwrap().is_empty());
    drop(state);
    let mut state =
        PrivateState::open(&temp.path().join("state.sqlite"), Limits::default()).unwrap();
    state.attach(&attachment("attachment-3", NOW), NOW).unwrap();
    state.resume().unwrap();
    assert!(state.take_outcomes(&grant(), NOW).unwrap().is_empty());
    assert_eq!(
        state.status(&command.id).unwrap(),
        Some(CommandStatus::OutcomeUnknown)
    );
}

#[test]
fn outcomes_keep_the_original_exact_grant_and_never_follow_changed_authority() {
    let (_temp, mut state) = setup(Limits::default());
    let command = accepted(
        state
            .accept_action(&reply("original-grant", NOW), NOW)
            .unwrap(),
    );
    state
        .transition(&command.id, CommandStatus::Rejected, NOW)
        .unwrap();
    let original = grant();
    let mut changed = original.clone();
    changed.controller = "different-controller".into();
    changed.conversation = "different-conversation".into();
    changed.installation = "different-installation".into();
    changed.session.account = "different-account".into();
    state.revoke_grant(&original.id, NOW).unwrap();
    state.approve_grant(&changed, NOW).unwrap();
    let mut other_attachment = attachment("other-account-attachment", NOW);
    other_attachment.session = changed.session.clone();
    state.attach(&other_attachment, NOW).unwrap();
    assert!(state.take_outcomes(&changed, NOW).unwrap().is_empty());
    assert!(state.take_outcomes(&original, NOW).unwrap().is_empty());
    state.revoke_grant(&changed.id, NOW).unwrap();
    state.approve_grant(&original, NOW).unwrap();
    state
        .attach(&attachment("original-account-attachment", NOW), NOW)
        .unwrap();
    assert_eq!(
        state.take_outcomes(&original, NOW).unwrap(),
        vec![(command.id, CommandStatus::Rejected)]
    );
}

#[test]
fn notification_claims_are_bounded_and_do_not_advance_an_idle_clock_or_file() {
    let (temp, mut state) = setup(Limits::default());
    let path = temp.path().join("state.sqlite");
    let before = fs::read(&path).unwrap();
    assert!(state.take_outcomes(&grant(), NOW + 1).unwrap().is_empty());
    assert_eq!(fs::read(&path).unwrap(), before);
    assert!(state.take_outcomes(&grant(), NOW).unwrap().is_empty());
    let mut ids = Vec::new();
    for index in 0..9 {
        let command = accepted(
            state
                .accept_action(&reply(&format!("terminal-{index}"), NOW), NOW)
                .unwrap(),
        );
        state
            .transition(&command.id, CommandStatus::Rejected, NOW)
            .unwrap();
        ids.push(command.id);
    }
    let first = state.take_outcomes(&grant(), NOW).unwrap();
    assert_eq!(first.len(), 8);
    assert_eq!(
        first.iter().map(|(id, _)| id.clone()).collect::<Vec<_>>(),
        ids[..8]
    );
    assert_eq!(
        state.take_outcomes(&grant(), NOW).unwrap(),
        vec![(ids[8].clone(), CommandStatus::Rejected)]
    );
    let after = fs::read(&path).unwrap();
    assert!(state.take_outcomes(&grant(), NOW + 1).unwrap().is_empty());
    assert_eq!(fs::read(&path).unwrap(), after);
}

#[test]
fn outcomes_require_active_unpaused_authority_and_expire_without_text_resurrection() {
    let limits = Limits {
        ledger_ttl: 125,
        ..Limits::default()
    };
    let (_temp, mut state) = setup(limits);
    let command = accepted(
        state
            .accept_action(&reply("cancelled-on-pause", NOW), NOW)
            .unwrap(),
    );
    state.pause(NOW).unwrap();
    assert!(state.take_outcomes(&grant(), NOW).unwrap().is_empty());
    state.resume().unwrap();
    state.retire_attachment("attachment-1", NOW).unwrap();
    assert!(state.take_outcomes(&grant(), NOW).unwrap().is_empty());
    state.attach(&attachment("attachment-2", NOW), NOW).unwrap();
    assert_eq!(
        state.take_outcomes(&grant(), NOW).unwrap(),
        vec![(command.id, CommandStatus::Cancelled)]
    );
    state
        .record_post(
            "grant-1",
            "attachment-2",
            "posted-2",
            Some("Exact User"),
            NOW,
        )
        .unwrap();
    let mut action = reply("expired-before-report", NOW);
    action.reply_to = "posted-2".into();
    let expired = accepted(state.accept_action(&action, NOW).unwrap());
    assert!(state.pending("attachment-2", NOW + 120).unwrap().is_empty());
    assert_eq!(
        state.status(&expired.id).unwrap(),
        Some(CommandStatus::Expired)
    );
    assert!(state.take_outcomes(&grant(), NOW + 126).unwrap().is_empty());
    assert!(state.pending("attachment-2", NOW + 126).unwrap().is_empty());
    assert_eq!(state.status(&expired.id).unwrap(), None);
}

#[test]
fn unrestricted_whisper_grant_maps_each_observed_counterpart_without_fallback() {
    let temp = tempfile::tempdir().unwrap();
    let mut state =
        PrivateState::initialize(&temp.path().join("state.sqlite"), Limits::default()).unwrap();
    let mut unrestricted = grant();
    unrestricted.target = None;
    state.approve_grant(&unrestricted, NOW).unwrap();
    state.attach(&attachment("attachment-1", NOW), NOW).unwrap();
    state.resume().unwrap();
    assert_eq!(
        state.record_post("grant-1", "attachment-1", "without-counterpart", None, NOW),
        Err(StateError::Inactive)
    );
    assert_eq!(
        state.record_post(
            "grant-1",
            "attachment-1",
            "empty-counterpart",
            Some(""),
            NOW
        ),
        Err(StateError::Inactive)
    );
    state
        .record_post(
            "grant-1",
            "attachment-1",
            "posted-alice",
            Some("Alice"),
            NOW,
        )
        .unwrap();
    state
        .record_post(
            "grant-1",
            "attachment-1",
            "posted-bob",
            Some("Bob Smith"),
            NOW,
        )
        .unwrap();
    assert_eq!(
        state.record_post(
            "grant-1",
            "attachment-1",
            "posted-alice",
            Some("Bob Smith"),
            NOW
        ),
        Err(StateError::Invalid)
    );
    for (posted, target, message) in [
        ("posted-alice", "Alice", "alice-reply"),
        ("posted-bob", "Bob Smith", "bob-reply"),
    ] {
        let mut action = reply(message, NOW);
        action.reply_to = posted.into();
        let command = accepted(state.accept_action(&action, NOW).unwrap());
        assert_eq!(command.target.as_deref(), Some(target));
    }
}

#[test]
fn restricted_whispers_and_group_destinations_require_the_exact_observed_target() {
    let (_temp, mut state) = setup(Limits::default());
    assert_eq!(
        state.record_post(
            "grant-1",
            "attachment-1",
            "wrong-whisper",
            Some("Exact User "),
            NOW
        ),
        Err(StateError::Inactive)
    );
    let mut faction = grant();
    faction.id = "faction-grant".into();
    faction.stream = "faction".into();
    faction.target = Some("faction-instance-1".into());
    state.approve_grant(&faction, NOW).unwrap();
    let mut group_attachment = attachment("group-attachment", NOW);
    group_attachment.export_streams = vec!["faction".into()];
    group_attachment.send_streams = vec!["faction".into()];
    state.attach(&group_attachment, NOW).unwrap();
    assert_eq!(
        state.record_post(
            &faction.id,
            "group-attachment",
            "new-faction",
            Some("faction-instance-2"),
            NOW
        ),
        Err(StateError::Inactive)
    );
    state
        .record_post(
            &faction.id,
            "group-attachment",
            "original-faction",
            Some("faction-instance-1"),
            NOW,
        )
        .unwrap();
    let mut action = reply("faction-reply", NOW);
    action.reply_to = "original-faction".into();
    assert_eq!(
        accepted(state.accept_action(&action, NOW).unwrap())
            .target
            .as_deref(),
        Some("faction-instance-1")
    );
    faction.target = None;
    assert_eq!(state.approve_grant(&faction, NOW), Err(StateError::Invalid));
}

#[test]
fn overlapping_grants_cannot_assign_one_export_to_multiple_controllers() {
    let temp = tempfile::tempdir().unwrap();
    let mut state =
        PrivateState::initialize(&temp.path().join("state.sqlite"), Limits::default()).unwrap();
    let alice = grant();
    state.approve_grant(&alice, NOW).unwrap();
    let mut other = alice.clone();
    other.id = "other-controller".into();
    other.controller = "controller-2".into();
    assert_eq!(
        state.approve_grant(&other, NOW),
        Err(StateError::OverlappingGrant)
    );
    other.target = None;
    assert_eq!(
        state.approve_grant(&other, NOW),
        Err(StateError::OverlappingGrant)
    );
    other.target = Some("Bob".into());
    state.approve_grant(&other, NOW).unwrap();
    let mut changed = alice.clone();
    changed.target = Some("Bob".into());
    assert_eq!(
        state.approve_grant(&changed, NOW),
        Err(StateError::GrantIdConflict)
    );
    changed.target = alice.target.clone();
    changed.controller = "controller-3".into();
    assert_eq!(
        state.approve_grant(&changed, NOW),
        Err(StateError::GrantIdConflict)
    );
    let mut independent = alice;
    independent.id = "independent-conversation".into();
    independent.conversation = "different-conversation".into();
    independent.target = None;
    state.approve_grant(&independent, NOW).unwrap();
}

#[cfg(unix)]
fn private_permissions(path: &Path) {
    use std::os::unix::fs::PermissionsExt;
    fs::set_permissions(path, fs::Permissions::from_mode(0o600)).unwrap();
}

#[cfg(not(unix))]
fn private_permissions(_: &Path) {}

#[cfg(unix)]
#[test]
fn world_readable_files_and_symlinks_are_refused() {
    use std::os::unix::fs::{PermissionsExt, symlink};
    let temp = tempfile::tempdir().unwrap();
    let path = temp.path().join("state.sqlite");
    drop(PrivateState::initialize(&path, Limits::default()).unwrap());
    fs::set_permissions(&path, fs::Permissions::from_mode(0o644)).unwrap();
    assert!(matches!(
        PrivateState::open(&path, Limits::default()),
        Err(StateError::PrivatePermissions)
    ));
    private_permissions(&path);
    let link = temp.path().join("link.sqlite");
    symlink(&path, &link).unwrap();
    assert!(matches!(
        PrivateState::open(&link, Limits::default()),
        Err(StateError::PrivatePermissions)
    ));
}

#[test]
fn unrestricted_whisper_confirmation_requires_an_explicit_target_field() {
    let mut value = serde_json::to_value(grant()).unwrap();
    value.as_object_mut().unwrap().remove("target");
    assert!(serde_json::from_value::<Grant>(value.clone()).is_err());
    value["target"] = serde_json::Value::Null;
    assert_eq!(serde_json::from_value::<Grant>(value).unwrap().target, None);
}

#[test]
fn colliding_ids_cannot_redirect_approved_routes() {
    let (_dir, mut state) = setup(Limits::default());
    let original = grant();
    let edits: &[fn(&mut Grant)] = &[
        |g| g.installation = "other-bot".into(),
        |g| g.controller = "other-controller".into(),
        |g| g.audience = betterchat_companion::state::Audience::Personal,
        |g| g.service = Service::Slack,
        |g| g.conversation = "other-room".into(),
        |g| g.target = Some("Other User".into()),
        |g| g.target = None,
        |g| {
            g.stream = "general".into();
            g.target = None;
        },
        |g| g.session.server = "other-server".into(),
        |g| g.session.account = "other-account".into(),
    ];
    for edit in edits {
        let mut collision = original.clone();
        edit(&mut collision);
        assert_eq!(
            state.approve_grant(&collision, NOW),
            Err(StateError::GrantIdConflict)
        );
    }
    assert_eq!(
        state.grants(&pair()).unwrap().as_slice(),
        std::slice::from_ref(&original)
    );
    let pending = accepted(
        state
            .accept_action(&reply("before-edit", NOW), NOW)
            .unwrap(),
    );
    let mut changed = original;
    changed.mode = ExportMode::Notice;
    changed.speak = false;
    state.approve_grant(&changed, NOW).unwrap();
    assert_eq!(state.grants(&pair()).unwrap(), [changed]);
    assert_eq!(
        state.status(&pending.id).unwrap(),
        Some(CommandStatus::Cancelled)
    );
}

#[test]
fn an_outcome_whose_notice_was_never_sent_can_be_reported_again() {
    let (_temp, mut state) = setup(Limits::default());
    let command = accepted(
        state
            .accept_action(&reply("unsent-notice", NOW), NOW)
            .unwrap(),
    );
    state
        .transition(&command.id, CommandStatus::Rejected, NOW)
        .unwrap();
    let expected = vec![(command.id.clone(), CommandStatus::Rejected)];
    assert_eq!(state.take_outcomes(&grant(), NOW).unwrap(), expected);
    assert!(state.take_outcomes(&grant(), NOW).unwrap().is_empty());
    state.unreport_outcome("grant-1", &command.id).unwrap();
    assert_eq!(state.take_outcomes(&grant(), NOW).unwrap(), expected);
    // Another grant's identifier never reopens this outcome.
    state.unreport_outcome("other-grant", &command.id).unwrap();
    assert!(state.take_outcomes(&grant(), NOW).unwrap().is_empty());
}
