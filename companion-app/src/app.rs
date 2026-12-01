//! The companion window. It owns one `Core` for the life of the process and
//! drives it through the documented API (docs/companion.md); it holds no relay
//! logic of its own. Nothing it shows is persisted, and token buffers are
//! zeroised as soon as they are handed to the credential store.

use std::path::PathBuf;
use std::time::{Duration, Instant};

use betterchat_companion::credentials::{CredentialKey, Secret};
use betterchat_companion::providers::Service;
use betterchat_companion::service::ServiceStatus;
use betterchat_companion::state::{Audience, ExportMode, Grant, SessionKey};
use betterchat_companion::{Core, Status};
use eframe::egui::{self, RichText};
use zeroize::Zeroizing;

use crate::style;
use crate::tray::{self, Tray};

const POLL: Duration = Duration::from_millis(500);
const SERVICES: [Service; 3] = [Service::Discord, Service::Slack, Service::Telegram];
/// Streams the window offers routes for, with the label players see in game.
const STREAMS: [(&str, &str); 7] = [
    ("whisper", "Whispers"),
    ("general", "All"),
    ("say", "Say"),
    ("yell", "Shout"),
    ("faction", "Faction"),
    ("safehouse", "Safehouse"),
    ("admin", "Admin"),
];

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

/// Plain sentences for the core's error codes. Codes are already redacted;
/// unknown ones are shown as they are rather than guessed at.
fn explain(code: &str) -> String {
    match code {
        "already_running" => "BetterChat Relay is already running for this folder. Use the window that is already open.".into(),
        "exchange_missing" | "private_directory" => "This folder has not been set up for the relay yet.".into(),
        "exchange_unavailable" => "The game's BetterChat folder cannot be read or written.".into(),
        "ledger_unavailable" | "ledger" => "The relay's private records cannot be opened. Relaying from the phone is stopped until they can.".into(),
        "unconfirmed_destination" => "Approve a destination before sending a test.".into(),
        "shared_destination_required" => "A shared channel needs its own channel ID; your direct-message chat is personal.".into(),
        "personal_destination_requires_pairing" => "Pair the service before sending to your direct messages.".into(),
        "revoke_rejected" => "That route was already gone.".into(),
        "provider_setup_failed" => "Could not start the connection. Check the token and try again.".into(),
        other => other.replace('_', " "),
    }
}

