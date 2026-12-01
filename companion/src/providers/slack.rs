use super::*;
use serde_json::json;

pub struct Slack {
    http: Http,
    app_token: Secret,
    bot_token: Secret,
    installation: Option<String>,
    team_id: Option<String>,
    socket: Option<Socket>,
    pending_envelope: Option<String>,
}

impl Slack {
    pub fn new(app_token: Secret, bot_token: Secret) -> Result<Self, ProviderError> {
        Self::build(app_token, bot_token, "https://slack.com/api/", false)
    }
    pub fn for_local_test(
        app_token: Secret,
        bot_token: Secret,
        base: &str,
    ) -> Result<Self, ProviderError> {
        Self::build(app_token, bot_token, base, true)
    }
    fn build(
        app_token: Secret,
        bot_token: Secret,
        base: &str,
        local: bool,
    ) -> Result<Self, ProviderError> {
        token_header("Bearer ", &app_token)?;
        token_header("Bearer ", &bot_token)?;
        Ok(Self {
            http: Http::new(base, local)?,
            app_token,
            bot_token,
            installation: None,
            team_id: None,
            socket: None,
            pending_envelope: None,
        })
    }
    pub fn installation(&self) -> Option<&str> {
        self.installation.as_deref()
    }
    async fn identify_account(&mut self) -> Result<(), ProviderError> {
        if self.installation.is_some() {
            return Ok(());
        }
        let response = checked(
            Http::json(
                self.http
                    .post("auth.test")?
                    .header("Authorization", token_header("Bearer ", &self.bot_token)?),
                false,
            )
            .await?,
            false,
        )?;
        let bot_id = nonempty(&response, "bot_id").ok_or(ProviderError::Authentication)?;
        let team_id = nonempty(&response, "team_id").ok_or(ProviderError::Protocol)?;
        self.installation = Some(format!("{team_id}:{bot_id}"));
        self.team_id = Some(team_id);
        Ok(())
    }
    pub async fn connect(&mut self) -> Result<(), ProviderError> {
        self.identify_account().await?;
        let response = checked(
            Http::json(
                self.http
                    .post("apps.connections.open")?
                    .header("Authorization", token_header("Bearer ", &self.app_token)?),
                false,
            )
            .await?,
            false,
        )?;
        let address = response
            .get("url")
            .and_then(Value::as_str)
            .filter(|s| s.len() <= 4096)
            .ok_or(ProviderError::Protocol)?;
        self.socket = Some(self.http.socket(address, Service::Slack).await?);
        self.pending_envelope = None;
        Ok(())
    }
    pub async fn next_reply(&mut self) -> Result<ReceivedReply, ProviderError> {
        if self.pending_envelope.is_some() {
            return Err(ProviderError::PendingAcknowledgement);
        }
        let installation = self
            .installation
            .clone()
            .ok_or(ProviderError::Authentication)?;
        let team_id = self.team_id.clone().ok_or(ProviderError::Authentication)?;
        loop {
            let socket = self.socket.as_mut().ok_or(ProviderError::Disconnected)?;
            let envelope = next_json(socket).await?;
            match envelope.get("type").and_then(Value::as_str) {
                Some("hello") => continue,
                Some("disconnect") => {
                    self.socket = None;
                    return Err(ProviderError::Disconnected);
                }
                _ => {}
            }
            let envelope_id = nonempty(&envelope, "envelope_id").ok_or(ProviderError::Protocol)?;
            if envelope.get("type").and_then(Value::as_str) == Some("events_api")
                && let Some(reply) = normalize(&envelope["payload"], &installation, &team_id)
            {
                self.pending_envelope = Some(envelope_id.clone());
                return Ok(ReceivedReply {
                    reply,
                    receipt: Receipt::Slack(envelope_id),
                });
            }
            send_json(socket, json!({"envelope_id":envelope_id})).await?;
        }
    }
    pub async fn acknowledge(&mut self, receipt: Receipt) -> Result<(), ProviderError> {
        let Receipt::Slack(envelope_id) = receipt else {
            return Err(ProviderError::Protocol);
        };
        if self.pending_envelope.as_deref() != Some(envelope_id.as_str()) {
            return Err(ProviderError::Protocol);
        }
        send_json(
            self.socket.as_mut().ok_or(ProviderError::Disconnected)?,
            json!({"envelope_id":envelope_id}),
        )
        .await?;
        self.pending_envelope = None;
        Ok(())
    }
    pub async fn send_message(
        &mut self,
        message: &OutgoingMessage,
    ) -> Result<PostedMessage, ProviderError> {
        if message.conversation.is_empty()
            || message.conversation.len() > 256
            || !message
                .conversation
                .bytes()
                .all(|b| b.is_ascii_alphanumeric())
            || message.text.is_empty()
            || message.text.chars().count() > 4000
        {
            return Err(ProviderError::Configuration);
        }
        self.identify_account().await?;
        let text = message
            .text
            .replace('&', "&amp;")
            .replace('<', "&lt;")
            .replace('>', "&gt;");
        let response = checked(Http::json(self.http.post("chat.postMessage")?.header("Authorization", token_header("Bearer ", &self.bot_token)?).json(&json!({"channel":message.conversation,"text":text,"mrkdwn":false,"parse":"none","link_names":false,"unfurl_links":false,"unfurl_media":false,"unfurl_app_links":false})), true).await?, true)?;
        if response.get("channel").and_then(Value::as_str) != Some(message.conversation.as_str()) {
            return Err(ProviderError::Ambiguous);
        }
        Ok(PostedMessage {
            message_id: nonempty(&response, "ts")
                .filter(|s| timestamp(s).is_some())
                .ok_or(ProviderError::Ambiguous)?,
        })
    }
    pub fn close(&mut self) {
        self.socket = None;
        self.pending_envelope = None;
    }
}

