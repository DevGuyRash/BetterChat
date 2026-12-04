use super::*;
use serde_json::json;
use time::{OffsetDateTime, format_description::well_known::Rfc3339};
use tokio::time::Instant;

pub struct Discord {
    http: Http,
    token: Secret,
    installation: Option<String>,
    socket: Option<Socket>,
    session: Option<String>,
    resume_url: Option<String>,
    sequence: Option<i64>,
    heartbeat_interval: Duration,
    heartbeat_at: Instant,
    awaiting_heartbeat: bool,
}

impl Discord {
    pub fn new(token: Secret) -> Result<Self, ProviderError> {
        Self::build(token, "https://discord.com/api/v10/", false)
    }

    /// Local fixtures cannot redirect a credential-bearing request to a remote host.
    pub fn for_local_test(token: Secret, base: &str) -> Result<Self, ProviderError> {
        Self::build(token, base, true)
    }

    fn build(token: Secret, base: &str, local: bool) -> Result<Self, ProviderError> {
        token_header("Bot ", &token)?;
        Ok(Self {
            http: Http::new(base, local)?,
            token,
            installation: None,
            socket: None,
            session: None,
            resume_url: None,
            sequence: None,
            heartbeat_interval: Duration::from_secs(30),
            heartbeat_at: Instant::now(),
            awaiting_heartbeat: false,
        })
    }
    pub fn installation(&self) -> Option<&str> {
        self.installation.as_deref()
    }
    async fn identify_account(&mut self) -> Result<(), ProviderError> {
        if self.installation.is_some() {
            return Ok(());
        }
        let account = Http::json(
            self.http
                .get("users/@me")?
                .header("Authorization", token_header("Bot ", &self.token)?),
            false,
        )
        .await?;
        if account.get("bot").and_then(Value::as_bool) != Some(true) {
            return Err(ProviderError::Authentication);
        }
        self.installation = Some(snowflake(&account, "id").ok_or(ProviderError::Protocol)?);
        Ok(())
    }
    pub async fn connect(&mut self) -> Result<(), ProviderError> {
        self.identify_account().await?;
        let gateway_url = if let Some(url) = &self.resume_url {
            url.clone()
        } else {
            let gateway = Http::json(
                self.http
                    .get("gateway/bot")?
                    .header("Authorization", token_header("Bot ", &self.token)?),
                false,
            )
            .await?;
            gateway
                .get("url")
                .and_then(Value::as_str)
                .ok_or(ProviderError::Protocol)?
                .to_owned()
        };
        let mut url = Url::parse(&gateway_url).map_err(|_| ProviderError::Protocol)?;
        url.query_pairs_mut()
            .append_pair("v", "10")
            .append_pair("encoding", "json");
        let mut socket = self.http.socket(url.as_str(), Service::Discord).await?;
        let hello = tokio::time::timeout(Duration::from_secs(10), next_json(&mut socket))
            .await
            .map_err(|_| ProviderError::Unavailable)??;
        if hello.get("op").and_then(Value::as_u64) != Some(10) {
            return Err(ProviderError::Protocol);
        }
        let millis = hello
            .pointer("/d/heartbeat_interval")
            .and_then(Value::as_u64)
            .filter(|n| *n > 0 && *n <= 300_000)
            .ok_or(ProviderError::Protocol)?;
        self.heartbeat_interval = Duration::from_millis(millis);
        // Discord asks for the first heartbeat after interval × a random fraction. Scale the
        // clock's sub-second part to the interval: taking it modulo the interval instead gives 0
        // one time in 60 on a clock that only counts whole microseconds (macOS).
        let jitter = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map_or(0, |d| millis * u64::from(d.subsec_nanos()) / 1_000_000_000);
        self.heartbeat_at = Instant::now() + Duration::from_millis(jitter);
        self.awaiting_heartbeat = false;
        if let Some(session) = &self.session {
            send_json(&mut socket, json!({"op":6,"d":{"token":self.token.expose_secret(),"session_id":session,"seq":self.sequence}})).await?;
        } else {
            send_json(&mut socket, json!({"op":2,"d":{"token":self.token.expose_secret(),"intents":4608,"properties":{"os":std::env::consts::OS,"browser":"BetterChat","device":"BetterChat"}}})).await?;
        }
        self.socket = Some(socket);
        Ok(())
    }
    pub async fn next_reply(&mut self) -> Result<ReceivedReply, ProviderError> {
        let installation = self
            .installation
            .clone()
            .ok_or(ProviderError::Authentication)?;
        loop {
            let socket = self.socket.as_mut().ok_or(ProviderError::Disconnected)?;
            let event = tokio::select! {
                result = next_json(socket) => result?,
                _ = tokio::time::sleep_until(self.heartbeat_at) => {
                    if self.awaiting_heartbeat { self.socket = None; return Err(ProviderError::Disconnected); }
                    send_json(socket, json!({"op":1,"d":self.sequence})).await?;
                    self.awaiting_heartbeat = true;
                    self.heartbeat_at = Instant::now() + self.heartbeat_interval;
                    continue;
                }
            };
            if let Some(sequence) = event.get("s").and_then(Value::as_i64) {
                self.sequence = Some(sequence);
            }
            match event.get("op").and_then(Value::as_u64) {
                Some(0) => match event.get("t").and_then(Value::as_str) {
                    Some("READY") => {
                        if event.pointer("/d/user/id").and_then(Value::as_str)
                            != Some(installation.as_str())
                        {
                            return Err(ProviderError::Authentication);
                        }
                        self.session = event
                            .pointer("/d/session_id")
                            .and_then(Value::as_str)
                            .filter(|s| s.len() <= 256)
                            .map(str::to_owned);
                        self.resume_url = event
                            .pointer("/d/resume_gateway_url")
                            .and_then(Value::as_str)
                            .filter(|s| s.len() <= 2048)
                            .map(str::to_owned);
                    }
                    Some("MESSAGE_CREATE") => {
                        if let Some(reply) = normalize(&event["d"], &installation) {
                            if reply.reply_to.is_empty() {
                                let channel = Http::json(
                                    self.http
                                        .get(&format!("channels/{}", reply.conversation))?
                                        .header(
                                            "Authorization",
                                            token_header("Bot ", &self.token)?,
                                        ),
                                    false,
                                )
                                .await?;
                                if channel["type"] != 1
                                    || channel["id"] != reply.conversation
                                    || !channel["recipients"].as_array().is_some_and(|users| {
                                        users.len() == 1 && users[0]["id"] == reply.controller
                                    })
                                {
                                    continue;
                                }
                            }
                            return Ok(ReceivedReply {
                                reply,
                                receipt: Receipt::Discord,
                            });
                        }
                    }
                    _ => {}
                },
                Some(1) => {
                    send_json(socket, json!({"op":1,"d":self.sequence})).await?;
                    self.awaiting_heartbeat = true;
                }
                Some(11) => self.awaiting_heartbeat = false,
                Some(7) => {
                    self.socket = None;
                    return Err(ProviderError::Disconnected);
                }
                Some(9) => {
                    if event.get("d").and_then(Value::as_bool) != Some(true) {
                        self.session = None;
                        self.resume_url = None;
                        self.sequence = None;
                    }
                    self.socket = None;
                    return Err(ProviderError::Disconnected);
                }
                _ => {}
            }
        }
    }
    pub async fn acknowledge(&mut self, receipt: Receipt) -> Result<(), ProviderError> {
        if receipt == Receipt::Discord {
            Ok(())
        } else {
            Err(ProviderError::Protocol)
        }
    }
    pub async fn send_message(
        &mut self,
        message: &OutgoingMessage,
    ) -> Result<PostedMessage, ProviderError> {
        if message.conversation.is_empty()
            || !message.conversation.bytes().all(|b| b.is_ascii_digit())
            || message.conversation.len() > 32
            || message.idempotency_key.is_empty()
            || message.idempotency_key.len() > 25
            || !message
                .idempotency_key
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_')
        {
            return Err(ProviderError::Configuration);
        }
        let text = escape(&message.text);
        if text.is_empty() || text.encode_utf16().count() > 2000 {
            return Err(ProviderError::Configuration);
        }
        self.identify_account().await?;
        let response = Http::json(self.http.post(&format!("channels/{}/messages", message.conversation))?.header("Authorization", token_header("Bot ", &self.token)?).json(&json!({"content":text,"allowed_mentions":{"parse":[],"users":[],"roles":[],"replied_user":false},"flags":4,"nonce":message.idempotency_key,"enforce_nonce":true})), true).await?;
        Ok(PostedMessage {
            message_id: snowflake(&response, "id").ok_or(ProviderError::Ambiguous)?,
        })
    }
    pub fn close(&mut self) {
        self.socket = None;
    }
}

