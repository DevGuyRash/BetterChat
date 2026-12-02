use crate::{
    exchange::Exchange,
    policy::{self, Hello, Selection},
    providers::{OutgoingMessage, Service},
    service::{OutgoingJob, ProviderWorker, SendOutcome, ServiceStatus, WorkerEvent},
    state::{
        AcceptDecision, Attachment, CommandStatus, Grant, GrantLifetime, PrivateState, SessionKey,
    },
    wire::{Frame, Record},
};
use std::{
    collections::HashMap,
    sync::{
        Arc,
        atomic::{AtomicU64, Ordering},
    },
    time::{Duration, Instant, SystemTime, UNIX_EPOCH},
};
use tokio::sync::oneshot;
use uuid::Uuid;

type Result<T> = std::result::Result<T, &'static str>;
pub(crate) fn now() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_secs() as i64
}
fn nonce() -> String {
    Uuid::new_v4().simple().to_string()
}
fn fields(values: &[&str]) -> Record {
    values.iter().map(|s| s.to_string()).collect()
}

#[derive(Default, Clone, Debug)]
pub struct Status {
    pub phase: &'static str,
    pub identity: Option<SessionKey>,
    pub identity_fresh: bool,
    pub paused: bool,
    pub stop_acknowledged: bool,
    pub stop_pending: bool,
    pub pause_requested: bool,
    pub pause_error: Option<&'static str>,
    pub grants_generation: u64,
    /// Counts game sessions: it changes whenever the game reports a new
    /// incarnation or session, so a queued approval can name the one it saw.
    pub peer_epoch: u64,
    pub game_drops: u64,
    pub companion_drops: u64,
    pub recent_transfers: std::collections::VecDeque<(Service, String, &'static str)>,
    pub error: Option<&'static str>,
    pub providers: Vec<(Service, ServiceStatus)>,
}
#[derive(Clone, Copy, Debug)]
pub struct Capabilities {
    pub identity_and_bounded_read: bool,
    pub exports: &'static [&'static str],
    pub sends: &'static [&'static str],
    pub services: &'static [Service],
}
// Reviewed real-game probes and provider smoke checks populate each list independently.
pub(crate) const BUILD_EVIDENCE: Capabilities = Capabilities {
    identity_and_bounded_read: false,
    exports: &[],
    sends: &[],
    services: &[],
};
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ControllerBinding {
    pub installation: String,
    pub conversation: String,
    pub controller: String,
}
struct Pairing {
    installation: String,
    code: String,
    expires: Instant,
}
struct Peer {
    hello: Hello,
    seen: Instant,
}
struct Active {
    id: String,
    selection: Selection,
    grants: Vec<Grant>,
    effective: Selection,
    confirmed: bool,
}
enum PostKind {
    Chat,
    Feedback(Option<oneshot::Sender<()>>),
    Test,
}

/// An outcome notice in flight: the ledger row it reports, to reopen if the notice is never sent.
struct OutcomeNotice {
    grant_id: String,
    command_id: String,
    send_started: oneshot::Receiver<()>,
}

struct Posting {
    target: Option<String>,
    grant: Grant,
    attachment: String,
}

pub(crate) struct Relay {
    pub db: PrivateState,
    pub pause_requests: Arc<AtomicU64>,
    exchange: Exchange,
    workers: HashMap<Service, ProviderWorker>,
    pub status: Status,
    evidence: Capabilities,
    challenge: String,
    pairing: HashMap<Service, Pairing>,
    pub bindings: HashMap<Service, ControllerBinding>,
    process: String,
    epoch: u32,
    publish_failures: u8,
    heartbeat: u32,
    peer: Option<Peer>,
    pub identity_fresh_until: Option<Instant>,
    active: Option<Active>,
    acks: [Option<Record>; 2],
    ingested_generations: [u32; 2],
    posted: HashMap<String, Posting>,
    notices: Vec<OutcomeNotice>,
    published_command: Option<String>,
    seen_slots: [Option<(String, u32)>; 2],
}
impl Relay {
    pub fn new(db: PrivateState, exchange: Exchange, evidence: Capabilities) -> Self {
        Self {
            db,
            pause_requests: Arc::default(),
            exchange,
            workers: HashMap::new(),
            status: Status {
                paused: true,
                phase: "waiting_for_game",
                ..Status::default()
            },
            evidence,
            challenge: nonce(),
            pairing: Default::default(),
            bindings: Default::default(),
            process: nonce(),
            epoch: 0,
            publish_failures: 0,
            heartbeat: 0,
            peer: None,
            identity_fresh_until: None,
            active: None,
            acks: [None, None],
            ingested_generations: [0; 2],
            posted: HashMap::new(),
            notices: Vec::new(),
            published_command: None,
            seen_slots: [None, None],
        }
    }

