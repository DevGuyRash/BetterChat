use super::*;
use serde_json::json;
use std::collections::VecDeque;

pub struct Telegram {
    http: Http,
    token: Secret,
    installation: Option<String>,
    attachment_started_unix: i64,
    connected: bool,
    offset: Option<i64>,
    updates: VecDeque<Value>,
    pending_update: Option<i64>,
}

impl Telegram {
    pub fn new(token: Secret, attachment_started_unix: i64) -> Result<Self, ProviderError> {
        Self::build(
            token,
            attachment_started_unix,
            "https://api.telegram.org/",
            false,
        )
    }
    pub fn for_local_test(
        token: Secret,
        attachment_started_unix: i64,
        base: &str,
    ) -> Result<Self, ProviderError> {
        Self::build(token, attachment_started_unix, base, true)
    }
    fn build(
        token: Secret,
        attachment_started_unix: i64,
        base: &str,
        local: bool,
    ) -> Result<Self, ProviderError> {
        if token.expose_secret().is_empty()
            || token.expose_secret().len() > 256
            || !token
                .expose_secret()
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || matches!(b, b':' | b'-' | b'_'))
            || attachment_started_unix < 0
        {
            return Err(ProviderError::Configuration);
        }
        Ok(Self {
            http: Http::new(base, local)?,
            token,
            installation: None,
            attachment_started_unix,
            connected: false,
            offset: None,
            updates: VecDeque::new(),
            pending_update: None,
        })
    }
    pub fn installation(&self) -> Option<&str> {
        self.installation.as_deref()
    }
    fn request(&self, method: &str) -> Result<RequestBuilder, ProviderError> {
        let path = zeroize::Zeroizing::new(format!("bot{}/{method}", self.token.expose_secret()));
        self.http.post(&path)
    }
    pub async fn connect(&mut self) -> Result<(), ProviderError> {
        let me = checked(Http::json(self.request("getMe")?, false).await?, false)?;
        if me.pointer("/result/is_bot").and_then(Value::as_bool) != Some(true) {
            return Err(ProviderError::Authentication);
        }
        let installation = numeric_id(&me["result"]["id"]).ok_or(ProviderError::Protocol)?;
        if self
            .installation
            .as_ref()
            .is_some_and(|known| *known != installation)
        {
            return Err(ProviderError::Authentication);
        }
        let webhook = checked(
            Http::json(self.request("getWebhookInfo")?, false).await?,
            false,
        )?;
        match webhook.pointer("/result/url").and_then(Value::as_str) {
            Some("") => {}
            Some(_) => return Err(ProviderError::WebhookConfigured),
            None => return Err(ProviderError::Protocol),
        }
        self.installation = Some(installation);
        self.connected = true;
        Ok(())
    }
    pub async fn next_reply(&mut self) -> Result<ReceivedReply, ProviderError> {
        if !self.connected {
            return Err(ProviderError::Disconnected);
        }
        if self.pending_update.is_some() {
            return Err(ProviderError::PendingAcknowledgement);
        }
        loop {
            if let Some(update) = self.updates.front() {
                let update_id = update
                    .get("update_id")
                    .and_then(Value::as_i64)
                    .filter(|id| *id >= 0 && *id < i64::MAX)
                    .ok_or(ProviderError::Protocol)?;
                if self.offset.is_some_and(|offset| update_id < offset) {
                    self.updates.pop_front();
                    continue;
                }
                if let Some(reply) = normalize(
                    update,
                    self.installation().ok_or(ProviderError::Authentication)?,
                    self.attachment_started_unix,
                ) {
                    self.pending_update = Some(update_id);
                    return Ok(ReceivedReply {
                        reply,
                        receipt: Receipt::Telegram(update_id),
                    });
                }
                self.offset = Some(update_id + 1);
                self.updates.pop_front();
                continue;
            }
            let mut parameters = json!({"timeout":25,"limit":100,"allowed_updates":["message"]});
            if let Some(offset) = self.offset {
                parameters["offset"] = json!(offset);
            }
            let response = checked(
                Http::json(self.request("getUpdates")?.json(&parameters), false).await?,
                false,
            )?;
            let updates = response
                .get("result")
                .and_then(Value::as_array)
                .filter(|list| list.len() <= 100)
                .ok_or(ProviderError::Protocol)?;
            let mut previous = None;
            for update in updates {
                let id = update
                    .get("update_id")
                    .and_then(Value::as_i64)
                    .filter(|id| *id >= 0 && *id < i64::MAX)
                    .ok_or(ProviderError::Protocol)?;
                if previous.is_some_and(|previous| id <= previous) {
                    return Err(ProviderError::Protocol);
                }
                previous = Some(id);
            }
            // Store the entire bounded batch before yielding a candidate; confirming its offset
            // can never accidentally confirm a later, undecided action in this batch.
            self.updates = updates.iter().cloned().collect();
            if self.updates.is_empty() {
                tokio::time::sleep(Duration::from_millis(100)).await;
            }
        }
    }
    pub async fn acknowledge(&mut self, receipt: Receipt) -> Result<(), ProviderError> {
        let Receipt::Telegram(update_id) = receipt else {
            return Err(ProviderError::Protocol);
        };
        if self.pending_update != Some(update_id) {
            return Err(ProviderError::Protocol);
        }
        self.offset = Some(update_id.checked_add(1).ok_or(ProviderError::Protocol)?);
        self.pending_update = None;
        self.updates.pop_front();
        Ok(())
    }
    pub async fn send_message(
        &mut self,
        message: &OutgoingMessage,
    ) -> Result<PostedMessage, ProviderError> {
        if message
            .conversation
            .parse::<i64>()
            .ok()
            .map(|id| id.to_string())
            .as_deref()
            != Some(message.conversation.as_str())
            || message.text.is_empty()
            || message.text.encode_utf16().count() > 4096
        {
            return Err(ProviderError::Configuration);
        }
        if !self.connected {
            self.connect().await?;
        }
        let text = message.text.replace('@', "＠");
        let response = checked(Http::json(self.request("sendMessage")?.json(&json!({"chat_id":message.conversation,"text":text,"link_preview_options":{"is_disabled":true}})), true).await?, true)?;
        if numeric_id(&response["result"]["chat"]["id"]).as_deref()
            != Some(message.conversation.as_str())
        {
            return Err(ProviderError::Ambiguous);
        }
        Ok(PostedMessage {
            message_id: numeric_id(&response["result"]["message_id"])
                .ok_or(ProviderError::Ambiguous)?,
        })
    }
    pub fn close(&mut self) {
        // The unconfirmed update remains at the head of the batch for redelivery.
        self.pending_update = None;
        self.connected = false;
    }
}