fn normalize(message: &Value, installation: &str) -> Option<IncomingReply> {
    if message.pointer("/author/bot").and_then(Value::as_bool) == Some(true)
        || message.get("webhook_id").is_some()
        || message
            .get("edited_timestamp")
            .is_some_and(|v| !v.is_null())
        || !matches!(message.get("type").and_then(Value::as_u64), Some(0 | 19))
    {
        return None;
    }
    let pairing = message.get("guild_id").is_none()
        && message.get("message_reference").is_none()
        && pairing_text(message, "content");
    let reference = &message["message_reference"];
    if reference
        .get("type")
        .and_then(Value::as_u64)
        .is_some_and(|v| v != 0)
    {
        return None;
    }
    let conversation = snowflake(message, "channel_id")?;
    if reference
        .get("channel_id")
        .and_then(Value::as_str)
        .is_some_and(|id| id != conversation)
    {
        return None;
    }
    Some(IncomingReply {
        service: Service::Discord,
        installation: installation.to_owned(),
        conversation,
        controller: snowflake(message.get("author")?, "id")?,
        reply_to: if pairing {
            String::new()
        } else {
            snowflake(reference, "message_id")?
        },
        message_id: snowflake(message, "id")?,
        timestamp_unix: OffsetDateTime::parse(message.get("timestamp")?.as_str()?, &Rfc3339)
            .ok()?
            .unix_timestamp(),
        text: if message.get("guild_id").is_some() && message["content"].as_str() == Some("") {
            String::new()
        } else {
            reply_text(message, "content")?
        },
    })
}