fn checked(value: Value, sending: bool) -> Result<Value, ProviderError> {
    match value.get("ok").and_then(Value::as_bool) {
        Some(true) => Ok(value),
        Some(false) => Err(match value.get("error").and_then(Value::as_str) {
            Some(
                "invalid_auth" | "not_authed" | "token_revoked" | "account_inactive"
                | "missing_scope",
            ) => ProviderError::Authentication,
            Some("ratelimited") => ProviderError::RateLimited { retry_after: None },
            Some("internal_error" | "fatal_error" | "request_timeout") if sending => {
                ProviderError::Ambiguous
            }
            Some("internal_error" | "fatal_error" | "request_timeout") => {
                ProviderError::Unavailable
            }
            Some(_) => ProviderError::Rejected { status: 400 },
            None if sending => ProviderError::Ambiguous,
            None => ProviderError::Protocol,
        }),
        None if sending => Err(ProviderError::Ambiguous),
        None => Err(ProviderError::Protocol),
    }
}

fn timestamp(value: &str) -> Option<i64> {
    let (seconds, fractional) = value.split_once('.')?;
    if seconds.is_empty()
        || fractional.is_empty()
        || !seconds
            .bytes()
            .chain(fractional.bytes())
            .all(|b| b.is_ascii_digit())
    {
        return None;
    }
    seconds.parse().ok()
}

fn normalize(payload: &Value, installation: &str, team_id: &str) -> Option<IncomingReply> {
    if payload.get("type")?.as_str()? != "event_callback"
        || payload.get("team_id")?.as_str()? != team_id
    {
        return None;
    }
    let event = payload.get("event")?;
    if event.get("type")?.as_str()? != "message"
        || event.get("subtype").is_some()
        || event.get("bot_id").is_some()
        || event.get("app_id").is_some()
        || event.get("edited").is_some()
    {
        return None;
    }
    let message_id = nonempty(event, "ts")?;
    let pairing = event["channel_type"] == "im"
        && event.get("thread_ts").is_none()
        && pairing_text(event, "text");
    let reply_to = if pairing {
        String::new()
    } else {
        nonempty(event, "thread_ts")?
    };
    if message_id == reply_to || (!pairing && timestamp(&reply_to).is_none()) {
        return None;
    }
    Some(IncomingReply {
        service: Service::Slack,
        installation: installation.to_owned(),
        conversation: nonempty(event, "channel")?,
        controller: nonempty(event, "user")?,
        reply_to,
        timestamp_unix: timestamp(&message_id)?,
        message_id,
        text: reply_text(event, "text")?
            .replace("&lt;", "<")
            .replace("&gt;", ">")
            .replace("&amp;", "&"),
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn direct_pairing_uses_slack_user_and_team() {
        let mut payload = json!({"type":"event_callback","team_id":"T1","event":{"type":"message","channel_type":"im","channel":"D2","user":"U3","ts":"1700000000.000001","text":"BC-0123456789abcdef"}});
        let reply = normalize(&payload, "T1:B1", "T1").unwrap();
        assert_eq!(
            (
                reply.controller.as_str(),
                reply.conversation.as_str(),
                reply.reply_to.as_str()
            ),
            ("U3", "D2", "")
        );
        payload["event"]["channel_type"] = json!("channel");
        assert!(normalize(&payload, "T1:B1", "T1").is_none());
    }
}