    pub fn cut(&mut self) -> Result<()> {
        self.cut_keeping_feedback(false)
    }
    /// A Pause ends game work but not the approval, so feedback to the controller survives it.
    fn cut_keeping_feedback(&mut self, keep_feedback: bool) -> Result<()> {
        self.status.identity_fresh = false;
        self.identity_fresh_until = None;
        self.epoch = self.epoch.checked_add(1).ok_or("epoch_exhausted")?;
        self.challenge = format!("{}-{}", self.process, self.epoch);
        self.heartbeat = 0;
        self.status.stop_pending |= self.status.paused && self.status.stop_acknowledged;
        self.status.stop_acknowledged = false;
        self.acks = [None, None];
        self.ingested_generations = [0; 2];
        self.posted.clear();
        self.published_command = None;
        for w in self.workers.values_mut() {
            let _ = if keep_feedback {
                w.pause_keeping_feedback()
            } else {
                w.set_paused(true)
            };
        }
        if let Some(a) = self.active.take() {
            self.db
                .retire_attachment(&a.id, now())
                .map_err(|_| "ledger")?;
        }
        Ok(())
    }
    fn publish_stop(&mut self) -> Result<()> {
        match self.publish(Vec::new()) {
            Err(reason @ ("exchange_replace" | "exchange_write")) => {
                self.status.error = Some(reason);
                Ok(())
            }
            result => result,
        }
    }
    pub fn revoke_attachment(&mut self) -> Result<()> {
        let retired = self.cut();
        self.status.phase = "stop_requested";
        self.status.stop_pending = true;
        let published = self.publish_stop();
        retired.and(published)
    }
    pub fn connect_worker(&mut self, worker: ProviderWorker) {
        self.workers.insert(worker.service(), worker);
    }
    pub fn disconnect_worker(&mut self, service: Service) -> Result<()> {
        if self.workers.contains_key(&service) {
            self.revoke_attachment()?;
            drop(self.workers.remove(&service));
            self.reset_pairing(service);
        }
        Ok(())
    }
    pub fn shutdown_workers(&mut self) -> Result<()> {
        self.workers.clear();
        self.settle_notices()
    }
    pub fn pause(&mut self) -> Result<()> {
        if self.status.paused && (self.status.stop_pending || self.status.stop_acknowledged) {
            return self.db.pause(now()).map_err(|_| "ledger");
        }
        self.status.paused = true;
        self.status.phase = "stop_requested";
        self.status.stop_pending = true;
        let retired = self.cut_keeping_feedback(true);
        let published = self.publish_stop();
        let saved = self.db.pause(now()).map_err(|_| "ledger");
        published.and(retired).and(saved)
    }
    pub fn resume(&mut self) -> Result<()> {
        if !self.status.paused {
            return Ok(());
        }
        self.cut()?;
        self.db.resume().map_err(|_| "ledger")?;
        self.status.paused = false;
        self.status.stop_pending = false;
        self.status.error = None;
        self.status.phase = "awaiting_game";
        Ok(())
    }
    pub fn begin_pairing(&mut self, service: Service) -> Result<String> {
        let Some(ServiceStatus::Connected { installation, .. }) =
            self.workers.get(&service).map(|w| w.status())
        else {
            return Err("provider_offline");
        };
        let code = format!("BC-{}", &nonce()[..16]);
        self.bindings.remove(&service);
        self.pairing.insert(
            service,
            Pairing {
                installation,
                code: code.clone(),
                expires: Instant::now() + Duration::from_secs(300),
            },
        );
        Ok(code)
    }
    pub fn reset_pairing(&mut self, service: Service) {
        self.pairing.remove(&service);
        self.bindings.remove(&service);
    }
    pub fn confirm_batch(&mut self, grants: &[Grant], lifetime: GrantLifetime) -> Result<()> {
        if grants.is_empty() {
            return Err("invalid_grant");
        }
        if grants.len() > 16 {
            return Err("grant_capacity");
        }
        for grant in grants {
            self.validate_approval(grant)?;
        }
        if self
            .db
            .save_grants(grants, now(), lifetime)
            .map_err(|error| match error {
                crate::state::StateError::OverlappingGrant => "grant_overlap",
                crate::state::StateError::Capacity => "grant_capacity",
                crate::state::StateError::GrantIdConflict => "grant_id_conflict",
                crate::state::StateError::Invalid => "grant_rejected",
                _ => "ledger",
            })?
        {
            self.grant_changed()
                .map_err(|_| "grant_saved_stop_failed")?;
        }
        Ok(())
    }
    fn validate_approval(&self, g: &Grant) -> Result<()> {
        if !crate::policy::scope(&g.stream, g.target.as_deref().unwrap_or("")) {
            return Err("invalid_grant");
        }
        let binding = self.bindings.get(&g.service);
        if let Some(b) = binding
            && (b.installation != g.installation || b.controller != g.controller)
        {
            return Err("controller_binding_changed");
        }
        let personal = binding.is_some_and(|b| b.conversation == g.conversation);
        match g.audience {
            crate::state::Audience::Personal if !personal => {
                return Err("personal_destination_requires_pairing");
            }
            crate::state::Audience::Shared if personal => {
                return Err("shared_destination_required");
            }
            _ => {}
        }
        if !self.live_session(&g.session) {
            return Err("session_changed");
        }
        if self
            .identity_fresh_until
            .is_none_or(|until| Instant::now() >= until)
        {
            return Err("identity_unverified");
        }
        Ok(())
    }

