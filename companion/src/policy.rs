use crate::state::{CommandStatus, ExportMode, Grant, SessionKey};
use crate::wire::Frame;
use std::collections::BTreeMap;

pub(crate) type Selection = BTreeMap<(String, String), Permission>;

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub(crate) struct Permission {
    pub level: u8,
    pub speak: bool,
}

pub(crate) struct Hello {
    pub incarnation: String,
    pub generation: u32,
    pub session: SessionKey,
    pub challenge: String,
    pub attachment: String,
    pub revision: String,
    pub selection: Selection,
    pub results: Vec<(String, CommandStatus)>,
    pub drops: u64,
}

pub(crate) fn clean(s: &str, max: usize) -> bool {
    !s.is_empty() && s.len() <= max && !s.bytes().any(|b| b.is_ascii_control())
}

pub(crate) fn destination(stream: &str, target: &str) -> bool {
    match stream {
        "general" | "say" | "shout" | "admin" | "server" | "radio" => target.is_empty(),
        "whisper" | "faction" | "safehouse" => clean(target, 128),
        _ => false,
    }
}

pub(crate) fn scope(stream: &str, target: &str) -> bool {
    destination(stream, target) || (stream == "whisper" && target.is_empty())
}
pub(crate) fn hello(f: Frame) -> Result<Hello, &'static str> {
    let mut rows = f.records.into_iter();
    let first = rows.next().ok_or("missing_hello")?;
    let [tag, server, account, challenge, attachment, revision] = first.as_slice() else {
        return Err("invalid_hello");
    };
    if tag != "hello"
        || !clean(server, 128)
        || !clean(account, 128)
        || [challenge, attachment]
            .iter()
            .any(|s| !s.is_empty() && !clean(s, 64))
        || !matches!(revision.as_str(), "" | "0" | "1")
    {
        return Err("invalid_identity");
    }
    let mut h = Hello {
        incarnation: f.attachment,
        generation: f.generation,
        session: SessionKey {
            server: server.clone(),
            account: account.clone(),
        },
        challenge: challenge.clone(),
        attachment: attachment.clone(),
        revision: revision.clone(),
        selection: Selection::new(),
        results: Vec::new(),
        drops: 0,
    };
    for r in rows {
        match r.as_slice() {
            [tag, stream, target, mode, speak] if tag == "select" && scope(stream, target) => {
                let level = match mode.as_str() {
                    "off" => 0,
                    "notice" => 1,
                    "body" => 2,
                    _ => return Err("invalid_mode"),
                };
                let speak = match speak.as_str() {
                    "0" => false,
                    "1" if stream != "radio" && stream != "server" => true,
                    _ => return Err("invalid_speak"),
                };
                if h.selection.len() >= 16
                    || h.selection
                        .insert(
                            (stream.clone(), target.clone()),
                            Permission { level, speak },
                        )
                        .is_some()
                {
                    return Err("invalid_selection");
                }
            }
            [tag, id, status] if tag == "result" && clean(id, 128) => {
                let status = match status.as_str() {
                    "queued" => CommandStatus::Queued,
                    "rejected" => CommandStatus::Rejected,
                    "expired" => CommandStatus::Expired,
                    "handed_to_game" => CommandStatus::HandedToGame,
                    "outcome_unknown" => CommandStatus::OutcomeUnknown,
                    _ => return Err("invalid_result"),
                };
                h.results.push((id.clone(), status));
            }
            [tag, n] if tag == "drops" => {
                h.drops = n.parse().map_err(|_| "invalid_drop_count")?;
                if h.drops > i32::MAX as u64 || h.drops.to_string() != *n {
                    return Err("invalid_drop_count");
                }
            }
            _ => return Err("unknown_control_record"),
        }
    }
    Ok(h)
}

pub(crate) fn permission(
    g: &Grant,
    requested: &Selection,
    stream: &str,
    target: &str,
) -> Permission {
    if g.stream != stream
        || !(g.target.as_deref().unwrap_or("") == target
            || stream == "whisper" && g.target.is_none())
    {
        return Permission::default();
    }
    let exact = (stream.to_owned(), target.to_owned());
    let selected = requested
        .get(&exact)
        .or_else(|| {
            if stream == "whisper" {
                requested.get(&(stream.to_owned(), String::new()))
            } else {
                None
            }
        })
        .copied()
        .unwrap_or_default();
    let ceiling = match g.mode {
        ExportMode::Off => 0,
        ExportMode::Notice => 1,
        ExportMode::Body => 2,
    };
    Permission {
        level: selected.level.min(ceiling),
        speak: selected.speak && g.speak,
    }
}

pub(crate) fn effective(grants: &[Grant], requested: &Selection) -> Selection {
    let mut rights = Selection::new();
    let keys = grants
        .iter()
        .map(|g| (g.stream.clone(), g.target.clone().unwrap_or_default()))
        .chain(requested.keys().cloned());
    for key in keys {
        rights.entry(key.clone()).or_insert_with(|| {
            let mut p = Permission::default();
            for g in grants {
                let right = permission(g, requested, &key.0, &key.1);
                p.level = p.level.max(right.level);
                p.speak |= right.speak;
            }
            p
        });
    }
    let wildcard = rights
        .get(&("whisper".into(), String::new()))
        .copied()
        .unwrap_or_default();
    rights.retain(|(s, t), p| {
        let inherited = if s == "whisper" && !t.is_empty() {
            wildcard
        } else {
            Permission::default()
        };
        *p != inherited
    });
    rights
}
