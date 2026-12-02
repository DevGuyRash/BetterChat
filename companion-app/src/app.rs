//! The companion window. It owns one `Core` for the life of the process and
//! drives it through the documented API (docs/companion-api.md); it holds no
//! relay logic of its own.
//!
//! Credentials: token buffers are `Zeroizing`, the text fields' undo history
//! is cleared every frame and their state is removed on save or close, and
//! nothing the window holds is persisted. Credential-store and connection
//! calls run on a worker thread so a keyring prompt never freezes the window.

use std::collections::HashMap;
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Weak, mpsc};
use std::time::{Duration, Instant};

use betterchat_companion::credentials::{
    CredentialKey, CredentialState, CredentialStore, OsCredentialStore, Secret,
};
use betterchat_companion::providers::Service;
use betterchat_companion::service::ServiceStatus;
use betterchat_companion::state::{
    Audience, CommandStatus, ExportMode, Grant, GrantLifetime, SavedGrant, SessionKey,
};
use betterchat_companion::{ControllerBinding, Core, Status};
use eframe::egui::{self, RichText, text_edit::TextEditState};
use zeroize::{Zeroize, Zeroizing};

use crate::style;
use crate::tray::{self, Tray};

const POLL: Duration = Duration::from_millis(500);
/// The core expires a pairing code after five minutes.
const PAIRING_TTL: Duration = Duration::from_secs(300);
const SERVICES: [Service; 3] = [Service::Discord, Service::Slack, Service::Telegram];

/// A stream the window offers routes for, by the core's own stream names.
/// Only the streams the mod's settings page can allow are offered: a route
/// the game can never select would show as approved and never relay.
struct StreamRow {
    id: &'static str,
    label: &'static str,
}

const STREAMS: [StreamRow; 5] = [
    StreamRow {
        id: "whisper",
        label: "Whispers",
    },
    StreamRow {
        id: "general",
        label: "All",
    },
    StreamRow {
        id: "say",
        label: "Say",
    },
    StreamRow {
        id: "shout",
        label: "Shout",
    },
    StreamRow {
        id: "admin",
        label: "Admin",
    },
];

fn stream_label(id: &str) -> &str {
    STREAMS.iter().find(|s| s.id == id).map_or(id, |s| s.label)
}

fn service_name(s: Service) -> &'static str {
    match s {
        Service::Discord => "Discord",
        Service::Slack => "Slack",
        Service::Telegram => "Telegram",
    }
}

/// Each service's own guide for creating the bot; we link rather than
/// maintain screenshots.
fn service_guide(s: Service) -> (&'static str, &'static str) {
    match s {
        Service::Discord => (
            "Create a Discord bot (Discord's guide)",
            "https://docs.discord.com/developers/quick-start/getting-started",
        ),
        Service::Slack => (
            "Create a Slack app with Socket Mode (Slack's guide)",
            "https://docs.slack.dev/apis/events-api/using-socket-mode/",
        ),
        Service::Telegram => (
            "Create a Telegram bot with BotFather (Telegram's guide)",
            "https://core.telegram.org/bots/tutorial",
        ),
    }
}

/// Tokens each service needs, with what the player will recognise them by.
fn service_keys(s: Service) -> &'static [(CredentialKey, &'static str)] {
    match s {
        Service::Discord => &[(CredentialKey::DiscordBot, "Bot token")],
        Service::Slack => &[
            (
                CredentialKey::SlackApp,
                "App-level token (starts with xapp-)",
            ),
            (CredentialKey::SlackBot, "Bot token (starts with xoxb-)"),
        ],
        Service::Telegram => &[(CredentialKey::TelegramBot, "Bot token from BotFather")],
    }
}

fn credential_state_text(state: CredentialState) -> (&'static str, egui::Color32) {
    match state {
        CredentialState::Present => ("Token saved", style::GOOD),
        CredentialState::Missing => ("No token saved", style::FAINT),
        CredentialState::LockedOrDenied => {
            ("Credential store locked or access denied", style::WARN)
        }
        CredentialState::Unavailable => ("Credential store unavailable", style::BAD),
        CredentialState::Invalid => ("Saved token is not valid", style::BAD),
        CredentialState::Ambiguous => (
            "Several saved entries match; forget and save again",
            style::BAD,
        ),
    }
}

fn command_status_text(s: CommandStatus) -> &'static str {
    match s {
        CommandStatus::Queued => "Waiting to be sent in the game",
        CommandStatus::Rejected => "Rejected (not allowed, or no longer valid)",
        CommandStatus::Expired => "Expired before it could be sent",
        CommandStatus::HandedToGame => "Handed to the game (not retried)",
        CommandStatus::OutcomeUnknown => {
            "Outcome unknown: it may or may not have been sent. Check in game before sending again."
        }
        CommandStatus::Cancelled => "Cancelled before it was sent",
    }
}

/// Plain sentences for the core's error codes. Codes are already redacted;
/// unknown ones are shown as they are rather than guessed at.
fn explain(code: &str) -> String {
    match code {
        "already_running" => "BetterChat Relay is already running for this folder. Use the window that is already open.".into(),
        "exchange_missing" | "private_directory" => "This folder has not been set up for the relay yet.".into(),
        "already_initialized_or_unavailable" => "This folder is already set up, or its private records could not be created.".into(),
        "exchange_unavailable" => "The game's BetterChat folder cannot be read or written.".into(),
        "ledger_unavailable" | "ledger" => "The relay's private records cannot be opened. Relaying from the phone is stopped until they can.".into(),
        "unconfirmed_destination" => "Approve a destination before sending a test.".into(),
        "shared_destination_required" => "A shared channel needs its own channel ID; your direct-message chat is personal.".into(),
        "personal_destination_requires_pairing" => "Pair the service before sending to your direct messages.".into(),
        "grant_absent" => "That route was already gone.".into(),
        "grant_revoked_stop_failed" => "Revoked, but telling the game to stop that route failed; the header shows when it stops.".into(),
        "grant_saved_stop_failed" => "Saved, but stopping the route it replaced failed; the header shows when the game stops it.".into(),
        "grant_overlap" => "an approval already covers this; revoke it first to change it (for example to remember a session-only route)".into(),
        "grant_capacity" => "too many approved routes; revoke some first".into(),
        "grant_id_conflict" => "a different approval already uses this name; revoke it and approve again".into(),
        "identity_unverified" => "The game hasn't confirmed this server yet; wait a moment and try again.".into(),
        "pause_pending" => "Still stopping; try again in a moment.".into(),
        "provider_setup_failed" => "Could not start the connection. Check the token and try again.".into(),
        "invalid_grant" => "That route isn't valid (check the stream and its name or group).".into(),
        "grant_rejected" => "The relay refused that route.".into(),
        "session_changed" => "The game session changed (it reconnected, or joined another server or account); approve again for it.".into(),
        "controller_binding_changed" => "Your pairing changed; pair again, then approve.".into(),
        "paused" => "The relay is paused. Resume it to send a test.".into(),
        "test_rejected" => "The test message was refused; check the route and the service connection.".into(),
        "provider offline" | "provider_offline" => "The service isn't connected yet.".into(),
        "worker_failed" | "worker_stopped" => "The relay's background worker stopped; restart the program.".into(),
        other => other.replace('_', " "),
    }
}

struct Notice {
    text: String,
    good: bool,
    at: Instant,
}

const WORKER_GONE: &str = "The window's background worker is not running, so its buttons can't act. Restart BetterChat Relay.";