struct Notice {
    text: String,
    good: bool,
    at: Instant,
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

struct Approval {
    service: Option<Service>,
    personal: bool,
    /// The shared channel's own ID; the paired chat is always personal.
    shared_conversation: String,
    routes: Vec<Route>,
}

impl Default for Approval {
    fn default() -> Self {
        Self {
            service: None,
            personal: true,
            shared_conversation: String::new(),
            routes: vec![Route::default(); STREAMS.len()],
        }
    }
}

#[derive(Default)]
struct Setup {
    open: Option<Service>,
    buffers: Vec<Zeroizing<String>>,
    reveal: bool,
    pairing_code: Option<(Service, String)>,
}

pub struct CompanionApp {
    exchange: PathBuf,
    core: Option<Core>,
    startup_error: Option<&'static str>,
    status: Option<Status>,
    poll_error: Option<&'static str>,
    grants: Vec<Grant>,
    last_poll: Option<Instant>,
    setup: Setup,
    approval: Approval,
    notice: Option<Notice>,
    tray: Option<Tray>,
    keep_running: bool,
    quitting: bool,
    show_text: bool,
}

impl CompanionApp {
    pub fn new(cc: &eframe::CreationContext<'_>, exchange: PathBuf) -> Self {
        style::apply(&cc.egui_ctx);
        let (core, startup_error) = match Core::open(&exchange) {
            Ok(core) => (Some(core), None),
            Err(e) => (None, Some(e)),
        };
        Self {
            exchange,
            core,
            startup_error,
            status: None,
            poll_error: None,
            grants: Vec::new(),
            last_poll: None,
            setup: Setup::default(),
            approval: Approval::default(),
            notice: None,
            tray: Tray::create(),
            keep_running: false,
            quitting: false,
            show_text: false,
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

    fn poll(&mut self) {
        if self.last_poll.is_some_and(|t| t.elapsed() < POLL) {
            return;
        }
        self.last_poll = Some(Instant::now());
        let Some(core) = &self.core else { return };
        match core.status() {
            Ok(status) => {
                self.grants = match &status.identity {
                    Some(session) => core.grants(session).unwrap_or_default(),
                    None => Vec::new(),
                };
                if let Some(tray) = &self.tray {
                    tray.set_paused(status.paused);
                }
                self.status = Some(status);
                self.poll_error = None;
            }
            Err(e) => self.poll_error = Some(e),
        }
    }

    fn set_up_here(&mut self) {
        match Core::initialize(&self.exchange) {
            Ok(core) => {
                self.core = Some(core);
                self.startup_error = None;
                self.say("Set up. The relay starts paused.", true);
            }
            Err(e) => self.startup_error = Some(e),
        }
    }

    fn toggle_pause(&mut self) {
        let Some(core) = &self.core else { return };
        let paused = self.status.as_ref().is_none_or(|s| s.paused);
        let result = if paused { core.resume() } else { core.pause() };
        self.report(result, if paused { "Resuming." } else { "Stopping..." });
        self.last_poll = None;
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

    /// Closing exits (and stops relaying) unless "keep running" is on and a
    /// tray exists. Keeping running minimises instead of hiding, so the window
    /// can always be brought back from the taskbar even if the tray fails.
    fn handle_close(&mut self, ctx: &egui::Context) {
        if ctx.input(|i| i.viewport().close_requested())
            && !self.quitting
            && self.keep_running
            && self.tray.is_some()
        {
            ctx.send_viewport_cmd(egui::ViewportCommand::CancelClose);
            ctx.send_viewport_cmd(egui::ViewportCommand::Minimized(true));
        }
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
                    let label = if paused {
                        "Resume relay"
                    } else {
                        "Pause relay"
                    };
                    let button = egui::Button::new(RichText::new(label).size(16.0).strong())
                        .min_size(egui::vec2(150.0, 34.0))
                        .fill(if paused {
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
        let game = match self.status.as_ref().and_then(|s| s.identity.as_ref()) {
            Some(s) => format!("Game: connected to server {} as {}", s.server, s.account),
            None => "Game: not connected (start Project Zomboid and join a server with BetterChat)"
                .into(),
        };
        style::dim(ui, game);
        if let Some(core) = &self.core
            && !core.capabilities().identity_and_bounded_read
        {
            style::faint(
                ui,
                "This build keeps relaying from the game switched off until it has been verified in a real game. Service setup, pairing and test messages work now.",
            );
        }
        ui.add_space(4.0);
    }

    fn state_line(&self) -> (String, egui::Color32) {
        if self.core.is_none() {
            return ("Not set up".into(), style::FAINT);
        }
        if let Some(e) = self.poll_error {
            return (format!("Needs attention: {}", explain(e)), style::BAD);
        }
        let Some(s) = &self.status else {
            return ("Starting".into(), style::FAINT);
        };
        if let Some(e) = s.error {
            return (format!("Needs attention: {}", explain(e)), style::BAD);
        }
        if s.paused {
            return if s.stop_acknowledged || s.identity.is_none() {
                ("Paused".into(), style::WARN)
            } else {
                ("Stopping...".into(), style::WARN)
            };
        }
        // "Relaying" only when the core says so; every other phase is named.
        match s.phase {
            "active" => ("Relaying".into(), style::GOOD),
            "awaiting_permission" => ("Waiting for your approval".into(), style::WARN),
            "awaiting_attachment_ack" => ("Connecting to the game".into(), style::WARN),
            "game_evidence_missing" => (
                "Connected; relaying from this game is off in this build".into(),
                style::FAINT,
            ),
            "heartbeat_lost" => ("The game stopped responding".into(), style::WARN),
            "stop_requested" => ("Stopping...".into(), style::WARN),
            "game_sending_stopped" => ("Paused".into(), style::WARN),
            "too_many_effective_selections" => (
                "Needs attention: too many routes for this server".into(),
                style::BAD,
            ),
            _ if s.identity.is_none() => ("Waiting for the game".into(), style::FAINT),
            other => (other.replace('_', " "), style::FAINT),
        }
    }

    fn not_set_up(&mut self, ui: &mut egui::Ui) {
        style::card().show(ui, |ui| {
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
            if ui
                .add_enabled(can_set_up, egui::Button::new("Set up relay for this folder"))
                .clicked()
            {
                self.set_up_here();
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

    fn service_state(&self, service: Service) -> (String, egui::Color32) {
        let found = self
            .status
            .as_ref()
            .and_then(|s| s.providers.iter().find(|(svc, _)| *svc == service))
            .map(|(_, st)| st.clone());
        match found {
            None => ("Not set up".into(), style::FAINT),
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
            Some(ServiceStatus::Stopped) => ("Stopped".into(), style::FAINT),
        }
    }

    fn service_card(&mut self, ui: &mut egui::Ui, service: Service) {
        let (state, color) = self.service_state(service);
        let binding = self
            .core
            .as_ref()
            .and_then(|c| c.controller_binding(service).ok().flatten());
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
                if ui
                    .button(if open { "Close setup" } else { "Set up" })
                    .clicked()
                {
                    self.setup.buffers.clear();
                    self.setup.reveal = false;
                    self.setup.open = if open { None } else { Some(service) };
                }
                // Reconnect only means something for a service already set up.
                let known = self
                    .status
                    .as_ref()
                    .is_some_and(|st| st.providers.iter().any(|(svc, _)| *svc == service));
                if known
                    && ui.button("Reconnect").clicked()
                    && let Some(core) = &self.core
                {
                    let r = core.connect(service);
                    self.report(r, "Connecting.");
                }
            });
            if open {
                ui.separator();
                self.setup_steps(ui, service, binding.is_some());
            }
        });
    }

    fn setup_steps(&mut self, ui: &mut egui::Ui, service: Service, paired: bool) {
        let keys = service_keys(service);
        if self.setup.buffers.len() != keys.len() {
            self.setup.buffers = (0..keys.len())
                .map(|_| Zeroizing::new(String::new()))
                .collect();
        }
        let (guide, url) = service_guide(service);
        ui.label(RichText::new("1. Create your bot").strong());
        ui.hyperlink_to(guide, url);

        ui.label(RichText::new("2. Paste the token").strong());
        for (i, (_, label)) in keys.iter().enumerate() {
            style::dim(ui, *label);
            let field = egui::TextEdit::singleline(&mut *self.setup.buffers[i])
                .password(!self.setup.reveal)
                .desired_width(f32::INFINITY);
            let response = ui.add(field);
            // Revealed tokens hide again as soon as the field loses focus.
            if response.lost_focus() {
                self.setup.reveal = false;
            }
        }
        ui.horizontal(|ui| {
            ui.checkbox(&mut self.setup.reveal, "Show");
            let ready = self.setup.buffers.iter().all(|b| !b.trim().is_empty());
            if ui
                .add_enabled(ready, egui::Button::new("Save and connect"))
                .clicked()
            {
                self.save_tokens(service);
            }
        });

        ui.label(RichText::new("3. Prove it's you").strong());
        let code = self
            .setup
            .pairing_code
            .as_ref()
            .filter(|(s, _)| *s == service)
            .map(|(_, c)| c.clone());
        match (paired, code) {
            (true, _) => style::dim(ui, "Done: your account is paired."),
            (false, Some(code)) => {
                style::dim(
                    ui,
                    format!(
                        "Send this code to your {} bot from your own account:",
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
                style::faint(
                    ui,
                    "The relay only takes replies from the account that sends this code.",
                );
            }
            (false, None) => {
                if ui.button("Show my pairing code").clicked()
                    && let Some(core) = &self.core
                {
                    match core.begin_pairing(service) {
                        Ok(c) => self.setup.pairing_code = Some((service, c)),
                        Err(e) => self.say(explain(e), false),
                    }
                }
            }
        }
    }

    fn save_tokens(&mut self, service: Service) {
        let Some(core) = &self.core else { return };
        let keys = service_keys(service);
        let buffers = std::mem::take(&mut self.setup.buffers);
        let mut failed = None;
        for ((key, _), buffer) in keys.iter().zip(buffers) {
            // The Zeroizing buffer is cleared when it drops; the Secret takes
            // its own zeroised copy.
            let secret = Secret::new(buffer.trim().to_string());
            if let Err(e) = core.store_credential(*key, secret) {
                failed = Some(e.message());
                break;
            }
        }
        self.setup.reveal = false;
        match failed {
            Some(msg) => self.say(format!("Not saved: {msg}"), false),
            None => {
                let r = core.connect(service);
                self.report(r, "Saved to the credential store. Connecting.");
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
        style::card().show(ui, |ui| {
            ui.set_width(ui.available_width());
            ui.label(RichText::new(format!("{}  ·  {}", session.server, session.account)).strong());
            if self.grants.is_empty() {
                style::pill(ui, "Waiting for your approval", style::WARN);
                style::faint(
                    ui,
                    "Nothing from this server is captured until you approve it below.",
                );
            } else {
                self.granted(ui, &session);
            }
            ui.separator();
            self.approval_form(ui, &session);
        });
    }

    fn granted(&mut self, ui: &mut egui::Ui, session: &SessionKey) {
        let grants = self.grants.clone();
        for g in grants {
            ui.horizontal(|ui| {
                let label = STREAMS
                    .iter()
                    .find(|(id, _)| *id == g.stream)
                    .map_or(g.stream.as_str(), |(_, l)| l);
                let mode = match g.mode {
                    ExportMode::Off => "replies only",
                    ExportMode::Notice => "notify only",
                    ExportMode::Body => "full text",
                };
                ui.label(format!(
                    "{label} → {} ({mode}{})",
                    service_name(g.service),
                    if g.speak { ", you can reply" } else { "" }
                ));
                if let Some(t) = &g.target {
                    style::faint(ui, format!("only \"{t}\""));
                }
                if ui.small_button("Send test").clicked()
                    && let Some(core) = &self.core
                {
                    match core.test_message(session, &g.id) {
                        Ok(_) => self.say("Test message queued.", true),
                        Err(e) => self.say(explain(e), false),
                    }
                }
                if ui.small_button("Revoke").clicked()
                    && let Some(core) = &self.core
                {
                    let r = core.revoke(&g.id);
                    self.report(r, "Revoked. Stopping that route...");
                    self.last_poll = None;
                }
            });
        }
    }

    fn approval_form(&mut self, ui: &mut egui::Ui, session: &SessionKey) {
        ui.label(RichText::new("Approve what may leave the game").strong());
        let paired: Vec<Service> = SERVICES
            .into_iter()
            .filter(|s| {
                self.core
                    .as_ref()
                    .is_some_and(|c| c.controller_binding(*s).ok().flatten().is_some())
            })
            .collect();
        if paired.is_empty() {
            style::faint(ui, "Pair at least one service first (Services, step 3).");
            return;
        }
        if self.approval.service.is_none_or(|s| !paired.contains(&s)) {
            self.approval.service = paired.first().copied();
        }
        ui.horizontal(|ui| {
            ui.label("Send to");
            for s in &paired {
                ui.radio_value(&mut self.approval.service, Some(*s), service_name(*s));
            }
        });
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
                ui.label("Channel ID");
                ui.add(
                    egui::TextEdit::singleline(&mut self.approval.shared_conversation)
                        .hint_text("the shared channel's ID from your app")
                        .desired_width(240.0),
                );
            });
            style::faint(
                ui,
                "Everyone in that channel will read what you relay. Replies are still only accepted from your paired account.",
            );
        }
        egui::Grid::new("routes")
            .num_columns(4)
            .spacing([12.0, 6.0])
            .striped(true)
            .show(ui, |ui| {
                ui.label(RichText::new("Stream").color(style::DIM));
                ui.label(RichText::new("Relay").color(style::DIM));
                ui.label(RichText::new("Reply as me").color(style::DIM));
                ui.label(RichText::new("Only from / to").color(style::DIM));
                ui.end_row();
                for (i, (id, label)) in STREAMS.iter().enumerate() {
                    let route = &mut self.approval.routes[i];
                    ui.label(*label);
                    egui::ComboBox::from_id_salt(("mode", *id))
                        .selected_text(match route.mode {
                            ExportMode::Off => "Off",
                            ExportMode::Notice => "Notify only",
                            ExportMode::Body => "Full text",
                        })
                        .show_ui(ui, |ui| {
                            ui.selectable_value(&mut route.mode, ExportMode::Off, "Off");
                            ui.selectable_value(&mut route.mode, ExportMode::Notice, "Notify only");
                            ui.selectable_value(&mut route.mode, ExportMode::Body, "Full text");
                        });
                    ui.checkbox(&mut route.speak, "");
                    let needs_target = matches!(*id, "faction" | "safehouse");
                    let hint = if needs_target {
                        "exact group name (required)"
                    } else if *id == "whisper" {
                        "everyone, or one exact name"
                    } else {
                        ""
                    };
                    if needs_target || *id == "whisper" {
                        ui.add(
                            egui::TextEdit::singleline(&mut route.target)
                                .hint_text(hint)
                                .desired_width(170.0),
                        );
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
            .any(|(r, (id, _))| {
                r.mode != ExportMode::Off
                    && matches!(*id, "whisper" | "faction" | "safehouse" | "admin")
            });
        if private_on {
            ui.label(
                RichText::new("Private streams relay other players' words outside the game. Follow your server's rules.")
                    .color(style::WARN),
            );
        }
        ui.horizontal(|ui| {
            if ui.button("Approve for this session only").clicked() {
                self.approve(session, true);
            }
            if ui.button("Remember for this server").clicked() {
                self.approve(session, false);
            }
        });
    }

    fn approve(&mut self, session: &SessionKey, session_only: bool) {
        let (Some(core), Some(service)) = (&self.core, self.approval.service) else {
            return;
        };
        let Some(binding) = core.controller_binding(service).ok().flatten() else {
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
        let mut approved = 0;
        let mut problem = None;
        for (i, (id, _)) in STREAMS.iter().enumerate() {
            let route = self.approval.routes[i].clone();
            if route.mode == ExportMode::Off && !route.speak {
                continue;
            }
            let target = route.target.trim();
            if matches!(*id, "faction" | "safehouse") && target.is_empty() {
                problem = Some(format!("{} needs the exact group name.", STREAMS[i].1));
                continue;
            }
            let grant = Grant {
                audience: if self.approval.personal {
                    Audience::Personal
                } else {
                    Audience::Shared
                },
                id: format!("{}-{}-{}", service.as_str(), id, session_hash(session)),
                session: session.clone(),
                service,
                installation: binding.installation.clone(),
                conversation: conversation.clone(),
                controller: binding.controller.clone(),
                stream: (*id).to_string(),
                target: if target.is_empty() {
                    None
                } else {
                    Some(target.to_string())
                },
                mode: route.mode,
                speak: route.speak,
            };
            let r = if session_only {
                core.confirm_session(&grant)
            } else {
                core.confirm(&grant)
            };
            match r {
                Ok(()) => approved += 1,
                Err(e) => problem = Some(explain(e)),
            }
        }
        match (approved, problem) {
            (_, Some(p)) => self.say(p, false),
            (0, None) => self.say("Choose at least one stream to relay or reply to.", false),
            (n, None) => {
                self.say(
                    format!("Approved {n} route{}.", if n == 1 { "" } else { "s" }),
                    true,
                );
                self.approval = Approval::default();
            }
        }
        self.last_poll = None;
    }

    fn activity(&mut self, ui: &mut egui::Ui) {
        style::heading(ui, "Activity");
        let Some(status) = &self.status else { return };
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
            .max_height(220.0)
            .show(ui, |ui| {
                for (service, id, state) in status.recent_transfers.iter().rev() {
                    ui.horizontal(|ui| {
                        style::faint(ui, service_name(*service));
                        ui.label(state.replace('_', " "));
                        if self.show_text {
                            style::faint(ui, id.as_str());
                        }
                    });
                }
            });
        ui.checkbox(&mut self.show_text, "Show transfer ids");
    }
}

/// A short stable suffix so a server's grant ids do not collide with another
/// server's.
fn session_hash(s: &SessionKey) -> String {
    let mut h: u32 = 2_166_136_261;
    for b in s.server.bytes().chain([0]).chain(s.account.bytes()) {
        h = (h ^ u32::from(b)).wrapping_mul(16_777_619);
    }
    format!("{h:08x}")
}

impl eframe::App for CompanionApp {
    fn logic(&mut self, ctx: &egui::Context, _frame: &mut eframe::Frame) {
        self.poll();
        self.handle_tray(ctx);
        self.handle_close(ctx);
        if self
            .notice
            .as_ref()
            .is_some_and(|n| n.at.elapsed() > Duration::from_secs(6))
        {
            self.notice = None;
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
                ui.horizontal(|ui| {
                    let tray_ok = self.tray.is_some();
                    ui.add_enabled(tray_ok, egui::Checkbox::new(&mut self.keep_running, "Keep relaying when the window is closed"))
                        .on_disabled_hover_text("No system tray is available, so closing the window always stops the relay.");
                    if let Some(n) = &self.notice {
                        ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                            ui.label(RichText::new(&n.text).color(if n.good { style::GOOD } else { style::BAD }));
                        });
                    }
                });
            });
        egui::CentralPanel::default().show(ui, |ui| {
            egui::ScrollArea::vertical().show(ui, |ui| {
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
}