fn checked(value: Value, sending: bool) -> Result<Value, ProviderError> {
    match value.get("ok").and_then(Value::as_bool) {
        Some(true) => Ok(value),
        Some(false) => Err(match value.get("error_code").and_then(Value::as_u64) {
            Some(401 | 403) => ProviderError::Authentication,
            Some(429) => ProviderError::RateLimited {
                retry_after: value
                    .pointer("/parameters/retry_after")
                    .and_then(Value::as_u64),
            },
            Some(500..=599) if sending => ProviderError::Ambiguous,
            Some(500..=599) => ProviderError::Unavailable,
            Some(code) if code <= u16::MAX as u64 => ProviderError::Rejected {
                status: code as u16,
            },
            _ if sending => ProviderError::Ambiguous,
            _ => ProviderError::Protocol,
        }),
        None if sending => Err(ProviderError::Ambiguous),
        None => Err(ProviderError::Protocol),
    }
}

fn normalize(update: &Value, installation: &str, started: i64) -> Option<IncomingReply> {
    let message = update.get("message")?;
    if message.pointer("/from/is_bot").and_then(Value::as_bool) != Some(false)
        || message.get("sender_chat").is_some()
        || message.get("forward_origin").is_some()
        || message.get("forward_date").is_some()
        || message.get("edit_date").is_some()
    {
        return None;
    }
    let timestamp_unix = message.get("date")?.as_i64()?;
    if timestamp_unix < started {
        return None;
    }
    let original = &message["reply_to_message"];
    let pairing = message.pointer("/chat/type").and_then(Value::as_str) == Some("private")
        && original.is_null()
        && pairing_text(message, "text");
    let conversation = numeric_id(message.pointer("/chat/id")?)?;
    if (!pairing && numeric_id(original.pointer("/chat/id")?)? != conversation)
        || message.get("external_reply").is_some()
    {
        return None;
    }
    Some(IncomingReply {
        service: Service::Telegram,
        installation: installation.to_owned(),
        conversation,
        controller: numeric_id(message.pointer("/from/id")?)?,
        reply_to: if pairing {
            String::new()
        } else {
            numeric_id(original.get("message_id")?)?
        },
        message_id: numeric_id(message.get("message_id")?)?,
        timestamp_unix,
        text: reply_text(message, "text")?,
    })
}