/// Work that may block on the OS credential store or the network, done off
/// the UI thread.
enum Job {
    Store(Service, Vec<(CredentialKey, Secret)>),
    Connect(Service),
    Forget(Service),
    CheckCredentials,
    /// Resume takes the relay lock and can wait on file or ledger I/O; so do
    /// all of the jobs below, which is why none runs on the UI thread. The
    /// flag is the player's Cancel: checked just before the core is asked.
    Resume(Arc<AtomicBool>),
    Pair(Service),
    Test {
        session: SessionKey,
        id: String,
        label: String,
    },
    Revoke(String),
    /// All rows of one approval, applied in order.
    Approve {
        service: Service,
        session_only: bool,
        rows: Vec<(&'static str, Grant)>,
        /// The game session the player was looking at when they clicked.
        peer_epoch: u64,
    },
    Lookup(String),
}

enum Done {
    Stored(Service, Result<(), String>),
    Connected(Service, Result<(), &'static str>),
    Forgot(Service, Result<(), String>),
    Credentials(Vec<(CredentialKey, CredentialState)>),
    Resumed(Result<(), &'static str>),
    Paired(Service, Result<String, &'static str>),
    Tested(String, Result<String, &'static str>),
    Revoked(Result<(), &'static str>),
    /// One result for the whole approval: the core saves it all or nothing.
    Approved {
        service: Service,
        labels: Vec<&'static str>,
        result: Result<(), &'static str>,
    },
    Looked(Result<Option<CommandStatus>, &'static str>),
}

/// The worker holds the core weakly, so the window stays its owner: when the
/// window exits, the core is dropped there (pausing and joining its workers)
/// rather than on this thread after the process has gone.
fn worker(
    core: Weak<Core>,
    jobs: mpsc::Receiver<Job>,
    done: mpsc::Sender<Done>,
    ctx: egui::Context,
) {
    for job in jobs {
        let Some(core) = core.upgrade() else { break };
        let result = match job {
            Job::Store(service, items) => {
                let mut outcome = Ok(());
                for (key, secret) in items {
                    if let Err(e) = core.store_credential(key, secret) {
                        outcome = Err(e.message().to_string());
                        break;
                    }
                }
                if outcome.is_ok() {
                    // A saved token is useless until connected; do both.
                    let _ = done.send(Done::Stored(service, Ok(())));
                    Done::Connected(service, core.connect(service))
                } else {
                    Done::Stored(service, outcome)
                }
            }
            Job::Connect(service) => Done::Connected(service, core.connect(service)),
            Job::Forget(service) => {
                let mut outcome = Ok(());
                for (key, _) in service_keys(service) {
                    if let Err(e) = OsCredentialStore.remove(*key)
                        && !matches!(e.state(), CredentialState::Missing)
                    {
                        outcome = Err(e.message().to_string());
                    }
                }
                // Restarting the connection without a token stops the
                // service's worker, so a forgotten token stops being used.
                let _ = core.connect(service);
                Done::Forgot(service, outcome)
            }
            Job::Resume(cancel) => {
                let result = core.resume_unless(&cancel);
                if result.is_ok() && cancel.load(Ordering::Acquire) {
                    // Cancelled after the resume committed: stop again here,
                    // before this worker takes its next job.
                    let _ = core.pause();
                }
                Done::Resumed(result)
            }
            Job::Pair(service) => Done::Paired(service, core.begin_pairing(service)),
            Job::Test { session, id, label } => {
                Done::Tested(label, core.test_message(&session, &id))
            }
            Job::Revoke(id) => Done::Revoked(core.revoke(&id)),
            Job::Approve {
                service,
                session_only,
                rows,
                peer_epoch,
            } => {
                // One batch: one transaction and one freshness check, so a
                // multi-stream approval can't stop after its first row.
                let (labels, grants): (Vec<_>, Vec<_>) = rows.into_iter().unzip();
                let lifetime = if session_only {
                    GrantLifetime::Session
                } else {
                    GrantLifetime::Remembered
                };
                Done::Approved {
                    service,
                    labels,
                    result: core.confirm_batch_seen(&grants, lifetime, peer_epoch),
                }
            }
            Job::Lookup(id) => Done::Looked(core.command_status(&id)),
            Job::CheckCredentials => Done::Credentials(
                SERVICES
                    .iter()
                    .flat_map(|s| service_keys(*s).iter())
                    .map(|(key, _)| (*key, OsCredentialStore.status(*key)))
                    .collect(),
            ),
        };
        if done.send(result).is_err() {
            break;
        }
        ctx.request_repaint();
    }
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum WhisperScope {
    Everyone,
    One,
}

/// One row of the approval grid: what may leave the game for one stream.
#[derive(Clone)]
struct Route {
    mode: ExportMode,
    speak: bool,
    target: String,
}

impl Default for Route {
    fn default() -> Self {
        Self {
            mode: ExportMode::Off,
            speak: false,
            target: String::new(),
        }
    }
}

/// An approval draft belongs to one server/account and one service; it is
/// discarded the moment either changes so nothing carries over by accident.
struct Approval {
    for_session: Option<SessionKey>,
    service: Option<Service>,
    personal: bool,
    shared_conversation: String,
    whisper_scope: WhisperScope,
    routes: Vec<Route>,
}

impl Default for Approval {
    fn default() -> Self {
        Self {
            for_session: None,
            service: None,
            personal: true,
            shared_conversation: String::new(),
            // The narrowest choice by default: everyone has to be chosen.
            whisper_scope: WhisperScope::One,
            routes: vec![Route::default(); STREAMS.len()],
        }
    }
}

#[derive(Default)]
struct Setup {
    open: Option<Service>,
    buffers: Vec<Zeroizing<String>>,
    /// Salts the token fields' ids so a fresh setup never meets old state.
    generation: u64,
    pairing: Option<(Service, String, Instant)>,
    confirm_reconnect: Option<Service>,
}

pub struct CompanionApp {
    exchange: PathBuf,
    core: Option<Arc<Core>>,
    startup_error: Option<&'static str>,
    status: Option<Status>,
    poll_error: Option<&'static str>,
    bindings: HashMap<Service, ControllerBinding>,
    grants: Vec<SavedGrant>,
    grants_error: Option<&'static str>,
    /// The identity and generation the cached grants were read for.
    grants_for: Option<(SessionKey, u64)>,
    grants_dirty: bool,
    credentials: HashMap<CredentialKey, CredentialState>,
    busy: HashMap<Service, &'static str>,
    jobs: Option<mpsc::Sender<Job>>,
    done: Option<mpsc::Receiver<Done>>,
    last_poll: Option<Instant>,
    setup: Setup,
    approval: Approval,
    tests: HashMap<String, String>,
    lookup: String,
    lookup_result: Option<String>,
    notice: Option<Notice>,
    tray: Option<Tray>,
    keep_running: bool,
    quitting: bool,
    show_ids: bool,
    /// A Resume is queued or running; clicking again cancels it.
    resume_pending: bool,
    /// Shared with the queued Resume job so Cancel stops it before it runs.
    resume_cancelled: Arc<AtomicBool>,
    /// An approval or revoke is with the worker; its buttons wait.
    grant_job: Option<&'static str>,
}

impl CompanionApp {
    pub fn new(cc: &eframe::CreationContext<'_>, exchange: PathBuf) -> Self {
        style::apply(&cc.egui_ctx);
        let (core, startup_error) = match Core::open(&exchange) {
            Ok(core) => (Some(Arc::new(core)), None),
            Err(e) => (None, Some(e)),
        };
        let mut app = Self {
            exchange,
            core: None,
            startup_error,
            status: None,
            poll_error: None,
            bindings: HashMap::new(),
            grants: Vec::new(),
            grants_error: None,
            grants_for: None,
            grants_dirty: true,
            credentials: HashMap::new(),
            busy: HashMap::new(),
            jobs: None,
            done: None,
            last_poll: None,
            setup: Setup::default(),
            approval: Approval::default(),
            tests: HashMap::new(),
            lookup: String::new(),
            lookup_result: None,
            notice: None,
            tray: Tray::create(),
            keep_running: false,
            quitting: false,
            show_ids: false,
            resume_pending: false,
            resume_cancelled: Arc::default(),
            grant_job: None,
        };
        if let Some(core) = core {
            app.attach_core(core, &cc.egui_ctx);
        }
        app
    }

    fn attach_core(&mut self, core: Arc<Core>, ctx: &egui::Context) {
        let (job_tx, job_rx) = mpsc::channel();
        let (done_tx, done_rx) = mpsc::channel();
        let worker_core = Arc::downgrade(&core);
        let worker_ctx = ctx.clone();
        let spawned = std::thread::Builder::new()
            .name("betterchat-window-worker".into())
            .spawn(move || worker(worker_core, job_rx, done_tx, worker_ctx));
        self.core = Some(core);
        if spawned.is_err() {
            // Without the worker no button can act; say so instead of
            // leaving each one waiting.
            self.say(WORKER_GONE, false);
            return;
        }
        let _ = job_tx.send(Job::CheckCredentials);
        self.jobs = Some(job_tx);
        self.done = Some(done_rx);
    }

    fn submit(&mut self, job: Job) {
        let sent = self
            .jobs
            .as_ref()
            .is_some_and(|jobs| jobs.send(job).is_ok());
        if !sent {
            self.jobs = None;
            self.resume_pending = false;
            self.grant_job = None;
            self.busy.clear();
            self.say(WORKER_GONE, false);
        }
    }

    fn say(&mut self, text: impl Into<String>, good: bool) {
        self.notice = Some(Notice {
            text: text.into(),
            good,
            at: Instant::now(),
        });
    }

    fn report(&mut self, result: Result<(), &'static str>, done: &str) {
        match result {
            Ok(()) => self.say(done, true),
            Err(e) => self.say(explain(e), false),
        }
    }

    fn drain_jobs(&mut self) {
        let Some(rx) = &self.done else { return };
        let results: Vec<Done> = rx.try_iter().collect();
        for result in results {
            match result {
                Done::Stored(service, Ok(())) => {
                    self.busy.insert(service, "Connecting...");
                    self.say("Saved to your credential store. Connecting.", true);
                }
                Done::Stored(service, Err(msg)) => {
                    // Saving stops the service's connection and pairing
                    // first, so neither is valid any more; a partial Slack
                    // save may have stored one of its two tokens.
                    self.busy.remove(&service);
                    self.clear_pairing(service);
                    self.say(
                        format!(
                            "Not saved: {msg}. The {} connection was stopped; check the token and save again.",
                            service_name(service)
                        ),
                        false,
                    );
                    self.submit(Job::CheckCredentials);
                }
                Done::Connected(service, result) => {
                    self.busy.remove(&service);
                    self.clear_pairing(service);
                    self.report(result, "Connecting.");
                    self.submit(Job::CheckCredentials);
                }
                Done::Forgot(service, result) => {
                    self.busy.remove(&service);
                    self.clear_pairing(service);
                    match result {
                        Ok(()) => {
                            self.say(format!("Forgot the {} token.", service_name(service)), true)
                        }
                        Err(msg) => self.say(format!("Could not forget the token: {msg}"), false),
                    }
                    self.submit(Job::CheckCredentials);
                }
                Done::Resumed(result) => {
                    self.resume_pending = false;
                    if self.resume_cancelled.swap(false, Ordering::AcqRel) {
                        if result.is_ok() {
                            // Cancel came after the core had resumed: undo it.
                            let paused = self.core.as_ref().map(|core| core.pause());
                            match paused {
                                Some(Ok(())) => self.say(
                                    "Resume cancelled after it had started; stopping the relay again.",
                                    true,
                                ),
                                Some(Err(e)) => self.say(
                                    format!("Resume cancelled, but stopping failed: {}", explain(e)),
                                    false,
                                ),
                                None => {}
                            }
                        } else {
                            self.say("Resume cancelled; the relay stayed paused.", true);
                        }
                    } else {
                        self.report(result, "Resuming.");
                    }
                }
                Done::Paired(service, result) => match result {
                    Ok(code) => self.setup.pairing = Some((service, code, Instant::now())),
                    Err(e) => self.say(explain(e), false),
                },
                Done::Tested(label, result) => match result {
                    Ok(job) => {
                        if self.tests.len() >= 64
                            && let Some(status) = &self.status
                        {
                            let shown: std::collections::HashSet<&String> = status
                                .recent_transfers
                                .iter()
                                .map(|(_, id, _)| id)
                                .collect();
                            self.tests.retain(|id, _| shown.contains(id));
                        }
                        self.tests.insert(job, label);
                        self.say("Test message queued; watch Activity.", true);
                    }
                    Err(e) => self.say(explain(e), false),
                },
                Done::Revoked(result) => {
                    self.grant_job = None;
                    match result {
                        Ok(()) => self.say(
                            "Revoked. Stopping that route; the header shows when the game confirms.",
                            true,
                        ),
                        Err("grant_absent") => self.say(explain("grant_absent"), true),
                        Err("grant_revoked_stop_failed") => {
                            self.say(explain("grant_revoked_stop_failed"), false)
                        }
                        Err("ledger" | "ledger_unavailable") => self.say(
                            "Not revoked: the relay's private records couldn't be written, so the route is still approved. Try again.",
                            false,
                        ),
                        Err("worker_failed" | "worker_stopped") => self.say(
                            "Not sure it was revoked: the relay's background worker stopped. Restart the program and check this server's approvals.",
                            false,
                        ),
                        Err(e) => self.say(
                            format!("Not revoked, the route is still approved: {}", explain(e)),
                            false,
                        ),
                    }
                    self.grants_dirty = true;
                }
                Done::Approved {
                    service,
                    labels,
                    result,
                } => {
                    self.grant_job = None;
                    self.finish_approval(service, labels, result);
                }
                Done::Looked(result) => {
                    self.lookup_result = Some(match result {
                        Ok(Some(s)) => command_status_text(s).to_string(),
                        Ok(None) => {
                            "No record of that reply (unknown id, or older than a day).".to_string()
                        }
                        Err(e) => explain(e),
                    });
                }
                Done::Credentials(states) => {
                    self.credentials = states.into_iter().collect();
                }
            }
            self.last_poll = None;
        }
    }

    fn poll(&mut self) {
        if self.last_poll.is_some_and(|t| t.elapsed() < POLL) {
            return;
        }
        self.last_poll = Some(Instant::now());
        let Some(core) = self.core.clone() else {
            return;
        };
        match core.status() {
            Ok(status) => {
                if let Some(tray) = &self.tray {
                    tray.set_paused(status.paused);
                }
                // Grants are re-read when the server, or the core's grant
                // generation, changes (that includes session approvals the
                // core expired when the game restarted), or after an action.
                let key = status
                    .identity
                    .clone()
                    .map(|s| (s, status.grants_generation));
                if key != self.grants_for || self.grants_dirty {
                    self.grants_for = key;
                    self.grants_dirty = false;
                    match &status.identity {
                        Some(session) => match core.saved_grants(session) {
                            Ok(g) => {
                                self.grants = g;
                                self.grants_error = None;
                            }
                            Err(e) => {
                                self.grants.clear();
                                self.grants_error = Some(e);
                            }
                        },
                        None => {
                            self.grants.clear();
                            self.grants_error = None;
                        }
                    }
                }
                self.status = Some(status);
                self.poll_error = None;
            }
            Err(e) => self.poll_error = Some(e),
        }
        self.bindings = SERVICES
            .iter()
            .filter_map(|s| core.controller_binding(*s).ok().flatten().map(|b| (*s, b)))
            .collect();
    }

    fn set_up_here(&mut self, ctx: &egui::Context) {
        match Core::initialize(&self.exchange) {
            Ok(core) => {
                self.attach_core(Arc::new(core), ctx);
                self.startup_error = None;
                if self.jobs.is_some() {
                    self.say("Set up. The relay starts paused.", true);
                }
            }
            Err(e) => self.startup_error = Some(e),
        }
    }

    fn toggle_pause(&mut self) {
        let Some(core) = self.core.clone() else {
            return;
        };
        if self.resume_pending {
            // A queued Resume (e.g. behind a credential prompt) can be
            // called off; if it already ran, it is undone when it reports.
            self.resume_cancelled.store(true, Ordering::Release);
            self.say("Cancelling the resume.", true);
            return;
        }
        let paused = self.status.as_ref().is_none_or(|s| s.paused);
        let stop_failed = self
            .status
            .as_ref()
            .is_some_and(|s| s.pause_error.is_some());
        if stop_failed {
            // The core keeps a failed stop retryable; finishing it must not
            // require resuming first.
            let result = core.pause();
            self.report(result, "Stopping...");
        } else if paused {
            self.resume_pending = true;
            self.resume_cancelled.store(false, Ordering::Release);
            self.submit(Job::Resume(Arc::clone(&self.resume_cancelled)));
        } else {
            // Pause never waits on I/O, so it runs here, at once.
            let result = core.pause();
            self.report(result, "Stopping...");
        }
        self.last_poll = None;
    }

    fn clear_pairing(&mut self, service: Service) {
        if self
            .setup
            .pairing
            .as_ref()
            .is_some_and(|(s, _, _)| *s == service)
        {
            self.setup.pairing = None;
        }
    }

    fn handle_tray(&mut self, ctx: &egui::Context) {
        let Some(action) = self.tray.as_ref().and_then(Tray::poll) else {
            return;
        };
        match action {
            tray::Action::Show => {
                ctx.send_viewport_cmd(egui::ViewportCommand::Minimized(false));
                ctx.send_viewport_cmd(egui::ViewportCommand::Focus);
            }
            tray::Action::TogglePause => self.toggle_pause(),
            tray::Action::Quit => {
                self.quitting = true;
                ctx.send_viewport_cmd(egui::ViewportCommand::Close);
            }
        }
    }

    /// Closing exits (and stops relaying) unless "keep running" is on.
    /// Keeping running minimises instead of hiding, so the window stays in the
    /// taskbar (or the desktop's window overview) even where no tray icon
    /// appears.
    fn handle_close(&mut self, ctx: &egui::Context) {
        if ctx.input(|i| i.viewport().close_requested()) && !self.quitting && self.keep_running {
            ctx.send_viewport_cmd(egui::ViewportCommand::CancelClose);
            ctx.send_viewport_cmd(egui::ViewportCommand::Minimized(true));
        }
    }

    // ---- token fields --------------------------------------------------

    fn token_id(&self, service: Service, index: usize) -> egui::Id {
        egui::Id::unique((
            "betterchat-token",
            service.as_str(),
            index,
            self.setup.generation,
        ))
    }

    /// egui keeps a plain copy of a text field's contents in its undo
    /// history, even in password mode; clear it after every frame.
    fn scrub_token_state(ctx: &egui::Context, id: egui::Id) {
        if let Some(mut state) = TextEditState::load(ctx, id) {
            state.clear_undoer();
            state.store(ctx, id);
        }
    }

    /// Forget everything a setup held: buffers (zeroised on drop) and egui's
    /// per-field state.
    fn close_setup(&mut self, ctx: &egui::Context) {
        if let Some(service) = self.setup.open {
            for i in 0..service_keys(service).len() {
                let id = self.token_id(service, i);
                ctx.data_mut(|d| d.remove::<TextEditState>(id));
            }
        }
        self.setup.buffers.clear();
        self.setup.generation += 1;
        self.setup.open = None;
        self.setup.confirm_reconnect = None;
    }

    // ---- views ---------------------------------------------------------

    fn header(&mut self, ui: &mut egui::Ui) {
        ui.add_space(6.0);
        ui.horizontal(|ui| {
            ui.label(RichText::new("BetterChat Relay").size(20.0).strong());
            ui.add_space(8.0);
            let (text, color) = self.state_line();
            style::pill(ui, &text, color);
            ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                if self.core.is_some() {
                    let paused = self.status.as_ref().is_none_or(|s| s.paused);
                    let stop_failed = self
                        .status
                        .as_ref()
                        .is_some_and(|s| s.pause_error.is_some());
                    let label = if stop_failed {
                        "Retry stop"
                    } else if self.resume_pending && !self.resume_cancelled.load(Ordering::Acquire)
                    {
                        "Cancel resume"
                    } else if paused {
                        "Resume relay"
                    } else {
                        "Pause relay"
                    };
                    let button = egui::Button::new(RichText::new(label).size(16.0).strong())
                        .min_size(egui::vec2(150.0, 34.0))
                        .fill(if paused && !stop_failed {
                            style::GOOD.linear_multiply(0.30)
                        } else {
                            style::WARN.linear_multiply(0.30)
                        });
                    if ui.add(button).clicked() {
                        self.toggle_pause();
                    }
                }
            });
        });
        let fresh = self.status.as_ref().is_some_and(|s| s.identity_fresh);
        let game = match self.status.as_ref().and_then(|s| s.identity.as_ref()) {
            Some(s) if fresh => format!(
                "Game: reported by the game as server {} and account {}",
                s.server, s.account
            ),
            Some(s) => format!(
                "Game: server {} and account {} (waiting for the game to confirm)",
                s.server, s.account
            ),
            None => "Game: not connected (start Project Zomboid and join a server with BetterChat)"
                .into(),
        };
        style::dim(ui, game);
        if let Some(core) = &self.core
            && !core.capabilities().identity_and_bounded_read
        {
            style::faint(
                ui,
                "This build keeps relaying from the game switched off until it has been verified in a real game. Service setup and pairing work now; approving a route needs the game connected, and a test message needs an approved route, so both wait for that too.",
            );
        }
        ui.add_space(4.0);
    }

    fn state_line(&self) -> (String, egui::Color32) {
        if self.core.is_none() {
            return ("Not set up".into(), style::DIM);
        }
        if let Some(e) = self.poll_error {
            return (format!("Needs attention: {}", explain(e)), style::BAD);
        }
        let Some(s) = &self.status else {
            return ("Starting".into(), style::DIM);
        };
        if let Some(e) = s.error {
            return (format!("Needs attention: {}", explain(e)), style::BAD);
        }
        if let Some(e) = s.pause_error {
            return (format!("Pause failed: {}", explain(e)), style::BAD);
        }
        if s.pause_requested {
            return ("Stopping...".into(), style::WARN);
        }
        if self.resume_pending && !self.resume_cancelled.load(Ordering::Acquire) {
            return ("Resuming...".into(), style::WARN);
        }
        if s.paused {
            return if s.identity.is_none() {
                // A stop may still be owed to the game; it is delivered when
                // the game next connects, which the player needn't track.
                ("Paused (no game connected)".into(), style::WARN)
            } else if s.stop_pending {
                (
                    "Paused here; waiting for the game to confirm it stopped".into(),
                    style::WARN,
                )
            } else {
                ("Paused".into(), style::WARN)
            };
        }
        if s.stop_pending {
            return (
                "Telling the game to stop a route; waiting for it".into(),
                style::WARN,
            );
        }
        // "Relaying" only when the core says so; every other phase is named.
        match s.phase {
            "active" => ("Relaying".into(), style::GOOD),
            "awaiting_permission" => (
                "Waiting: nothing is both approved here and allowed in game".into(),
                style::WARN,
            ),
            "awaiting_attachment_ack" => ("Connecting to the game".into(), style::WARN),
            "game_evidence_missing" => (
                "Connected; relaying from this game is off in this build".into(),
                style::DIM,
            ),
            "heartbeat_lost" => ("The game stopped responding".into(), style::WARN),
            "stop_requested" => ("Stopping...".into(), style::WARN),
            // Not paused: the game stopped a revoked route and the
            // remaining routes may reattach.
            "game_sending_stopped" => ("Updating routes".into(), style::WARN),
            "too_many_effective_selections" => (
                "Needs attention: too many routes for this server".into(),
                style::BAD,
            ),
            _ if s.identity.is_none() => ("Waiting for the game".into(), style::DIM),
            other => (other.replace('_', " "), style::DIM),
        }
    }

    fn not_set_up(&mut self, ui: &mut egui::Ui) {
        let running_elsewhere = self.startup_error == Some("already_running");
        style::card().show(ui, |ui| {
            if running_elsewhere {
                style::heading(ui, "Already open");
                style::dim(ui, explain("already_running"));
                return;
            }
            style::heading(ui, "Set up the relay");
            if let Some(e) = self.startup_error {
                style::dim(ui, explain(e));
            }
            ui.label(format!("Game folder: {}", self.exchange.display()));
            style::faint(
                ui,
                "BetterChat in the game and this program exchange messages through this folder. Your tokens are never written there.",
            );
            let can_set_up = matches!(self.startup_error, Some("exchange_missing" | "private_directory") | None);
            if ui.add_enabled(can_set_up, egui::Button::new("Set up relay for this folder")).clicked() {
                let ctx = ui.ctx().clone();
                self.set_up_here(&ctx);
            }
        });
    }

    fn services(&mut self, ui: &mut egui::Ui) {
        style::heading(ui, "Services");
        style::faint(
            ui,
            "Connect the apps you want chat relayed to. Tokens go to your system's credential store.",
        );
        for service in SERVICES {
            ui.add_space(4.0);
            self.service_card(ui, service);
        }
    }

    fn provider_status(&self, service: Service) -> Option<ServiceStatus> {
        self.status
            .as_ref()
            .and_then(|s| s.providers.iter().find(|(svc, _)| *svc == service))
            .map(|(_, st)| st.clone())
    }

    /// The service's token state: present only when every key it needs is.
    fn token_state(&self, service: Service) -> Option<CredentialState> {
        let mut overall = None;
        for (key, _) in service_keys(service) {
            let state = *self.credentials.get(key)?;
            if state != CredentialState::Present {
                return Some(state);
            }
            overall = Some(state);
        }
        overall
    }

    /// Whether any key of the service has an entry, valid or not.
    fn anything_saved(&self, service: Service) -> bool {
        service_keys(service).iter().any(|(key, _)| {
            matches!(
                self.credentials.get(key),
                Some(
                    CredentialState::Present
                        | CredentialState::Invalid
                        | CredentialState::Ambiguous
                        | CredentialState::LockedOrDenied
                )
            )
        })
    }

    fn service_state(&self, service: Service) -> (String, egui::Color32) {
        if let Some(busy) = self.busy.get(&service) {
            return ((*busy).into(), style::WARN);
        }
        match self.provider_status(service) {
            Some(ServiceStatus::Connecting) => ("Connecting".into(), style::WARN),
            Some(ServiceStatus::Reconnecting {
                attempt,
                delay_seconds,
                category,
            }) => (
                format!(
                    "Reconnecting ({}) in {delay_seconds}s, try {attempt}",
                    category.replace('_', " ")
                ),
                style::WARN,
            ),
            Some(ServiceStatus::Connected { .. }) => ("Connected".into(), style::GOOD),
            Some(ServiceStatus::Disconnected { category }) => (
                format!("Disconnected: {}", category.replace('_', " ")),
                style::BAD,
            ),
            Some(ServiceStatus::Stopped) => ("Stopped".into(), style::DIM),
            None => match self.token_state(service) {
                Some(CredentialState::Present) => ("Token saved, not connected".into(), style::DIM),
                Some(state) => {
                    let (text, color) = credential_state_text(state);
                    (text.into(), color)
                }
                None => ("Checking...".into(), style::DIM),
            },
        }
    }

    fn service_card(&mut self, ui: &mut egui::Ui, service: Service) {
        let (state, color) = self.service_state(service);
        let binding = self.bindings.get(&service).cloned();
        let connected = matches!(
            self.provider_status(service),
            Some(ServiceStatus::Connected { .. })
        );
        let has_worker = self.provider_status(service).is_some();
        let token_saved = self.token_state(service) == Some(CredentialState::Present);
        let anything_saved = self.anything_saved(service);
        let busy = self.busy.contains_key(&service);
        style::card().show(ui, |ui| {
            ui.set_width(ui.available_width());
            ui.horizontal(|ui| {
                ui.label(RichText::new(service_name(service)).size(15.0).strong());
                style::pill(ui, &state, color);
            });
            match &binding {
                Some(b) => style::dim(ui, format!("Paired with your account {}", b.controller)),
                None => style::faint(ui, "Not paired with your account yet."),
            }
            let open = self.setup.open == Some(service);
            ui.horizontal(|ui| {
                if ui.button(if open { "Close setup" } else { "Set up" }).clicked() {
                    let ctx = ui.ctx().clone();
                    self.close_setup(&ctx);
                    if !open {
                        self.setup.open = Some(service);
                    }
                }
                if token_saved && !has_worker && !busy && ui.button("Connect").clicked() {
                    self.busy.insert(service, "Connecting...");
                    self.submit(Job::Connect(service));
                }
                if has_worker && !busy {
                    // Reconnecting restarts the connection and drops the
                    // pairing, so it asks first.
                    if self.setup.confirm_reconnect == Some(service) {
                        if ui.button("Reconnect and pair again").clicked() {
                            self.setup.confirm_reconnect = None;
                            self.busy.insert(service, "Connecting...");
                            self.submit(Job::Connect(service));
                        }
                        if ui.button("Cancel").clicked() {
                            self.setup.confirm_reconnect = None;
                        }
                    } else if ui.button("Reconnect").clicked() {
                        self.setup.confirm_reconnect = Some(service);
                    }
                }
            });
            if self.setup.confirm_reconnect == Some(service) {
                style::faint(ui, "Reconnecting restarts the connection; you will need to pair your account again before approving new routes.");
            }
            if open {
                ui.separator();
                self.setup_steps(ui, service, binding.is_some(), connected, token_saved, anything_saved);
            }
        });
    }

    fn setup_steps(
        &mut self,
        ui: &mut egui::Ui,
        service: Service,
        paired: bool,
        connected: bool,
        token_saved: bool,
        anything_saved: bool,
    ) {
        let keys = service_keys(service);
        if self.setup.buffers.len() != keys.len() {
            self.setup.buffers = (0..keys.len())
                .map(|_| Zeroizing::new(String::new()))
                .collect();
        }
        let (guide, url) = service_guide(service);
        ui.label(RichText::new("1. Create your bot").strong());
        ui.hyperlink_to(guide, url);

        ui.label(
            RichText::new(if token_saved {
                "2. Replace the token (optional)"
            } else {
                "2. Paste the token"
            })
            .strong(),
        );
        let ctx = ui.ctx().clone();
        for (i, (_, label)) in keys.iter().enumerate() {
            let id = self.token_id(service, i);
            let name = ui.label(RichText::new(*label).color(style::DIM));
            // Always masked: a revealed token could be selected, and on Linux
            // selecting text publishes it to the primary selection.
            let field = egui::TextEdit::singleline(&mut *self.setup.buffers[i])
                .id(id)
                .password(true)
                .desired_width(ui.available_width());
            ui.add(field).labelled_by(name.id);
            Self::scrub_token_state(&ctx, id);
        }
        ui.horizontal(|ui| {
            let ready = self.setup.buffers.iter().all(|b| !b.trim().is_empty());
            let busy = self.busy.contains_key(&service);
            if ui
                .add_enabled(ready && !busy, egui::Button::new("Save and connect"))
                .clicked()
            {
                let items = keys
                    .iter()
                    .zip(self.setup.buffers.iter())
                    .map(|((key, _), b)| (*key, Secret::new(b.trim().to_string())))
                    .collect();
                self.busy.insert(service, "Saving...");
                self.submit(Job::Store(service, items));
                self.close_setup(&ctx);
                self.setup.open = Some(service);
            }
            // Offered for any stored entry, including a half-saved, invalid
            // or ambiguous one, so the player can always start over.
            if anything_saved
                && ui
                    .add_enabled(!busy, egui::Button::new("Forget saved token"))
                    .clicked()
            {
                self.busy.insert(service, "Forgetting...");
                self.submit(Job::Forget(service));
            }
        });

        ui.label(RichText::new("3. Prove it's you").strong());
        let code = self
            .setup
            .pairing
            .as_ref()
            .filter(|(s, _, _)| *s == service)
            .map(|(_, c, at)| (c.clone(), *at));
        match (paired, code) {
            (true, _) => style::dim(ui, "Done: your account is paired."),
            (false, Some((code, at))) if at.elapsed() < PAIRING_TTL => {
                style::dim(
                    ui,
                    format!(
                        "Send this code to your {} bot in a private message (DM) from your own account. Never post it in a shared channel.",
                        service_name(service)
                    ),
                );
                ui.label(
                    RichText::new(code)
                        .size(24.0)
                        .monospace()
                        .strong()
                        .color(style::ACCENT),
                );
                let left = PAIRING_TTL.saturating_sub(at.elapsed()).as_secs();
                style::faint(
                    ui,
                    format!(
                        "Valid for {}:{:02} more. The relay only takes replies from the account that sends it.",
                        left / 60,
                        left % 60
                    ),
                );
            }
            (false, expired) => {
                if expired.is_some() {
                    ui.label(RichText::new("That code expired.").color(style::WARN));
                }
                let label = if expired.is_some() {
                    "Get a new code"
                } else {
                    "Show my pairing code"
                };
                let response = ui.add_enabled(connected, egui::Button::new(label));
                let response = if connected {
                    response
                } else {
                    response.on_disabled_hover_text("Connect the service first.")
                };
                if response.clicked() {
                    self.submit(Job::Pair(service));
                }
            }
        }
    }

    fn servers(&mut self, ui: &mut egui::Ui) {
        style::heading(ui, "Servers and permissions");
        let Some(session) = self.status.as_ref().and_then(|s| s.identity.clone()) else {
            style::faint(
                ui,
                "Join a server in the game. It will appear here, and nothing leaves the game until you approve it.",
            );
            return;
        };
        let phase = self.status.as_ref().map(|s| s.phase).unwrap_or("");
        style::card().show(ui, |ui| {
            ui.set_width(ui.available_width());
            ui.label(RichText::new(format!("{}  ·  {}", session.server, session.account)).strong());
            style::faint(ui, "Reported by the game. Check this is the server and account you joined: another installed mod could report a different one.");
            if let Some(e) = self.grants_error {
                ui.label(RichText::new(format!("Couldn't read this server's approvals: {}", explain(e))).color(style::BAD));
            } else if self.grants.is_empty() {
                style::pill(ui, "Waiting for your approval", style::WARN);
                style::faint(ui, "Nothing from this server is captured until you approve it below.");
            } else {
                self.granted(ui, &session);
                if phase == "awaiting_permission" {
                    ui.label(
                        RichText::new("Nothing approved here is turned on in the game. In Project Zomboid, open Options > Mods > BetterChat and tick the streams you allow to relay.")
                            .color(style::WARN),
                    );
                }
            }
            ui.separator();
            self.approval_form(ui, &session);
        });
    }

    fn granted(&mut self, ui: &mut egui::Ui, session: &SessionKey) {
        let grants = self.grants.clone();
        for saved in grants {
            let g = saved.grant;
            ui.horizontal_wrapped(|ui| {
                let mode = match g.mode {
                    ExportMode::Off => "replies only",
                    ExportMode::Notice => "notify only",
                    ExportMode::Body => "full text",
                };
                let where_to = match g.audience {
                    Audience::Personal => "your DMs".to_string(),
                    Audience::Shared => format!("shared channel {}", g.conversation),
                };
                let lifetime = match saved.lifetime {
                    GrantLifetime::Session => "this session",
                    GrantLifetime::Remembered => "remembered",
                };
                ui.label(format!(
                    "{} → {} {where_to} ({mode}{}, {lifetime})",
                    stream_label(&g.stream),
                    service_name(g.service),
                    if g.speak { ", you can reply" } else { "" }
                ));
                if let Some(t) = &g.target {
                    style::faint(ui, format!("only \"{t}\""));
                }
                if ui.small_button("Send test").clicked() {
                    let to = g
                        .target
                        .as_deref()
                        .map_or(String::new(), |t| format!(" ({t})"));
                    self.submit(Job::Test {
                        session: session.clone(),
                        id: g.id.clone(),
                        label: format!("Test to {}{to}", stream_label(&g.stream)),
                    });
                }
                if ui
                    .add_enabled(
                        self.grant_job.is_none(),
                        egui::Button::new("Revoke").small(),
                    )
                    .clicked()
                {
                    self.grant_job = Some("Revoking...");
                    self.submit(Job::Revoke(g.id.clone()));
                }
            });
        }
    }

    fn approval_form(&mut self, ui: &mut egui::Ui, session: &SessionKey) {
        ui.label(RichText::new("Approve what may leave the game").strong());
        let paired: Vec<Service> = SERVICES
            .into_iter()
            .filter(|s| self.bindings.contains_key(s))
            .collect();
        if paired.is_empty() {
            style::faint(ui, "Pair at least one service first (Services, step 3).");
            return;
        }
        // A draft never carries over to another server or account.
        if self.approval.for_session.as_ref() != Some(session) {
            self.approval = Approval {
                for_session: Some(session.clone()),
                ..Approval::default()
            };
        }
        if self.approval.service.is_none_or(|s| !paired.contains(&s)) {
            let keep_session = self.approval.for_session.clone();
            self.approval = Approval {
                for_session: keep_session,
                service: paired.first().copied(),
                ..Approval::default()
            };
        }
        let before = self.approval.service;
        ui.horizontal(|ui| {
            ui.label("Send to");
            for s in &paired {
                ui.radio_value(&mut self.approval.service, Some(*s), service_name(*s));
            }
        });
        if self.approval.service != before {
            // Changing service starts a fresh draft for it.
            let (keep_session, service) =
                (self.approval.for_session.clone(), self.approval.service);
            self.approval = Approval {
                for_session: keep_session,
                service,
                ..Approval::default()
            };
        }
        ui.horizontal(|ui| {
            ui.radio_value(
                &mut self.approval.personal,
                true,
                "Only me (direct messages)",
            );
            ui.radio_value(
                &mut self.approval.personal,
                false,
                "A shared channel others can read",
            );
        });
        if !self.approval.personal {
            ui.horizontal(|ui| {
                let name = ui.label("Channel ID");
                ui.add(
                    egui::TextEdit::singleline(&mut self.approval.shared_conversation)
                        .hint_text("the shared channel's ID from your app")
                        .desired_width(240.0),
                )
                .labelled_by(name.id);
            });
            style::faint(
                ui,
                "Everyone in that channel reads what you relay. Replies there need extra permissions in some apps (see the guide); replies are only ever accepted from your paired account.",
            );
        }
        egui::Grid::new("routes")
            .num_columns(4)
            .spacing([12.0, 6.0])
            .striped(true)
            .show(ui, |ui| {
                ui.label(RichText::new("Stream").color(style::DIM));
                ui.label(RichText::new("Relay").color(style::DIM));
                ui.label(RichText::new("Replies").color(style::DIM));
                ui.label(RichText::new("Only from / to").color(style::DIM));
                ui.end_row();
                for (i, row) in STREAMS.iter().enumerate() {
                    let route = &mut self.approval.routes[i];
                    let name = ui.label(row.label);
                    egui::ComboBox::from_id_salt(("mode", row.id))
                        .selected_text(match route.mode {
                            ExportMode::Off => "Off",
                            ExportMode::Notice => "Notify only",
                            ExportMode::Body => "Full text",
                        })
                        .show_ui(ui, |ui| {
                            ui.selectable_value(&mut route.mode, ExportMode::Off, "Off");
                            ui.selectable_value(&mut route.mode, ExportMode::Notice, "Notify only");
                            ui.selectable_value(&mut route.mode, ExportMode::Body, "Full text");
                        })
                        .response
                        .labelled_by(name.id);
                    ui.checkbox(&mut route.speak, format!("Reply to {}", row.label));
                    if row.id == "whisper" {
                        ui.horizontal(|ui| {
                            ui.radio_value(
                                &mut self.approval.whisper_scope,
                                WhisperScope::Everyone,
                                "Everyone",
                            );
                            ui.radio_value(
                                &mut self.approval.whisper_scope,
                                WhisperScope::One,
                                "Only",
                            );
                            if self.approval.whisper_scope == WhisperScope::One {
                                ui.add(
                                    egui::TextEdit::singleline(&mut route.target)
                                        .hint_text("exact username")
                                        .desired_width(110.0),
                                )
                                .labelled_by(name.id);
                            }
                        });
                    } else {
                        ui.label("");
                    }
                    ui.end_row();
                }
            });
        let private_on = self
            .approval
            .routes
            .iter()
            .zip(STREAMS.iter())
            .any(|(r, row)| r.mode != ExportMode::Off && matches!(row.id, "whisper" | "admin"));
        if private_on {
            ui.label(RichText::new("Private streams relay other players' words outside the game. Follow your server's rules.").color(style::WARN));
        }
        if let (Some(service), Some(binding)) = (
            self.approval.service,
            self.approval.service.and_then(|s| self.bindings.get(&s)),
        ) {
            let destination = if self.approval.personal {
                format!(
                    "your direct messages with the {} bot (conversation {})",
                    service_name(service),
                    binding.conversation
                )
            } else if self.approval.shared_conversation.trim().is_empty() {
                "a shared channel (enter its ID above)".to_string()
            } else {
                format!(
                    "{} channel {}",
                    service_name(service),
                    self.approval.shared_conversation.trim()
                )
            };
            style::dim(
                ui,
                format!(
                    "Goes to {destination}. Replies are accepted only from your account {}.",
                    binding.controller
                ),
            );
        }
        let fresh =
            self.status.as_ref().is_some_and(|s| s.identity_fresh) && self.grant_job.is_none();
        if let Some(job) = self.grant_job {
            style::dim(ui, job);
        }
        ui.horizontal(|ui| {
            let hint = "Waiting for the game to confirm this server.";
            if ui
                .add_enabled(fresh, egui::Button::new("Approve for this session only"))
                .on_disabled_hover_text(hint)
                .clicked()
            {
                self.approve(session, true);
            }
            if ui
                .add_enabled(fresh, egui::Button::new("Remember for this server"))
                .on_disabled_hover_text(hint)
                .clicked()
            {
                self.approve(session, false);
            }
        });
        if !fresh {
            style::faint(
                ui,
                "Approval opens once the game confirms this server (a few seconds).",
            );
        }
    }

    fn approve(&mut self, session: &SessionKey, session_only: bool) {
        let Some(service) = self.approval.service else {
            return;
        };
        let Some(binding) = self.bindings.get(&service).cloned() else {
            self.say("Pair the service first.", false);
            return;
        };
        let conversation = if self.approval.personal {
            binding.conversation.clone()
        } else {
            let id = self.approval.shared_conversation.trim().to_string();
            if id.is_empty() {
                self.say("Enter the shared channel's ID, or choose Only me.", false);
                return;
            }
            id
        };
        let mut rows: Vec<(&'static str, Grant)> = Vec::new();
        let mut invalid: Vec<String> = Vec::new();
        for (i, row) in STREAMS.iter().enumerate() {
            let route = self.approval.routes[i].clone();
            let speak = route.speak;
            if route.mode == ExportMode::Off && !speak {
                continue;
            }
            let target = match (row.id, self.approval.whisper_scope) {
                ("whisper", WhisperScope::Everyone) => String::new(),
                _ => route.target.trim().to_string(),
            };
            if row.id == "whisper"
                && self.approval.whisper_scope == WhisperScope::One
                && target.is_empty()
            {
                invalid.push("Whispers (enter the exact username, or choose Everyone)".into());
                continue;
            }
            let audience = if self.approval.personal {
                Audience::Personal
            } else {
                Audience::Shared
            };
            let grant = Grant {
                audience,
                id: grant_id(
                    service,
                    row.id,
                    session,
                    audience,
                    &binding.installation,
                    &binding.controller,
                    &conversation,
                    &target,
                    session_only,
                ),
                session: session.clone(),
                service,
                installation: binding.installation.clone(),
                conversation: conversation.clone(),
                controller: binding.controller.clone(),
                stream: row.id.to_string(),
                target: if target.is_empty() {
                    None
                } else {
                    Some(target)
                },
                mode: route.mode,
                speak,
            };
            rows.push((row.label, grant));
        }
        if !invalid.is_empty() {
            // Nothing is sent while any row is incomplete, so the player
            // never ends up with half an approval they didn't intend.
            self.say(format!("Not approved: {}.", invalid.join("; ")), false);
            return;
        }
        if rows.is_empty() {
            self.say("Choose at least one stream to relay or reply to.", false);
            return;
        }
        let Some(peer_epoch) = self.status.as_ref().map(|s| s.peer_epoch) else {
            return;
        };
        self.grant_job = Some("Approving...");
        self.submit(Job::Approve {
            service,
            session_only,
            rows,
            peer_epoch,
        });
    }

    fn finish_approval(
        &mut self,
        service: Service,
        labels: Vec<&'static str>,
        result: Result<(), &'static str>,
    ) {
        let names = labels.join(", ");
        match result {
            Ok(()) | Err("grant_saved_stop_failed") => {
                self.say(format!("Approved: {names}."), true);
                let keep_session = self.approval.for_session.clone();
                self.approval = Approval {
                    for_session: keep_session,
                    service: Some(service),
                    ..Approval::default()
                };
                if result.is_err() {
                    self.say(
                        format!(
                            "Approved: {names}. {}",
                            explain("grant_saved_stop_failed")
                        ),
                        false,
                    );
                }
            }
            Err("ledger" | "ledger_unavailable") => self.say(
                format!(
                    "Nothing was approved: the relay's private records couldn't be written ({names})."
                ),
                false,
            ),
            Err(e) => self.say(
                format!("Nothing was approved ({names}): {}", explain(e)),
                false,
            ),
        }
        self.grants_dirty = true;
        self.last_poll = None;
    }

    fn activity(&mut self, ui: &mut egui::Ui) {
        style::heading(ui, "Activity");
        let Some(status) = self.status.clone() else {
            return;
        };
        if status.game_drops + status.companion_drops > 0 {
            ui.label(
                RichText::new(format!(
                    "Dropped because a queue was full: {} in the game, {} here.",
                    status.game_drops, status.companion_drops
                ))
                .color(style::WARN),
            );
        }
        if status.recent_transfers.is_empty() {
            style::faint(ui, "Nothing relayed yet.");
        }
        egui::ScrollArea::vertical()
            .max_height(200.0)
            .show(ui, |ui| {
                for (service, id, state) in status.recent_transfers.iter().rev() {
                    ui.horizontal(|ui| {
                        style::faint(ui, service_name(*service));
                        if let Some(label) = self.tests.get(id) {
                            ui.label(label);
                        }
                        ui.label(state.replace('_', " "));
                        if self.show_ids {
                            style::faint(ui, id.as_str());
                        }
                    });
                }
            });
        ui.checkbox(&mut self.show_ids, "Show transfer ids");
        ui.add_space(6.0);
        ui.label(RichText::new("Check a phone reply").strong());
        style::faint(
            ui,
            "Before sending a reply again, paste the id your app showed to see what happened to it.",
        );
        ui.horizontal(|ui| {
            let name = ui.label("Reply id");
            ui.add(egui::TextEdit::singleline(&mut self.lookup).desired_width(220.0))
                .labelled_by(name.id);
            if ui.button("Check").clicked() {
                self.lookup_result = Some("Checking...".into());
                self.submit(Job::Lookup(self.lookup.trim().to_string()));
            }
        });
        if let Some(r) = &self.lookup_result {
            style::dim(ui, r.clone());
        }
    }
}

/// A grant id unique to everything that makes a route distinct, so a new
/// approval never collides with a different one (the core refuses a reused
/// id for another route with `grant_id_conflict`). 64-bit FNV-1a over every
/// field; readable parts first for the CLI.
#[allow(clippy::too_many_arguments)]
fn grant_id(
    service: Service,
    stream: &str,
    session: &SessionKey,
    audience: Audience,
    installation: &str,
    controller: &str,
    conversation: &str,
    target: &str,
    session_only: bool,
) -> String {
    let aud = match audience {
        Audience::Personal => "dm",
        Audience::Shared => "shared",
    };
    let lifetime = if session_only {
        "session"
    } else {
        "remembered"
    };
    let mut h: u64 = 0xcbf2_9ce4_8422_2325;
    let parts = [
        service.as_str(),
        stream,
        session.server.as_str(),
        session.account.as_str(),
        aud,
        installation,
        controller,
        conversation,
        target,
        lifetime,
    ];
    for part in parts {
        for b in part.bytes().chain([0]) {
            h = (h ^ u64::from(b)).wrapping_mul(0x0100_0000_01b3);
        }
    }
    format!("{}-{stream}-{aud}-{lifetime}-{h:016x}", service.as_str())
}

impl eframe::App for CompanionApp {
    fn logic(&mut self, ctx: &egui::Context, _frame: &mut eframe::Frame) {
        self.drain_jobs();
        self.poll();
        self.handle_tray(ctx);
        self.handle_close(ctx);
        // Good news fades after a few seconds; problems stay until dismissed.
        if self
            .notice
            .as_ref()
            .is_some_and(|n| n.good && n.at.elapsed() > Duration::from_secs(6))
        {
            self.notice = None;
        }
        // An expired pairing code is useless; don't keep it in memory.
        if let Some((_, code, at)) = &mut self.setup.pairing
            && at.elapsed() >= PAIRING_TTL
            && !code.is_empty()
        {
            code.zeroize();
        }
        ctx.request_repaint_after(POLL);
    }

    fn ui(&mut self, ui: &mut egui::Ui, _frame: &mut eframe::Frame) {
        egui::Panel::top("header")
            .frame(
                egui::Frame::new()
                    .fill(style::PANEL)
                    .inner_margin(egui::Margin::symmetric(14, 6)),
            )
            .show(ui, |ui| self.header(ui));
        egui::Panel::bottom("footer")
            .frame(egui::Frame::new().fill(style::PANEL).inner_margin(egui::Margin::symmetric(14, 6)))
            .show(ui, |ui| {
                // The notice gets its own row so a long message wraps instead
                // of running into the checkbox.
                if let Some(n) = &self.notice {
                    let (text, good) = (n.text.clone(), n.good);
                    ui.horizontal(|ui| {
                        if !good && ui.small_button("Dismiss").clicked() {
                            self.notice = None;
                        }
                        ui.add(
                            egui::Label::new(
                                RichText::new(text).color(if good { style::GOOD } else { style::BAD }),
                            )
                            .wrap(),
                        );
                    });
                }
                ui.checkbox(&mut self.keep_running, "Keep relaying when the window is closed")
                    .on_hover_text("Closing then minimises the window instead of exiting. It stays in your taskbar, and in the tray where your desktop has one.");
            });
        egui::CentralPanel::default().show(ui, |ui| {
            egui::ScrollArea::vertical().show(ui, |ui| {
                // Keep text clear of the scroll bar.
                ui.set_max_width(ui.available_width() - 14.0);
                if self.core.is_none() {
                    self.not_set_up(ui);
                    return;
                }
                ui.columns(2, |cols| {
                    self.services(&mut cols[0]);
                    self.servers(&mut cols[1]);
                    cols[1].add_space(10.0);
                    self.activity(&mut cols[1]);
                });
            });
        });
    }

    fn persist_egui_memory(&self) -> bool {
        false
    }

    /// Exiting stops the relay. Pause here, on the window's thread, so the
    /// stop is applied even if the worker is still waiting on a
    /// credential-store prompt and holding the core.
    fn on_exit(&mut self, _gl: Option<&eframe::glow::Context>) {
        self.jobs = None;
        if let Some(core) = &self.core
            && core.pause().is_ok()
        {
            // pause() only asks the relay thread; give it a moment to apply
            // and publish the stop before the process ends, without hanging
            // the exit if the relay is stuck on I/O.
            let deadline = Instant::now() + Duration::from_secs(2);
            while Instant::now() < deadline && core.status().is_ok_and(|s| s.pause_requested) {
                std::thread::sleep(Duration::from_millis(20));
            }
        }
    }
}
