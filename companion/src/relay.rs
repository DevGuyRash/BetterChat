use crate::{
    exchange::Exchange,
    policy::{self, Hello, Selection},
    providers::{OutgoingMessage, Service},
    service::{OutgoingJob, ProviderWorker, SendOutcome, ServiceStatus, WorkerEvent},
    state::{AcceptDecision, Attachment, CommandStatus, Grant, PrivateState, SessionKey},
    wire::{Frame, Record},
};
use std::{
    collections::HashMap,
    time::{Duration, Instant, SystemTime, UNIX_EPOCH},
};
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
    pub paused: bool,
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
struct Posting {
    target: Option<String>,
    grant: Grant,
    attachment: String,
}

pub(crate) struct Relay {
    pub db: PrivateState,
    exchange: Exchange,
    pub workers: HashMap<Service, ProviderWorker>,
    pub status: Status,
    evidence: Capabilities,
    challenge: String,
    heartbeat: u32,
    peer: Option<Peer>,
    active: Option<Active>,
    acks: [Option<Record>; 2],
    ingested_generations: [u32; 2],
    posted: HashMap<String, Posting>,
    decisions: std::collections::HashSet<String>,
    seen_slots: [Option<(String, u32)>; 2],
}
impl Relay {
    pub fn new(db: PrivateState, exchange: Exchange, evidence: Capabilities) -> Self {
        Self {
            db,
            exchange,
            workers: HashMap::new(),
            status: Status {
                paused: true,
                phase: "waiting_for_game",
                ..Status::default()
            },
            evidence,
            challenge: nonce(),
            heartbeat: 0,
            peer: None,
            active: None,
            acks: [None, None],
            ingested_generations: [0; 2],
            posted: HashMap::new(),
            decisions: Default::default(),
            seen_slots: [None, None],
        }
    }