fn escape(text: &str) -> String {
    let mut result = String::with_capacity(text.len());
    for c in text.chars() {
        if matches!(
            c,
            '\\' | '*'
                | '_'
                | '~'
                | '`'
                | '|'
                | '>'
                | '#'
                | '['
                | ']'
                | '('
                | ')'
                | '-'
                | '+'
                | '.'
                | '!'
        ) {
            result.push('\\');
        }
        if c == '<' {
            result.push('＜');
        } else {
            result.push(c);
        }
    }
    result
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn user_identity_in_a_dm_and_empty_guild_reply() {
        let mut message = json!({"type":0,"id":"3","channel_id":"4","author":{"id":"7","username":"someone else"},"timestamp":"2026-01-01T00:00:00Z","content":"BC-1234567890abcdef"});
        let pairing = normalize(&message, "2").unwrap();
        assert!(pairing.reply_to.is_empty());
        assert_eq!(pairing.controller, "7");
        message["guild_id"] = json!("11");
        assert!(normalize(&message, "2").is_none());
        message["type"] = json!(19);
        message["message_reference"] = json!({"message_id":"1"});
        message["content"] = json!("");
        let reply = normalize(&message, "2").unwrap();
        assert_eq!(reply.reply_to, "1");
        assert!(reply.text.is_empty());
    }
}
