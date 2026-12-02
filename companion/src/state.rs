use crate::providers::{IncomingReply, Service};
use rusqlite::{Connection, OpenFlags, OptionalExtension, Transaction, params};
use serde::{Deserialize, Serialize};
use std::fmt;
use std::fs::{self, OpenOptions};
use std::path::Path;

const APPLICATION_ID: i64 = 0x4243_5231;
const SCHEMA_VERSION: i64 = 3;

#[derive(Clone, Debug)]
pub struct Limits {
    pub max_action_age: i64,
    pub future_skew: i64,
    pub max_pending: usize,
    pub max_mappings: usize,
    pub max_ledger: usize,
    pub mapping_ttl: i64,
    pub ledger_ttl: i64,
    pub max_text_bytes: usize,
    pub max_grants: usize,
    pub max_grants_per_pair: usize,
}

impl Default for Limits {
    fn default() -> Self {
        Self {
            max_action_age: 120,
            future_skew: 5,
            max_pending: 8,
            max_mappings: 2048,
            max_ledger: 8192,
            mapping_ttl: 24 * 60 * 60,
            ledger_ttl: 24 * 60 * 60,
            max_text_bytes: 2048,
            max_grants: 256,
            max_grants_per_pair: 16,
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct SessionKey {
    pub server: String,
    pub account: String,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ExportMode {
    Off,
    Notice,
    Body,
}

#[derive(Default, Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Audience {
    Personal,
    #[default]
    Shared,
}
impl Audience {
    fn shared(&self) -> bool {
        *self == Self::Shared
    }
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Grant {
    #[serde(default, skip_serializing_if = "Audience::shared")]
    pub audience: Audience,
    pub id: String,
    pub session: SessionKey,
    pub service: Service,
    pub installation: String,
    pub conversation: String,
    pub controller: String,
    pub stream: String,
    #[serde(deserialize_with = "Option::deserialize")]
    pub target: Option<String>,
    pub mode: ExportMode,
    pub speak: bool,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum GrantLifetime {
    Session,
    Remembered,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SavedGrant {
    pub grant: Grant,
    pub lifetime: GrantLifetime,
}

impl Grant {
    fn same_route(&self, other: &Self) -> bool {
        self.session == other.session
            && self.service == other.service
            && self.installation == other.installation
            && self.controller == other.controller
            && self.audience == other.audience
            && self.conversation == other.conversation
            && self.stream == other.stream
            && self.target == other.target
    }
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct Attachment {
    pub id: String,
    pub session: SessionKey,
    pub created_at: i64,
    pub export_streams: Vec<String>,
    pub send_streams: Vec<String>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum CommandStatus {
    Queued,
    Rejected,
    Expired,
    HandedToGame,
    OutcomeUnknown,
    Cancelled,
}

impl CommandStatus {
    fn as_str(self) -> &'static str {
        match self {
            Self::Queued => "queued",
            Self::Rejected => "rejected",
            Self::Expired => "expired",
            Self::HandedToGame => "handed_to_game",
            Self::OutcomeUnknown => "outcome_unknown",
            Self::Cancelled => "cancelled",
        }
    }

    fn parse(value: &str) -> Result<Self, StateError> {
        match value {
            "queued" => Ok(Self::Queued),
            "rejected" => Ok(Self::Rejected),
            "expired" => Ok(Self::Expired),
            "handed_to_game" => Ok(Self::HandedToGame),
            "outcome_unknown" => Ok(Self::OutcomeUnknown),
            "cancelled" => Ok(Self::Cancelled),
            _ => Err(StateError::Corrupt),
        }
    }
}

#[derive(Clone, Serialize, Deserialize)]
pub struct Command {
    pub id: String,
    pub attachment: String,
    pub grant_id: String,
    pub stream: String,
    pub target: Option<String>,
    pub text: String,
    pub created_at: i64,
    pub expires_at: i64,
    pub status: CommandStatus,
}

impl fmt::Debug for Command {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("Command")
            .field("id", &self.id)
            .field("attachment", &self.attachment)
            .field("status", &self.status)
            .finish_non_exhaustive()
    }
}

#[derive(Debug)]
pub enum AcceptDecision {
    Accepted(Command),
    Duplicate {
        command_id: String,
        status: CommandStatus,
    },
    Rejected(&'static str),
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum StateError {
    Io,
    Storage,
    AlreadyExists,
    Missing,
    Uninitialized,
    Corrupt,
    PrivatePermissions,
    Invalid,
    ClockRollback,
    Capacity,
    Inactive,
    UnknownCommand,
    InvalidTransition,
    OverlappingGrant,
    GrantIdConflict,
    GrantAbsent,
}

impl fmt::Display for StateError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(
            f,
            "private relay state: {}",
            match self {
                Self::Io => "filesystem failure",
                Self::Storage => "storage failure",
                Self::AlreadyExists => "already exists; initialization refused",
                Self::Missing => "missing; remote sending disabled",
                Self::Uninitialized => "uninitialized or unsupported; remote sending disabled",
                Self::Corrupt => "corrupt; remote sending disabled",
                Self::PrivatePermissions => "private file permissions required",
                Self::Invalid => "invalid state input",
                Self::ClockRollback => "clock moved backwards; remote sending disabled",
                Self::Capacity => "capacity reached",
                Self::Inactive => "attachment or permission inactive",
                Self::UnknownCommand => "unknown command",
                Self::InvalidTransition => "command transition refused",
                Self::GrantIdConflict => "grant id belongs to another route or lifetime",
                Self::GrantAbsent => "grant absent",
                Self::OverlappingGrant => "overlapping destination grant; edit the existing grant",
            }
        )
    }
}

impl std::error::Error for StateError {}

impl From<rusqlite::Error> for StateError {
    fn from(_: rusqlite::Error) -> Self {
        Self::Storage
    }
}

pub struct PrivateState {
    db: Connection,
    limits: Limits,
}

impl PrivateState {
    pub fn initialize(path: &Path, limits: Limits) -> Result<Self, StateError> {
        validate_limits(&limits)?;
        let mut options = OpenOptions::new();
        options.read(true).write(true).create_new(true);
        #[cfg(unix)]
        {
            use std::os::unix::fs::OpenOptionsExt;
            options.mode(0o600);
        }
        let file = options.open(path).map_err(|error| match error.kind() {
            std::io::ErrorKind::AlreadyExists => StateError::AlreadyExists,
            _ => StateError::Io,
        })?;
        file.sync_all().map_err(|_| StateError::Io)?;
        drop(file);
        let mut db = open_database(path)?;
        let tx = db.transaction()?;
        tx.execute_batch(
            "CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
             CREATE TABLE grants (id TEXT PRIMARY KEY, data TEXT NOT NULL);
             CREATE TABLE attachment (singleton INTEGER PRIMARY KEY CHECK(singleton=1), data TEXT NOT NULL, active INTEGER NOT NULL CHECK(active IN (0,1)));
             CREATE TABLE commands (
               id INTEGER PRIMARY KEY AUTOINCREMENT,
               service TEXT NOT NULL, installation TEXT NOT NULL, conversation TEXT NOT NULL,
               action_id TEXT NOT NULL, action_at INTEGER NOT NULL,
               attachment TEXT NOT NULL, grant_id TEXT NOT NULL, stream TEXT NOT NULL,
               target TEXT, text TEXT NOT NULL, created_at INTEGER NOT NULL,
               expires_at INTEGER NOT NULL, status TEXT NOT NULL, exposed INTEGER NOT NULL DEFAULT 0 CHECK(exposed IN (0,1)),
               grant_snapshot TEXT NOT NULL, reported INTEGER NOT NULL DEFAULT 0 CHECK(reported IN (0,1)),
               UNIQUE(service, installation, conversation, action_id));
             CREATE INDEX unreported_outcomes ON commands(grant_id,grant_snapshot,id) WHERE reported=0 AND status<>'queued';
             CREATE TABLE mappings (
               service TEXT NOT NULL, installation TEXT NOT NULL, conversation TEXT NOT NULL,
               posted_id TEXT NOT NULL, grant_id TEXT NOT NULL, attachment TEXT NOT NULL,
               stream TEXT NOT NULL, target TEXT, created_at INTEGER NOT NULL,
               PRIMARY KEY(service, installation, conversation, posted_id));
             INSERT INTO meta VALUES ('initialized', 'betterchat-relay-v3');
             INSERT INTO meta VALUES ('paused', '1');
             INSERT INTO meta VALUES ('last_now', '0');
             INSERT INTO meta VALUES ('capacity_fence', '-1');"
        )?;
        tx.pragma_update(None, "application_id", APPLICATION_ID)?;
        tx.pragma_update(None, "user_version", SCHEMA_VERSION)?;
        tx.commit()?;
        sync_parent(path)?;
        db.execute_batch("CREATE TEMP TABLE session_grants(id TEXT PRIMARY KEY, data TEXT NOT NULL);
            CREATE TEMP VIEW allowed_grants AS SELECT id,data,0 AS session_only FROM main.grants UNION ALL SELECT id,data,1 FROM session_grants")?;
        Ok(Self { db, limits })
    }

    pub fn open(path: &Path, limits: Limits) -> Result<Self, StateError> {
        validate_limits(&limits)?;
        let mut db = open_database(path)?;
        let check: String = db
            .query_row("PRAGMA quick_check", [], |r| r.get(0))
            .map_err(|_| StateError::Corrupt)?;
        if check != "ok" {
            return Err(StateError::Corrupt);
        }
        let app: i64 = db.pragma_query_value(None, "application_id", |r| r.get(0))?;
        let version: i64 = db.pragma_query_value(None, "user_version", |r| r.get(0))?;
        if app != APPLICATION_ID || version != SCHEMA_VERSION {
            return Err(StateError::Uninitialized);
        }
        let marker: Option<String> = db
            .query_row("SELECT value FROM meta WHERE key='initialized'", [], |r| {
                r.get(0)
            })
            .optional()?;
        if marker.as_deref() != Some("betterchat-relay-v3") {
            return Err(StateError::Corrupt);
        }
        capacity_fence(&db)?;
        let tx = db.transaction()?;
        retire_commands(&tx, None)?;
        tx.execute("UPDATE attachment SET active=0", [])?;
        tx.execute("DELETE FROM mappings", [])?;
        tx.execute("UPDATE meta SET value='1' WHERE key='paused'", [])?;
        tx.commit()?;
        db.execute_batch("CREATE TEMP TABLE session_grants(id TEXT PRIMARY KEY, data TEXT NOT NULL);
            CREATE TEMP VIEW allowed_grants AS SELECT id,data,0 AS session_only FROM main.grants UNION ALL SELECT id,data,1 FROM session_grants")?;
        Ok(Self { db, limits })
    }

    pub fn approve_grant(&mut self, grant: &Grant, now: i64) -> Result<(), StateError> {
        self.save_grants(std::slice::from_ref(grant), now, GrantLifetime::Remembered)
            .map(|_| ())
    }
    pub(crate) fn clear_session(&mut self) -> Result<bool, StateError> {
        Ok(self.db.execute("DELETE FROM session_grants", [])? != 0)
    }
    pub(crate) fn save_grants(
        &mut self,
        grants: &[Grant],
        now: i64,
        lifetime: GrantLifetime,
    ) -> Result<bool, StateError> {
        if grants.len() > self.limits.max_grants_per_pair {
            return Err(StateError::Capacity);
        }
        let tx = self.db.transaction()?;
        clock(&tx, now)?;
        let mut changed = false;
        for (i, grant) in grants.iter().enumerate() {
            validate_grant(grant)?;
            if grants[..i].iter().any(|other| other.id == grant.id) {
                return Err(StateError::Invalid);
            }
            changed |= write_grant(&tx, grant, lifetime == GrantLifetime::Session, &self.limits)?;
        }
        if changed {
            retire_commands(&tx, None)?;
            tx.execute("UPDATE attachment SET active=0", [])?;
            tx.execute("DELETE FROM mappings", [])?;
        }
        tx.commit()?;
        Ok(changed)
    }

    pub fn revoke_grant(&mut self, id: &str, now: i64) -> Result<(), StateError> {
        let tx = self.db.transaction()?;
        clock(&tx, now)?;
        let removed = tx.execute("DELETE FROM grants WHERE id=?1", [id])?
            + tx.execute("DELETE FROM session_grants WHERE id=?1", [id])?;
        if removed == 0 {
            return Err(StateError::GrantAbsent);
        }
        retire_commands(&tx, None)?;
        tx.execute("UPDATE attachment SET active=0", [])?;
        tx.execute("DELETE FROM mappings", [])?;
        tx.commit()?;
        Ok(())
    }

    pub fn grants(&self, session: &SessionKey) -> Result<Vec<Grant>, StateError> {
        Ok(self
            .saved_grants()?
            .into_iter()
            .map(|row| row.grant)
            .filter(|grant| &grant.session == session)
            .collect())
    }

    pub(crate) fn saved_grants(&self) -> Result<Vec<SavedGrant>, StateError> {
        let mut stmt = self
            .db
            .prepare("SELECT id,data,session_only FROM allowed_grants ORDER BY id")?;
        let mut result = Vec::new();
        let rows = stmt.query_map([], |r| {
            Ok((
                r.get::<_, String>(0)?,
                r.get::<_, String>(1)?,
                r.get::<_, bool>(2)?,
            ))
        })?;
        for row in rows {
            let (id, data, temporary) = row?;
            let grant = decode_grant(&id, &data)?;
            result.push(SavedGrant {
                grant,
                lifetime: if temporary {
                    GrantLifetime::Session
                } else {
                    GrantLifetime::Remembered
                },
            });
        }
        Ok(result)
    }

    pub fn attach(&mut self, attachment: &Attachment, now: i64) -> Result<(), StateError> {
        validate_attachment(attachment, now)?;
        let serialized = serde_json::to_string(attachment).map_err(|_| StateError::Invalid)?;
        let tx = self.db.transaction()?;
        clock(&tx, now)?;
        let old = current_attachment(&tx, false)?;
        if old.as_ref().is_some_and(|old| old.id == attachment.id) {
            return Err(StateError::Invalid);
        }
        retire_commands(&tx, None)?;
        tx.execute("DELETE FROM mappings", [])?;
        tx.execute("INSERT INTO attachment(singleton,data,active) VALUES (1,?1,1) ON CONFLICT(singleton) DO UPDATE SET data=excluded.data,active=1", [serialized])?;
        tx.commit()?;
        Ok(())
    }

    pub fn retire_attachment(&mut self, id: &str, now: i64) -> Result<(), StateError> {
        let tx = self.db.transaction()?;
        clock(&tx, now)?;
        if current_attachment(&tx, false)?.is_some_and(|a| a.id == id) {
            retire_commands(&tx, None)?;
            tx.execute("UPDATE attachment SET active=0", [])?;
            tx.execute("DELETE FROM mappings", [])?;
        }
        tx.commit()?;
        Ok(())
    }

    pub fn pause(&mut self, now: i64) -> Result<(), StateError> {
        let tx = self.db.transaction()?;
        clock(&tx, now)?;
        retire_commands(&tx, None)?;
        tx.execute("DELETE FROM mappings", [])?;
        tx.execute("UPDATE attachment SET active=0", [])?;
        tx.execute("UPDATE meta SET value='1' WHERE key='paused'", [])?;
        tx.commit()?;
        Ok(())
    }

    pub fn resume(&mut self) -> Result<(), StateError> {
        self.db
            .execute("UPDATE meta SET value='0' WHERE key='paused'", [])?;
        Ok(())
    }

    pub fn is_paused(&self) -> Result<bool, StateError> {
        paused(&self.db)
    }

    pub fn record_post(
        &mut self,
        grant_id: &str,
        attachment_id: &str,
        posted_id: &str,
        target: Option<&str>,
        now: i64,
    ) -> Result<(), StateError> {
        validate_id(posted_id)?;
        let tx = self.db.transaction()?;
        clock(&tx, now)?;
        maintain(&tx, &self.limits, now)?;
        let attachment = current_attachment(&tx, true)?.ok_or(StateError::Inactive)?;
        let grant = load_grant(&tx, grant_id)?.ok_or(StateError::Inactive)?;
        if paused(&tx)?
            || attachment.id != attachment_id
            || grant.session != attachment.session
            || grant.mode == ExportMode::Off
            || !attachment.export_streams.contains(&grant.stream)
            || !target_permitted(&grant, target)
        {
            return Err(StateError::Inactive);
        }
        let existing: Option<(String, String, Option<String>)> = tx.query_row(
            "SELECT grant_id,attachment,target FROM mappings WHERE service=?1 AND installation=?2 AND conversation=?3 AND posted_id=?4",
            params![grant.service.as_str(), grant.installation, grant.conversation, posted_id], |r| Ok((r.get(0)?,r.get(1)?,r.get(2)?))).optional()?;
        if let Some((old_grant, old_attachment, old_target)) = existing {
            if old_grant != grant_id
                || old_attachment != attachment_id
                || old_target.as_deref() != target
            {
                return Err(StateError::Invalid);
            }
            tx.commit()?;
            return Ok(());
        }
        if count(&tx, "mappings")? >= self.limits.max_mappings {
            return Err(StateError::Capacity);
        }
        tx.execute(
            "INSERT INTO mappings VALUES (?1,?2,?3,?4,?5,?6,?7,?8,?9)",
            params![
                grant.service.as_str(),
                grant.installation,
                grant.conversation,
                posted_id,
                grant.id,
                attachment.id,
                grant.stream,
                target,
                now
            ],
        )?;
        tx.commit()?;
        Ok(())
    }

    pub fn accept_action(
        &mut self,
        reply: &IncomingReply,
        now: i64,
    ) -> Result<AcceptDecision, StateError> {
        let tx = self.db.transaction()?;
        clock(&tx, now)?;
        maintain(&tx, &self.limits, now)?;
        let duplicate: Option<(i64,String)> = tx.query_row("SELECT id,status FROM commands WHERE service=?1 AND installation=?2 AND conversation=?3 AND action_id=?4", params![reply.service.as_str(),reply.installation,reply.conversation,reply.message_id], |r| Ok((r.get(0)?,r.get(1)?))).optional()?;
        if let Some((id, status)) = duplicate {
            let status = CommandStatus::parse(&status)?;
            tx.commit()?;
            return Ok(AcceptDecision::Duplicate {
                command_id: id.to_string(),
                status,
            });
        }
        let reject = |tx: Transaction<'_>, reason| -> Result<AcceptDecision, StateError> {
            tx.commit()?;
            Ok(AcceptDecision::Rejected(reason))
        };
        if [
            reply.installation.as_str(),
            reply.conversation.as_str(),
            reply.controller.as_str(),
            reply.reply_to.as_str(),
            reply.message_id.as_str(),
        ]
        .iter()
        .any(|s| validate_id(s).is_err())
            || reply.text.is_empty()
            || reply.text.len() > self.limits.max_text_bytes
            || reply.text.chars().any(char::is_control)
        {
            return reject(tx, "invalid_action");
        }
        if reply.timestamp_unix <= now.saturating_sub(self.limits.max_action_age)
            || reply.timestamp_unix > now.saturating_add(self.limits.future_skew)
        {
            return reject(tx, "stale_action");
        }
        if paused(&tx)? {
            return reject(tx, "paused");
        }
        let Some(attachment) = current_attachment(&tx, true)? else {
            return reject(tx, "attachment_inactive");
        };
        if reply.timestamp_unix < attachment.created_at {
            return reject(tx, "predates_attachment");
        }
        let mapping: Option<(String,String,String,Option<String>)> = tx.query_row("SELECT grant_id,attachment,stream,target FROM mappings WHERE service=?1 AND installation=?2 AND conversation=?3 AND posted_id=?4", params![reply.service.as_str(),reply.installation,reply.conversation,reply.reply_to], |r| Ok((r.get(0)?,r.get(1)?,r.get(2)?,r.get(3)?))).optional()?;
        let Some((grant_id, original_attachment, stream, target)) = mapping else {
            return reject(tx, "unknown_reply");
        };
        if original_attachment != attachment.id {
            return reject(tx, "attachment_changed");
        }
        let Some(grant) = load_grant(&tx, &grant_id)? else {
            return reject(tx, "grant_revoked");
        };
        if grant.session != attachment.session
            || grant.service != reply.service
            || grant.installation != reply.installation
            || grant.conversation != reply.conversation
            || grant.controller != reply.controller
            || !grant.speak
            || grant.stream != stream
            || !target_permitted(&grant, target.as_deref())
            || !attachment.send_streams.contains(&stream)
        {
            return reject(tx, "not_authorized");
        }
        let fence = capacity_fence(&tx)?;
        if reply.timestamp_unix <= fence {
            return reject(tx, "capacity_fenced");
        }
        if count_pending(&tx)? >= self.limits.max_pending
            || count(&tx, "commands")? >= self.limits.max_ledger
        {
            tx.execute(
                "UPDATE meta SET value=?1 WHERE key='capacity_fence'",
                [reply.timestamp_unix.max(fence).to_string()],
            )?;
            return reject(tx, "queue_full");
        }
        let expires_at = reply
            .timestamp_unix
            .min(now)
            .saturating_add(self.limits.max_action_age);
        let grant_snapshot = serde_json::to_string(&grant).map_err(|_| StateError::Corrupt)?;
        tx.execute("INSERT INTO commands(service,installation,conversation,action_id,action_at,attachment,grant_id,stream,target,text,created_at,expires_at,status,grant_snapshot) VALUES (?1,?2,?3,?4,?5,?6,?7,?8,?9,?10,?11,?12,'queued',?13)", params![reply.service.as_str(),reply.installation,reply.conversation,reply.message_id,reply.timestamp_unix,attachment.id,grant.id,stream,target,reply.text,now,expires_at,grant_snapshot])?;
        let command = Command {
            id: tx.last_insert_rowid().to_string(),
            attachment: attachment.id,
            grant_id,
            stream,
            target,
            text: reply.text.clone(),
            created_at: now,
            expires_at,
            status: CommandStatus::Queued,
        };
        tx.commit()?;
        Ok(AcceptDecision::Accepted(command))
    }

    pub fn pending(&mut self, attachment_id: &str, now: i64) -> Result<Vec<Command>, StateError> {
        let tx = self.db.transaction()?;
        clock(&tx, now)?;
        maintain(&tx, &self.limits, now)?;
        let active =
            !paused(&tx)? && current_attachment(&tx, true)?.is_some_and(|a| a.id == attachment_id);
        let commands = if active {
            let mut stmt = tx.prepare("SELECT id,attachment,grant_id,stream,target,text,created_at,expires_at,status FROM commands WHERE attachment=?1 AND status='queued' ORDER BY id")?;
            let rows = stmt.query_map([attachment_id], row_command)?;
            rows.collect::<Result<Vec<_>, _>>()?
        } else {
            Vec::new()
        };
        tx.commit()?;
        Ok(commands)
    }

    pub fn mark_published(&mut self, command_ids: &[String]) -> Result<(), StateError> {
        let tx = self.db.transaction()?;
        if paused(&tx)? {
            return Err(StateError::Inactive);
        }
        let attachment = current_attachment(&tx, true)?.ok_or(StateError::Inactive)?;
        for id in command_ids {
            let changed = tx.execute(
                "UPDATE commands SET exposed=1 WHERE id=?1 AND status='queued' AND attachment=?2",
                params![command_number(id)?, attachment.id],
            )?;
            if changed != 1 {
                return Err(StateError::UnknownCommand);
            }
        }
        tx.commit()?;
        Ok(())
    }

    pub fn transition(
        &mut self,
        command_id: &str,
        status: CommandStatus,
        now: i64,
    ) -> Result<(), StateError> {
        if status == CommandStatus::Queued {
            return Err(StateError::InvalidTransition);
        }
        let tx = self.db.transaction()?;
        clock(&tx, now)?;
        let number = command_number(command_id)?;
        let old: Option<(String, bool)> = tx
            .query_row(
                "SELECT status,exposed FROM commands WHERE id=?1",
                [number],
                |r| Ok((r.get(0)?, r.get(1)?)),
            )
            .optional()?;
        let Some((old, exposed)) = old else {
            return Err(StateError::UnknownCommand);
        };
        let old = CommandStatus::parse(&old)?;
        if old == status {
            tx.commit()?;
            return Ok(());
        }
        if old != CommandStatus::Queued
            || (exposed && status == CommandStatus::Cancelled)
            || (!exposed && status == CommandStatus::HandedToGame)
        {
            return Err(StateError::InvalidTransition);
        }
        tx.execute(
            "UPDATE commands SET status=?1,text='' WHERE id=?2",
            params![status.as_str(), number],
        )?;
        tx.commit()?;
        Ok(())
    }

    pub fn status(&self, command_id: &str) -> Result<Option<CommandStatus>, StateError> {
        let value: Option<String> = self
            .db
            .query_row(
                "SELECT status FROM commands WHERE id=?1",
                [command_number(command_id)?],
                |r| r.get(0),
            )
            .optional()?;
        value.map(|v| CommandStatus::parse(&v)).transpose()
    }

    pub fn take_outcomes(
        &mut self,
        grant: &Grant,
        now: i64,
    ) -> Result<Vec<(String, CommandStatus)>, StateError> {
        validate_grant(grant)?;
        let snapshot = serde_json::to_string(grant).map_err(|_| StateError::Invalid)?;
        check_clock(&self.db, now)?;
        if !outcome_authorized(&self.db, grant)? {
            return Ok(Vec::new());
        }
        let cutoff = now.saturating_sub(self.limits.ledger_ttl);
        let available: bool = self.db.query_row(
            "SELECT EXISTS(SELECT 1 FROM commands WHERE reported=0 AND status<>'queued' AND grant_id=?1 AND grant_snapshot=?2 AND action_at>=?3)",
            params![grant.id,snapshot,cutoff], |row| row.get(0),
        )?;
        if !available {
            return Ok(Vec::new());
        }
        let tx = self.db.transaction()?;
        if !outcome_authorized(&tx, grant)? {
            return Ok(Vec::new());
        }
        let outcomes = {
            let mut stmt = tx.prepare(
                "SELECT id,status FROM commands WHERE reported=0 AND status<>'queued' AND grant_id=?1 AND grant_snapshot=?2 AND action_at>=?3 ORDER BY id LIMIT 8",
            )?;
            let rows = stmt.query_map(params![grant.id, snapshot, cutoff], |row| {
                Ok((row.get::<_, i64>(0)?, row.get::<_, String>(1)?))
            })?;
            let mut outcomes = Vec::new();
            for row in rows {
                let (id, status) = row?;
                outcomes.push((id, CommandStatus::parse(&status)?));
            }
            outcomes
        };
        if outcomes.is_empty() {
            return Ok(Vec::new());
        }
        clock(&tx, now)?;
        for (id, _) in &outcomes {
            tx.execute("UPDATE commands SET reported=1 WHERE id=?1", [id])?;
        }
        tx.commit()?;
        Ok(outcomes
            .into_iter()
            .map(|(id, status)| (id.to_string(), status))
            .collect())
    }

    /// Make an outcome reportable again after its notice was provably never sent.
    pub fn unreport_outcome(&mut self, grant_id: &str, command_id: &str) -> Result<(), StateError> {
        let id = command_id.parse::<i64>().map_err(|_| StateError::Invalid)?;
        self.db.execute(
            "UPDATE commands SET reported=0 WHERE id=?1 AND grant_id=?2 AND status<>'queued'",
            params![id, grant_id],
        )?;
        Ok(())
    }
}

fn open_database(path: &Path) -> Result<Connection, StateError> {
    let metadata = fs::symlink_metadata(path).map_err(|error| {
        if error.kind() == std::io::ErrorKind::NotFound {
            StateError::Missing
        } else {
            StateError::Io
        }
    })?;
    if !metadata.is_file() {
        return Err(StateError::PrivatePermissions);
    }
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        if metadata.permissions().mode() & 0o077 != 0 {
            return Err(StateError::PrivatePermissions);
        }
    }
    let db = Connection::open_with_flags(
        path,
        OpenFlags::SQLITE_OPEN_READ_WRITE | OpenFlags::SQLITE_OPEN_NO_MUTEX,
    )?;
    db.pragma_update(None, "journal_mode", "DELETE")?;
    db.pragma_update(None, "synchronous", "FULL")?;
    db.pragma_update(None, "secure_delete", "ON")?;
    Ok(db)
}

// Directory fsync exists only on Unix; elsewhere the parent is not synced.
#[cfg_attr(not(unix), allow(unused_variables))]
fn sync_parent(path: &Path) -> Result<(), StateError> {
    #[cfg(unix)]
    {
        let parent = path
            .parent()
            .filter(|p| !p.as_os_str().is_empty())
            .unwrap_or_else(|| Path::new("."));
        fs::File::open(parent)
            .and_then(|f| f.sync_all())
            .map_err(|_| StateError::Io)?;
    }
    Ok(())
}

fn validate_limits(limits: &Limits) -> Result<(), StateError> {
    if limits.max_action_age <= 0
        || limits.max_action_age > 120
        || limits.future_skew < 0
        || limits.future_skew > 30
        || limits.mapping_ttl <= 0
        || limits.ledger_ttl < limits.max_action_age.saturating_add(limits.future_skew)
        || limits.max_pending == 0
        || limits.max_pending > 8
        || limits.max_ledger < limits.max_pending
        || limits.max_mappings == 0
        || limits.max_text_bytes == 0
        || limits.max_text_bytes > 2048
        || limits.max_grants == 0
        || limits.max_grants_per_pair == 0
        || limits.max_grants_per_pair > 16
    {
        return Err(StateError::Invalid);
    }
    Ok(())
}

fn validate_id(value: &str) -> Result<(), StateError> {
    if value.is_empty() || value.len() > 1024 || value.chars().any(char::is_control) {
        Err(StateError::Invalid)
    } else {
        Ok(())
    }
}

fn validate_stream(value: &str) -> Result<(), StateError> {
    if matches!(
        value,
        "general"
            | "say"
            | "shout"
            | "whisper"
            | "faction"
            | "safehouse"
            | "radio"
            | "admin"
            | "server"
    ) {
        Ok(())
    } else {
        Err(StateError::Invalid)
    }
}

fn validate_grant(grant: &Grant) -> Result<(), StateError> {
    for id in [
        &grant.id,
        &grant.session.server,
        &grant.session.account,
        &grant.installation,
        &grant.conversation,
        &grant.controller,
    ] {
        validate_id(id)?;
    }
    validate_stream(&grant.stream)?;
    if let Some(target) = &grant.target {
        validate_id(target)?;
        if target.len() > 128 {
            return Err(StateError::Invalid);
        }
    }
    if matches!(grant.stream.as_str(), "faction" | "safehouse") && grant.target.is_none() {
        return Err(StateError::Invalid);
    }
    if !matches!(grant.stream.as_str(), "whisper" | "faction" | "safehouse")
        && grant.target.is_some()
    {
        return Err(StateError::Invalid);
    }
    if grant.speak && matches!(grant.stream.as_str(), "radio" | "server") {
        return Err(StateError::Invalid);
    }
    Ok(())
}

fn target_permitted(grant: &Grant, target: Option<&str>) -> bool {
    if matches!(grant.stream.as_str(), "whisper" | "faction" | "safehouse") {
        let Some(target) = target else {
            return false;
        };
        if validate_id(target).is_err() || target.len() > 128 {
            return false;
        }
        grant.target.as_deref() == Some(target)
            || (grant.stream == "whisper" && grant.target.is_none())
    } else {
        target.is_none() && grant.target.is_none()
    }
}

fn validate_attachment(attachment: &Attachment, now: i64) -> Result<(), StateError> {
    for id in [
        &attachment.id,
        &attachment.session.server,
        &attachment.session.account,
    ] {
        validate_id(id)?;
    }
    if attachment.created_at < 0
        || attachment.created_at > now
        || attachment.export_streams.len() > 16
        || attachment.send_streams.len() > 16
    {
        return Err(StateError::Invalid);
    }
    for stream in attachment
        .export_streams
        .iter()
        .chain(&attachment.send_streams)
    {
        validate_stream(stream)?;
    }
    Ok(())
}

fn write_grant(
    tx: &Transaction<'_>,
    grant: &Grant,
    session_only: bool,
    limits: &Limits,
) -> Result<bool, StateError> {
    let old: Option<(String, bool)> = tx
        .query_row(
            "SELECT data,session_only FROM allowed_grants WHERE id=?1",
            [&grant.id],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )
        .optional()?;
    if let Some((data, temporary)) = &old {
        let existing: Grant = decode_grant(&grant.id, data)?;
        if *temporary != session_only || !existing.same_route(grant) {
            return Err(StateError::GrantIdConflict);
        }
        if existing == *grant {
            return Ok(false);
        }
    }
    {
        let mut stmt = tx.prepare("SELECT id,data FROM allowed_grants WHERE id<>?1")?;
        let rows = stmt.query_map([&grant.id], |r| {
            Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?))
        })?;
        let mut total = 0;
        let mut pair = 0;
        for row in rows {
            let (id, data) = row?;
            let existing = decode_grant(&id, &data)?;
            if existing.session == grant.session
                && existing.service == grant.service
                && existing.installation == grant.installation
                && existing.conversation == grant.conversation
                && existing.stream == grant.stream
                && (existing.target == grant.target
                    || (grant.stream == "whisper"
                        && (existing.target.is_none() || grant.target.is_none())))
            {
                return Err(StateError::OverlappingGrant);
            }
            total += 1;
            if existing.session == grant.session {
                pair += 1;
            }
        }
        if total >= limits.max_grants || pair >= limits.max_grants_per_pair {
            return Err(StateError::Capacity);
        }
    }
    let serialized = serde_json::to_string(grant).map_err(|_| StateError::Invalid)?;
    let insert = if session_only {
        "INSERT OR REPLACE INTO session_grants VALUES (?1,?2)"
    } else {
        "INSERT OR REPLACE INTO grants VALUES (?1,?2)"
    };
    tx.execute(insert, params![grant.id, serialized])?;
    Ok(true)
}

fn decode_grant(id: &str, data: &str) -> Result<Grant, StateError> {
    let grant: Grant = serde_json::from_str(data).map_err(|_| StateError::Corrupt)?;
    validate_grant(&grant).map_err(|_| StateError::Corrupt)?;
    if grant.id != id {
        return Err(StateError::Corrupt);
    }
    Ok(grant)
}

fn load_grant(db: &Connection, id: &str) -> Result<Option<Grant>, StateError> {
    let value: Option<String> = db
        .query_row("SELECT data FROM allowed_grants WHERE id=?1", [id], |r| {
            r.get(0)
        })
        .optional()?;
    value.map(|v| decode_grant(id, &v)).transpose()
}

fn current_attachment(
    db: &Connection,
    active_only: bool,
) -> Result<Option<Attachment>, StateError> {
    let value: Option<String> = db
        .query_row(
            "SELECT data FROM attachment WHERE singleton=1 AND (active=1 OR ?1=0)",
            [active_only],
            |r| r.get(0),
        )
        .optional()?;
    value
        .map(|v| serde_json::from_str(&v).map_err(|_| StateError::Corrupt))
        .transpose()
}

fn paused(db: &Connection) -> Result<bool, StateError> {
    let value: String = db.query_row("SELECT value FROM meta WHERE key='paused'", [], |r| {
        r.get(0)
    })?;
    match value.as_str() {
        "0" => Ok(false),
        "1" => Ok(true),
        _ => Err(StateError::Corrupt),
    }
}

fn clock(tx: &Transaction<'_>, now: i64) -> Result<(), StateError> {
    check_clock(tx, now)?;
    tx.execute(
        "UPDATE meta SET value=?1 WHERE key='last_now'",
        [now.to_string()],
    )?;
    Ok(())
}

fn check_clock(db: &Connection, now: i64) -> Result<(), StateError> {
    let previous: String =
        db.query_row("SELECT value FROM meta WHERE key='last_now'", [], |r| {
            r.get(0)
        })?;
    let previous: i64 = previous.parse().map_err(|_| StateError::Corrupt)?;
    if now < previous || now < 0 {
        return Err(StateError::ClockRollback);
    }
    Ok(())
}

fn capacity_fence(db: &Connection) -> Result<i64, StateError> {
    let value: String = db.query_row(
        "SELECT value FROM meta WHERE key='capacity_fence'",
        [],
        |row| row.get(0),
    )?;
    value
        .parse::<i64>()
        .ok()
        .filter(|value| *value >= -1)
        .ok_or(StateError::Corrupt)
}

fn outcome_authorized(db: &Connection, grant: &Grant) -> Result<bool, StateError> {
    let active_session = current_attachment(db, true)?.map(|attachment| attachment.session);
    Ok(!paused(db)?
        && active_session.as_ref() == Some(&grant.session)
        && load_grant(db, &grant.id)?.as_ref() == Some(grant))
}

fn retire_commands(tx: &Transaction<'_>, grant: Option<&str>) -> Result<(), StateError> {
    tx.execute("UPDATE commands SET status=CASE WHEN exposed=1 THEN 'outcome_unknown' ELSE 'cancelled' END,text='' WHERE status='queued' AND (?1 IS NULL OR grant_id=?1)", [grant])?;
    Ok(())
}

fn maintain(tx: &Transaction<'_>, limits: &Limits, now: i64) -> Result<(), StateError> {
    tx.execute("UPDATE commands SET status=CASE WHEN exposed=1 THEN 'outcome_unknown' ELSE 'expired' END,text='' WHERE status='queued' AND expires_at<=?1", [now])?;
    tx.execute(
        "DELETE FROM mappings WHERE created_at<?1",
        [now.saturating_sub(limits.mapping_ttl)],
    )?;
    tx.execute(
        "DELETE FROM commands WHERE status<>'queued' AND action_at<?1",
        [now.saturating_sub(limits.ledger_ttl)],
    )?;
    Ok(())
}

fn count(db: &Connection, table: &str) -> Result<usize, StateError> {
    let sql = match table {
        "commands" => "SELECT count(*) FROM commands",
        "mappings" => "SELECT count(*) FROM mappings",
        _ => return Err(StateError::Invalid),
    };
    let count: i64 = db.query_row(sql, [], |r| r.get(0))?;
    usize::try_from(count).map_err(|_| StateError::Corrupt)
}

fn count_pending(db: &Connection) -> Result<usize, StateError> {
    let count: i64 = db.query_row(
        "SELECT count(*) FROM commands WHERE status='queued'",
        [],
        |r| r.get(0),
    )?;
    usize::try_from(count).map_err(|_| StateError::Corrupt)
}

fn command_number(id: &str) -> Result<i64, StateError> {
    id.parse::<i64>()
        .ok()
        .filter(|n| *n > 0)
        .ok_or(StateError::Invalid)
}

fn row_command(row: &rusqlite::Row<'_>) -> rusqlite::Result<Command> {
    Ok(Command {
        id: row.get::<_, i64>(0)?.to_string(),
        attachment: row.get(1)?,
        grant_id: row.get(2)?,
        stream: row.get(3)?,
        target: row.get(4)?,
        text: row.get(5)?,
        created_at: row.get(6)?,
        expires_at: row.get(7)?,
        status: CommandStatus::Queued,
    })
}