    pub fn revoke_grant(&mut self, id: &str) -> Result<()> {
        self.db
            .revoke_grant(id, now())
            .map_err(|error| match error {
                crate::state::StateError::GrantAbsent => "grant_absent",
                _ => "ledger",
            })?;
        self.grant_changed()
            .map_err(|_| "grant_revoked_stop_failed")
    }

    fn grant_changed(&mut self) -> Result<()> {
        self.status.grants_generation = self.status.grants_generation.wrapping_add(1);
        // The grant transaction already retired this attachment and its commands.
        if self.active.take().is_none() {
            // No game attachment to retire. Invalidate outstanding provider jobs
            // without rotating a live challenge between approvals in the same form.
            for worker in self.workers.values() {
                let _ = worker.set_paused(true);
            }
            return Ok(());
        }
        self.status.stop_pending = true;
        self.status.phase = "stop_requested";
        self.cut()?;
        self.publish(Vec::new())
            .inspect_err(|reason| self.status.error = Some(*reason))
    }

    fn clear_session_grants(&mut self) -> Result<()> {
        if self.db.clear_session().map_err(|_| "ledger")? {
            self.status.grants_generation = self.status.grants_generation.wrapping_add(1);
        }
        Ok(())
    }
    pub fn live_session(&self, session: &SessionKey) -> bool {
        self.peer.as_ref().is_some_and(|p| {
            &p.hello.session == session && p.seen.elapsed() < Duration::from_secs(5)
        })
    }
    pub fn poll(&mut self) {
        match self.tick() {
            Ok(()) => {
                self.publish_failures = 0;
                self.status.error = None;
            }
            Err(reason) => {
                let transient = matches!(reason, "exchange_replace" | "exchange_write");
                self.publish_failures = if transient {
                    self.publish_failures.saturating_add(1)
                } else {
                    0
                };
                if !self.status.paused && (!transient || self.publish_failures >= 3) {
                    let _ = self.pause();
                }
                self.status.error = Some(reason);
            }
        }
    }
    pub fn tick(&mut self) -> Result<()> {
        if self
            .peer
            .as_ref()
            .is_some_and(|p| p.seen.elapsed() > Duration::from_secs(5))
        {
            self.identity_fresh_until = None;
            self.status.identity_fresh = false;
            self.cut()?;
            self.clear_session_grants()?;
            self.peer = None;
            self.status.phase = "heartbeat_lost";
            self.status.identity = None;
        }
        let was_paused = self.status.paused;
        if was_paused {
            self.events()?;
        }
        let mut updates = Vec::new();
        for (i, name) in ["control-0.log", "control-1.log"].into_iter().enumerate() {
            match self.exchange.read(name) {
                Ok(Some(f)) => {
                    let identity = (f.attachment.clone(), f.generation);
                    if self.seen_slots[i].as_ref() != Some(&identity) {
                        self.seen_slots[i] = Some(identity);
                        updates.push(policy::hello(f)?);
                    }
                }
                Ok(None) => (),
                Err("unsupported_version") => return Err("incompatible"),
                // A torn alternate is expected while Lua overwrites it.
                Err("invalid_framing" | "checksum_mismatch") => (),
                Err(e) => return Err(e),
            }
        }
        updates.sort_by_key(|h| (h.challenge == self.challenge, h.generation));
        if let Some(h) = updates.pop() {
            self.observe(h)?;
        }
        if !was_paused {
            self.events()?;
        }
        if self.pause_requests.load(Ordering::Acquire) != 0 {
            return Ok(());
        }
        let mut records = Vec::new();
        let mut publishing = None;
        if self.active.as_ref().is_some_and(|a| a.confirmed) {
            self.ingest()?;
            let a = self.active.as_ref().unwrap();
            let pending = self.db.pending(&a.id, now()).map_err(|_| "ledger")?;
            if let Some(cmd) = pending.into_iter().next() {
                let permitted = a.grants.iter().any(|g| {
                    g.id == cmd.grant_id
                        && policy::permission(
                            g,
                            &a.selection,
                            &cmd.stream,
                            cmd.target.as_deref().unwrap_or(""),
                        )
                        .speak
                });
                if permitted {
                    records.push(fields(&[
                        "send",
                        &cmd.id,
                        &cmd.stream,
                        cmd.target.as_deref().unwrap_or(""),
                        &cmd.text,
                        &cmd.expires_at.to_string(),
                    ]));
                    if self.pause_requests.load(Ordering::Acquire) != 0 {
                        return Ok(());
                    }
                    self.db
                        .mark_published(std::slice::from_ref(&cmd.id))
                        .map_err(|_| "ledger")?;
                    publishing = Some(cmd.id);
                } else {
                    self.db
                        .transition(&cmd.id, CommandStatus::Rejected, now())
                        .map_err(|_| "ledger")?;
                }
            }
        }
        // After marking exposure, the write is in flight. Only skip an unclaimed snapshot.
        if publishing.is_none() && self.pause_requests.load(Ordering::Acquire) != 0 {
            return Ok(());
        }
        self.publish(records)?;
        self.published_command = publishing;
        Ok(())
    }
    fn observe(&mut self, h: Hello) -> Result<()> {
        let replaced = self
            .peer
            .as_ref()
            .is_none_or(|p| p.hello.incarnation != h.incarnation || p.hello.session != h.session);
        if !replaced
            && self
                .peer
                .as_ref()
                .is_some_and(|p| p.hello.generation >= h.generation)
        {
            return Ok(());
        }
        let changed = self
            .active
            .as_ref()
            .is_some_and(|a| a.selection != h.selection);
        self.identity_fresh_until = None;
        self.status.identity_fresh = false;
        if replaced {
            self.status.peer_epoch = self.status.peer_epoch.wrapping_add(1);
            self.clear_session_grants()?;
        }
        if replaced || changed {
            self.cut()?;
        }
        self.status.identity = Some(h.session.clone());
        self.status.game_drops = h.drops;
        if h.challenge == self.challenge {
            self.status.identity_fresh = true;
            self.identity_fresh_until = Some(Instant::now() + Duration::from_secs(5));
            if self.status.stop_acknowledged && !h.attachment.is_empty() {
                self.status.stop_acknowledged = false;
                self.status.stop_pending = true;
                self.status.phase = "stop_requested";
            }
            if self.status.paused || self.status.stop_pending {
                if h.attachment.is_empty() {
                    self.status.stop_acknowledged = true;
                    self.status.stop_pending = false;
                    self.status.phase = "game_sending_stopped";
                }
            } else if !self.evidence.identity_and_bounded_read {
                self.status.phase = "game_evidence_missing";
            } else if let Some(a) = &mut self.active {
                if h.attachment == a.id && h.revision == "1" {
                    a.confirmed = true;
                    self.status.phase = "active";
                    for w in self.workers.values_mut() {
                        let _ = w.set_paused(false);
                    }
                    for (id, status) in &h.results {
                        if *status == CommandStatus::Queued {
                            continue;
                        }
                        if self.published_command.as_ref() == Some(id)
                            && self.db.status(id).map_err(|_| "ledger")?
                                == Some(CommandStatus::Queued)
                        {
                            self.db
                                .transition(id, *status, now())
                                .map_err(|_| "ledger")?;
                            self.published_command = None;
                        }
                    }
                } else if a.confirmed {
                    self.cut()?;
                }
            } else {
                let mut grants = self.db.grants(&h.session).map_err(|_| "ledger")?;
                grants.retain(|g| self.evidence.services.contains(&g.service));
                for g in &mut grants {
                    if !self.evidence.exports.contains(&g.stream.as_str()) {
                        g.mode = crate::state::ExportMode::Off;
                    }
                    g.speak &= self.evidence.sends.contains(&g.stream.as_str());
                }
                let rights = policy::effective(&grants, &h.selection);
                if rights.len() > 16 {
                    self.status.phase = "too_many_effective_selections";
                } else if rights.is_empty() {
                    self.status.phase = "awaiting_permission";
                } else {
                    let id = nonce();
                    self.db
                        .attach(
                            &Attachment {
                                id: id.clone(),
                                session: h.session.clone(),
                                created_at: now(),
                                export_streams: rights
                                    .iter()
                                    .filter(|(_, p)| p.level > 0)
                                    .map(|((s, _), _)| s.clone())
                                    .collect(),
                                send_streams: rights
                                    .iter()
                                    .filter(|(_, p)| p.speak)
                                    .map(|((s, _), _)| s.clone())
                                    .collect(),
                            },
                            now(),
                        )
                        .map_err(|_| "ledger")?;
                    self.active = Some(Active {
                        id,
                        grants,
                        selection: h.selection.clone(),
                        effective: rights,
                        confirmed: false,
                    });
                    self.status.phase = "awaiting_attachment_ack";
                    self.status.stop_acknowledged = false;
                }
            }
        }
        self.peer = Some(Peer {
            hello: h,
            seen: Instant::now(),
        });
        Ok(())
    }