    pub fn cut(&mut self) -> Result<()> {
        self.challenge = nonce();
        self.heartbeat = 0;
        self.acks = [None, None];
        self.ingested_generations = [0; 2];
        self.posted.clear();
        self.decisions.clear();
        for w in self.workers.values_mut() {
            let _ = w.set_paused(true);
        }
        if let Some(a) = self.active.take() {
            self.db
                .retire_attachment(&a.id, now())
                .map_err(|_| "ledger")?;
        }
        Ok(())
    }
    pub fn revoke_attachment(&mut self) -> Result<()> {
        let retired = self.cut();
        self.status.phase = "stop_requested";
        let published = self.publish(Vec::new());
        retired.and(published)
    }
    pub fn pause(&mut self) -> Result<()> {
        self.status.paused = true;
        self.status.phase = "stop_requested";
        let retired = self.cut();
        let published = self.publish(Vec::new());
        let saved = self.db.pause(now()).map_err(|_| "ledger");
        published.and(retired).and(saved)
    }
    pub fn resume(&mut self) -> Result<()> {
        self.cut()?;
        self.db.resume().map_err(|_| "ledger")?;
        self.status.paused = false;
        self.status.error = None;
        self.status.phase = "awaiting_game";
        Ok(())
    }
    pub fn tick(&mut self) -> Result<()> {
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
        if self
            .peer
            .as_ref()
            .is_some_and(|p| p.seen.elapsed() > Duration::from_secs(5))
        {
            self.cut()?;
            self.peer = None;
            self.status.phase = "heartbeat_lost";
            self.status.identity = None;
        }
        updates.sort_by_key(|h| (h.challenge == self.challenge, h.generation));
        if let Some(h) = updates.pop() {
            self.observe(h)?;
        }
        self.events()?;
        let mut records = Vec::new();
        if self.active.as_ref().is_some_and(|a| a.confirmed) {
            self.ingest()?;
            let a = self.active.as_ref().unwrap();
            let pending = self.db.pending(&a.id, now()).map_err(|_| "ledger")?;
            let mut ids = Vec::new();
            for cmd in pending {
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
                    ids.push(cmd.id);
                } else {
                    self.db
                        .transition(&cmd.id, CommandStatus::Rejected, now())
                        .map_err(|_| "ledger")?;
                }
            }
            if !ids.is_empty() {
                self.db.mark_published(&ids).map_err(|_| "ledger")?;
            }
        }
        self.publish(records)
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
        if replaced || changed {
            self.cut()?;
        }
        self.status.identity = Some(h.session.clone());
        self.status.game_drops = h.drops;
        if h.challenge == self.challenge {
            if self.status.paused {
                if h.attachment.is_empty() {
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
                        if self.decisions.remove(id)
                            && self.db.status(id).map_err(|_| "ledger")?
                                == Some(CommandStatus::Queued)
                        {
                            self.db
                                .transition(id, *status, now())
                                .map_err(|_| "ledger")?;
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
                Ok(None) | Err("invalid_framing" | "checksum_mismatch") => continue,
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
            if self.send(&g, &id, text, expires) {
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
    fn send(&self, g: &Grant, id: &str, text: String, expires_unix: i64) -> bool {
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
        w.try_submit(OutgoingJob {
            id: id.into(),
            expected_installation: g.installation.clone(),
            expires_unix,
            message,
        })
        .is_ok()
    }
    fn feedback(&self, g: &Grant, id: &str, outcome: &str) {
        self.send(
            g,
            &nonce(),
            format!("BetterChat request {id}: {outcome}"),
            now() + 120,
        );
    }
    pub fn test_post(&mut self, g: &Grant) -> Result<String> {
        if self.status.paused {
            return Err("paused");
        }
        let w = self.workers.get(&g.service).ok_or("provider_offline")?;
        w.set_paused(false).map_err(|_| "provider_offline")?;
        let id = nonce();
        if self.send(g, &id, "BetterChat connection test".into(), now() + 120) {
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
        for (service, event) in events {
            match event {
                WorkerEvent::Incoming {
                    receipt_id,
                    reply,
                    paused,
                } => {
                    let decision = if paused {
                        AcceptDecision::Rejected("paused")
                    } else {
                        self.db.accept_action(&reply, now()).map_err(|_| "ledger")?
                    };
                    let approved = self
                        .active
                        .as_ref()
                        .and_then(|a| {
                            a.grants.iter().find(|g| {
                                g.service == service
                                    && g.installation == reply.installation
                                    && g.controller == reply.controller
                                    && g.conversation == reply.conversation
                            })
                        })
                        .cloned();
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
                                self.feedback(&g, &cmd.id, "queued");
                                self.decisions.insert(cmd.id);
                            } else {
                                self.db
                                    .transition(&cmd.id, CommandStatus::Rejected, now())
                                    .map_err(|_| "ledger")?;
                            }
                        }
                        AcceptDecision::Rejected(reason) => {
                            if let Some(g) = approved {
                                self.feedback(&g, &reply.message_id, reason);
                            }
                        }
                        AcceptDecision::Duplicate { .. } => (),
                    }
                    let _ = self.workers[&service].acknowledge(receipt_id);
                }
                WorkerEvent::Outgoing { id, outcome } => {
                    let posting = self.posted.remove(&id);
                    let outcome = match outcome {
                        SendOutcome::Posted { message_id } => {
                            if let Some(p) = posting {
                                self.db
                                    .record_post(
                                        &p.grant.id,
                                        &p.attachment,
                                        &message_id,
                                        p.target.as_deref(),
                                        now(),
                                    )
                                    .map_err(|_| "ledger")?;
                            }
                            "posted"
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
        }
        for id in self.decisions.clone() {
            if self.db.status(&id).map_err(|_| "ledger")? != Some(CommandStatus::Queued) {
                self.decisions.remove(&id);
            }
        }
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
                    self.feedback(g, &id, outcome);
                }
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