    fn publish(&mut self, commands: Vec<Record>) -> Result<()> {
        let Some(peer) = &self.peer else {
            return Ok(());
        };
        let active = self.active.as_ref();
        let id = active.map_or("", |a| a.id.as_str());
        let mut records = vec![fields(&[
            "policy",
            &peer.hello.incarnation,
            id,
            if id.is_empty() { "0" } else { "1" },
        ])];
        if let Some(a) = active {
            for ((s, t), p) in &a.effective {
                records.push(fields(&[
                    "select",
                    s,
                    t,
                    ["off", "notice", "body"][p.level as usize],
                    if p.speak { "1" } else { "0" },
                ]));
            }
        }
        records.extend(self.acks.iter().flatten().cloned());
        records.extend(commands);
        self.heartbeat = self.heartbeat.checked_add(1).ok_or("heartbeat_exhausted")?;
        self.exchange.publish(&Frame {
            attachment: self.challenge.clone(),
            generation: self.heartbeat,
            first_sequence: 1,
            records,
        })
    }
    fn ingest(&mut self) -> Result<()> {
        let active = self.active.as_ref().unwrap();
        let mut jobs = Vec::new();
        for (i, name) in ["outbox-0.log", "outbox-1.log"].into_iter().enumerate() {
            let f = match self.exchange.read(name) {
                Ok(Some(f)) => f,
                Ok(None)
                | Err(
                    "invalid_framing"
                    | "checksum_mismatch"
                    | "invalid_utf8"
                    | "invalid_counter"
                    | "invalid_record"
                    | "invalid_escape"
                    | "invalid_attachment"
                    | "unsupported_version"
                    | "invalid_file"
                    | "frame_too_large",
                ) => continue,
                Err(e) => return Err(e),
            };
            let ack = fields(&[
                "ack",
                &i.to_string(),
                &f.attachment,
                &f.generation.to_string(),
                &f.first_sequence.to_string(),
                &f.last_sequence().map_err(|_| "range")?.to_string(),
            ]);
            if self.acks[i].as_ref() == Some(&ack) {
                continue;
            }
            if f.attachment == active.id {
                if f.generation <= self.ingested_generations[i] {
                    continue;
                }
                self.ingested_generations[i] = f.generation;
                if f.records.len() > 8 {
                    return Err("outbox_count");
                }
                for r in &f.records {
                    let [tag, stream, target, author, body, mode, observed] = r.as_slice() else {
                        return Err("invalid_chat");
                    };
                    if tag != "chat"
                        || !policy::destination(stream, target)
                        || !policy::clean(author, 128)
                        || !(mode == "notice" && body.is_empty()
                            || mode == "body"
                                && body.len() <= 2048
                                && !body.bytes().any(|b| b.is_ascii_control()))
                    {
                        return Err("invalid_chat");
                    }
                    let t = observed.parse::<i32>().map_err(|_| "invalid_chat_time")?;
                    if t < 0 || t.to_string() != *observed {
                        return Err("invalid_chat_time");
                    }
                    if !(0..120).contains(&(now() - i64::from(t))) {
                        self.status.companion_drops = self.status.companion_drops.saturating_add(1);
                        continue;
                    }
                    for g in &active.grants {
                        let p = policy::permission(g, &active.selection, stream, target);
                        if p.level == 0 {
                            continue;
                        }
                        let text = if p.level == 1 || mode == "notice" {
                            if stream == "whisper" && author != target {
                                format!("Whisper from {author} to {target}")
                            } else {
                                format!("New {stream} from {author}")
                            }
                        } else if stream == "whisper" && author != target {
                            format!("[whisper to {target}] {author}: {body}")
                        } else {
                            format!("[{stream}] {author}: {body}")
                        };
                        jobs.push((
                            g.clone(),
                            active.id.clone(),
                            (!target.is_empty()).then(|| target.clone()),
                            text,
                            i64::from(t) + 120,
                        ));
                    }
                }
            }
            self.acks[i] = Some(ack);
        }
        for (g, attachment, target, text, expires) in jobs {
            let id = nonce();
            if self.send(&g, &id, text, expires, PostKind::Chat) {
                self.posted.insert(
                    id,
                    Posting {
                        grant: g,
                        attachment,
                        target,
                    },
                );
            } else {
                self.status.companion_drops = self.status.companion_drops.saturating_add(1);
            }
        }
        Ok(())
    }
    fn send(&self, g: &Grant, id: &str, text: String, expires_unix: i64, kind: PostKind) -> bool {
        let Some(w) = self.workers.get(&g.service) else {
            return false;
        };
        if !matches!(w.status(),ServiceStatus::Connected{installation,..} if installation==g.installation)
        {
            return false;
        }
        let message = OutgoingMessage {
            conversation: g.conversation.clone(),
            text,
            idempotency_key: id[..id.len().min(24)].into(),
        };
        let job = OutgoingJob {
            id: id.into(),
            expected_installation: g.installation.clone(),
            expires_unix,
            message,
        };
        let result = match kind {
            PostKind::Chat => w.submit(job, false, Some(self.pause_requests.clone()), None),
            PostKind::Test => w.submit(job, true, Some(self.pause_requests.clone()), None),
            PostKind::Feedback(send_started) => w.submit(job, true, None, send_started),
        };
        result.is_ok()
    }
    fn feedback(
        &self,
        g: &Grant,
        id: &str,
        outcome: &str,
        send_started: Option<oneshot::Sender<()>>,
    ) {
        self.send(
            g,
            &nonce(),
            format!("BetterChat request {id}: {outcome}"),
            now() + 120,
            PostKind::Feedback(send_started),
        );
    }
    pub fn test_post(&mut self, g: &Grant) -> Result<String> {
        if self.status.paused || self.pause_requests.load(Ordering::Acquire) != 0 {
            return Err("paused");
        }
        if !self.workers.contains_key(&g.service) {
            return Err("provider_offline");
        }
        let id = nonce();
        if self.send(
            g,
            &id,
            "BetterChat connection test".into(),
            now() + 120,
            PostKind::Test,
        ) {
            Ok(id)
        } else {
            Err("test_rejected")
        }
    }
    fn events(&mut self) -> Result<()> {
        let mut events = Vec::new();
        self.status.providers.clear();
        for (service, w) in &mut self.workers {
            self.status.providers.push((*service, w.status()));
            for _ in 0..32 {
                if let Some(event) = w.try_event() {
                    events.push((*service, event))
                } else {
                    break;
                }
            }
        }
        let mut error = None;
        for (service, event) in events {
            let receipt = match &event {
                WorkerEvent::Incoming { receipt_id, .. } => Some(*receipt_id),
                _ => None,
            };
            let decision = self.handle_event(service, event);
            if let Some(id) = receipt
                && self.workers[&service].acknowledge(id).is_err()
            {
                error = Some("worker_stopped");
            }
            if let Err(reason) = decision {
                error = Some(reason);
            }
        }
        if let Some(reason) = error {
            return Err(reason);
        }
        self.settle_notices()?;
        if let Some(a) = self.active.as_ref().filter(|a| a.confirmed) {
            for g in &a.grants {
                let route_key = (g.stream.clone(), g.target.clone().unwrap_or_default());
                let may_speak = a.selection.keys().chain(std::iter::once(&route_key)).any(
                    |(stream, target)| policy::permission(g, &a.selection, stream, target).speak,
                );
                let connected=self.workers.get(&g.service).is_some_and(|worker|
                    matches!(worker.status(), ServiceStatus::Connected{installation,paused:false} if installation==g.installation));
                if !may_speak || !connected {
                    continue;
                }
                for (id, status) in self.db.take_outcomes(g, now()).map_err(|_| "ledger")? {
                    let outcome = match status {
                        CommandStatus::HandedToGame => "handed to the game",
                        CommandStatus::OutcomeUnknown => {
                            "outcome unknown; a new request could repeat this message"
                        }
                        CommandStatus::Cancelled => "cancelled before publication",
                        CommandStatus::Rejected => "rejected",
                        CommandStatus::Expired => "expired",
                        CommandStatus::Queued => return Err("nonterminal_report"),
                    };
                    let (started, send_started) = oneshot::channel();
                    self.feedback(g, &id, outcome, Some(started));
                    self.notices.push(OutcomeNotice {
                        grant_id: g.id.clone(),
                        command_id: id,
                        send_started,
                    });
                }
            }
        }
        Ok(())
    }
    fn settle_notices(&mut self) -> Result<()> {
        use oneshot::error::TryRecvError;

        let mut result = Ok(());
        self.notices
            .retain_mut(|notice| match notice.send_started.try_recv() {
                Ok(()) => false,
                Err(TryRecvError::Empty) => true,
                Err(TryRecvError::Closed) => {
                    // A dropped sender proves the job never reached the provider send.
                    if self
                        .db
                        .unreport_outcome(&notice.grant_id, &notice.command_id)
                        .is_err()
                    {
                        result = Err("ledger");
                        return true;
                    }
                    false
                }
            });
        result
    }
    fn handle_event(&mut self, service: Service, event: WorkerEvent) -> Result<()> {
        match event {
            WorkerEvent::Incoming {
                receipt_id: _,
                reply,
                paused,
            } => {
                if reply.reply_to.is_empty() {
                    if self.pairing.get(&service).is_some_and(|p| {
                        p.expires > Instant::now()
                            && p.installation == reply.installation
                            && p.code == reply.text
                    }) {
                        self.bindings.insert(
                            service,
                            ControllerBinding {
                                installation: reply.installation,
                                conversation: reply.conversation,
                                controller: reply.controller,
                            },
                        );
                        self.pairing.remove(&service);
                    }
                    return Ok(());
                }
                let decision = if reply.text.is_empty() {
                    AcceptDecision::Rejected(
                        "message content unavailable; mention the bot or use a confirmed DM",
                    )
                } else if paused || self.pause_requests.load(Ordering::Acquire) != 0 {
                    AcceptDecision::Rejected("paused")
                } else {
                    self.db.accept_action(&reply, now()).map_err(|_| "ledger")?
                };
                let approved = if let Some(session) = self.status.identity.as_ref() {
                    self.db
                        .grants(session)
                        .map_err(|_| "ledger")?
                        .into_iter()
                        .find(|g| {
                            g.service == service
                                && g.installation == reply.installation
                                && g.controller == reply.controller
                                && g.conversation == reply.conversation
                        })
                } else {
                    None
                };
                match decision {
                    AcceptDecision::Accepted(cmd) => {
                        let g = self
                            .active
                            .as_ref()
                            .filter(|a| a.confirmed)
                            .and_then(|a| {
                                a.grants.iter().find(|g| {
                                    g.id == cmd.grant_id
                                        && policy::permission(
                                            g,
                                            &a.selection,
                                            &cmd.stream,
                                            cmd.target.as_deref().unwrap_or(""),
                                        )
                                        .speak
                                })
                            })
                            .cloned();
                        if let Some(g) = g {
                            self.feedback(&g, &cmd.id, "queued", None);
                        } else {
                            self.db
                                .transition(&cmd.id, CommandStatus::Rejected, now())
                                .map_err(|_| "ledger")?;
                        }
                    }
                    AcceptDecision::Rejected(reason) => {
                        if let Some(g) = approved {
                            self.feedback(&g, &reply.message_id, reason, None);
                        }
                    }
                    AcceptDecision::Duplicate { .. } => (),
                }
            }
            WorkerEvent::Outgoing { id, outcome } => {
                let posting = self.posted.remove(&id);
                let outcome = match outcome {
                    SendOutcome::Posted { message_id } => {
                        let mut posted = "posted";
                        if let Some(p) = posting {
                            let mapping = self.db.record_post(
                                &p.grant.id,
                                &p.attachment,
                                &message_id,
                                p.target.as_deref(),
                                now(),
                            );
                            match mapping {
                                Err(crate::state::StateError::Capacity) => {
                                    posted = "posted_without_reply_mapping";
                                    self.status.companion_drops =
                                        self.status.companion_drops.saturating_add(1);
                                }
                                other => other.map_err(|_| "ledger")?,
                            }
                        }
                        posted
                    }
                    SendOutcome::Rejected { .. } => "rejected",
                    SendOutcome::OutcomeUnknown => "outcome_unknown",
                };
                if self.status.recent_transfers.len() >= 64 {
                    self.status.recent_transfers.pop_front();
                }
                self.status
                    .recent_transfers
                    .push_back((service, id, outcome));
            }
        }
        Ok(())
    }
}

#[cfg(test)]
#[path = "../tests/support/roundtrip.rs"]
mod roundtrip;
#[cfg(test)]
#[path = "../tests/support/shared_lifecycle.rs"]
mod shared_lifecycle;
