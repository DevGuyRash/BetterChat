//! Typed, bounded provider transports. Policy and durable replay decisions belong to the core.

mod discord;
mod slack;
mod telegram;

pub use discord::Discord;
pub use slack::Slack;
pub use telegram::Telegram;

use crate::credentials::Secret;
use futures_util::{SinkExt, StreamExt};
use reqwest::{Client, RequestBuilder, Url};
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::{fmt, time::Duration};
use tokio::net::TcpStream;
use tokio_tungstenite::{
    MaybeTlsStream, WebSocketStream,
    tungstenite::{Message, protocol::WebSocketConfig},
};

const MAX_RESPONSE_BYTES: usize = 256 * 1024;
const MAX_ID_BYTES: usize = 256;
const MAX_TEXT_BYTES: usize = 64 * 1024;
type Socket = WebSocketStream<MaybeTlsStream<TcpStream>>;

#[derive(Clone, Copy, Debug, Deserialize, Serialize, PartialEq, Eq, Hash)]
#[serde(rename_all = "lowercase")]
pub enum Service {
    Discord,
    Slack,
    Telegram,
}

impl Service {
    pub const fn as_str(self) -> &'static str {
        match self {
            Self::Discord => "discord",
            Self::Slack => "slack",
            Self::Telegram => "telegram",
        }
    }
}

impl fmt::Display for Service {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(self.as_str())
    }
}

#[derive(Clone, Deserialize, Serialize, PartialEq, Eq)]
pub struct IncomingReply {
    pub service: Service,
    pub installation: String,
    pub conversation: String,
    pub controller: String,
    pub reply_to: String,
    pub message_id: String,
    pub timestamp_unix: i64,
    pub text: String,
}

#[derive(Clone, PartialEq, Eq)]
pub struct OutgoingMessage {
    pub conversation: String,
    pub text: String,
    pub idempotency_key: String,
}

impl fmt::Debug for IncomingReply {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("IncomingReply")
            .field("service", &self.service)
            .field("installation", &self.installation)
            .field("conversation", &self.conversation)
            .field("controller", &self.controller)
            .field("reply_to", &self.reply_to)
            .field("message_id", &self.message_id)
            .field("timestamp_unix", &self.timestamp_unix)
            .field("text", &"[redacted]")
            .finish()
    }
}

impl fmt::Debug for OutgoingMessage {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("OutgoingMessage")
            .field("conversation", &self.conversation)
            .field("idempotency_key", &self.idempotency_key)
            .field("text", &"[redacted]")
            .finish()
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct PostedMessage {
    pub message_id: String,
}

/// Transport receipt for one incoming event. Its acknowledgement lets the worker receive again.
#[derive(Debug, PartialEq, Eq)]
pub enum Receipt {
    Discord,
    Slack(String),
    Telegram(i64),
}

#[derive(Debug, PartialEq, Eq)]
pub struct ReceivedReply {
    pub reply: IncomingReply,
    pub receipt: Receipt,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum ProviderError {
    Configuration,
    Authentication,
    RateLimited {
        retry_after: Option<u64>,
    },
    Rejected {
        status: u16,
    },
    Unavailable,
    Protocol,
    Disconnected,
    PendingAcknowledgement,
    WebhookConfigured,
    /// A request may have reached the provider; retry requires a new user decision.
    Ambiguous,
}

impl fmt::Display for ProviderError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(match self {
            Self::Configuration => "invalid provider configuration",
            Self::Authentication => "provider authentication failed",
            Self::RateLimited { .. } => "provider rate limited the operation",
            Self::Rejected { .. } => "provider rejected the operation",
            Self::Unavailable => "provider unavailable",
            Self::Protocol => "invalid provider response",
            Self::Disconnected => "provider connection ended",
            Self::PendingAcknowledgement => "provider receipt awaits acknowledgement",
            Self::WebhookConfigured => "Telegram webhook is configured; polling was not started",
            Self::Ambiguous => "provider send outcome unknown",
        })
    }
}
impl std::error::Error for ProviderError {}

pub enum ProviderClient {
    Discord(Discord),
    Slack(Slack),
    Telegram(Telegram),
}

impl ProviderClient {
    pub fn service(&self) -> Service {
        match self {
            Self::Discord(_) => Service::Discord,
            Self::Slack(_) => Service::Slack,
            Self::Telegram(_) => Service::Telegram,
        }
    }
    pub fn installation(&self) -> Option<&str> {
        match self {
            Self::Discord(c) => c.installation(),
            Self::Slack(c) => c.installation(),
            Self::Telegram(c) => c.installation(),
        }
    }
    pub async fn connect(&mut self) -> Result<(), ProviderError> {
        match self {
            Self::Discord(c) => c.connect().await,
            Self::Slack(c) => c.connect().await,
            Self::Telegram(c) => c.connect().await,
        }
    }
    pub async fn next_reply(&mut self) -> Result<ReceivedReply, ProviderError> {
        match self {
            Self::Discord(c) => c.next_reply().await,
            Self::Slack(c) => c.next_reply().await,
            Self::Telegram(c) => c.next_reply().await,
        }
    }
    pub async fn acknowledge(&mut self, receipt: Receipt) -> Result<(), ProviderError> {
        match self {
            Self::Discord(c) => c.acknowledge(receipt).await,
            Self::Slack(c) => c.acknowledge(receipt).await,
            Self::Telegram(c) => c.acknowledge(receipt).await,
        }
    }
    pub async fn send_message(
        &mut self,
        message: &OutgoingMessage,
    ) -> Result<PostedMessage, ProviderError> {
        match self {
            Self::Discord(c) => c.send_message(message).await,
            Self::Slack(c) => c.send_message(message).await,
            Self::Telegram(c) => c.send_message(message).await,
        }
    }
    pub fn close(&mut self) {
        match self {
            Self::Discord(c) => c.close(),
            Self::Slack(c) => c.close(),
            Self::Telegram(c) => c.close(),
        }
    }
}

struct Http {
    client: Client,
    base: Url,
    local: bool,
}

impl Http {
    fn new(base: &str, local: bool) -> Result<Self, ProviderError> {
        let base = Url::parse(base).map_err(|_| ProviderError::Configuration)?;
        if (local && (!is_loopback(&base) || base.scheme() != "http"))
            || (!local && base.scheme() != "https")
            || !base.username().is_empty()
            || base.password().is_some()
            || base.query().is_some()
            || base.fragment().is_some()
            || !base.path().ends_with('/')
        {
            return Err(ProviderError::Configuration);
        }
        let client = Client::builder()
            .retry(reqwest::retry::never())
            .redirect(reqwest::redirect::Policy::none())
            .timeout(Duration::from_secs(35))
            .connect_timeout(Duration::from_secs(10))
            .build()
            .map_err(|_| ProviderError::Configuration)?;
        Ok(Self {
            client,
            base,
            local,
        })
    }
    fn get(&self, path: &str) -> Result<RequestBuilder, ProviderError> {
        Ok(self.client.get(self.url(path)?))
    }
    fn post(&self, path: &str) -> Result<RequestBuilder, ProviderError> {
        Ok(self.client.post(self.url(path)?))
    }
    fn url(&self, path: &str) -> Result<Url, ProviderError> {
        // A Telegram token contains ':', which otherwise makes a relative API path a URI scheme.
        let relative = zeroize::Zeroizing::new(format!("./{path}"));
        self.base
            .join(&relative)
            .map_err(|_| ProviderError::Configuration)
    }
    async fn json(request: RequestBuilder, sending: bool) -> Result<Value, ProviderError> {
        let uncertain = || {
            if sending {
                ProviderError::Ambiguous
            } else {
                ProviderError::Unavailable
            }
        };
        let mut response = request.send().await.map_err(|_| uncertain())?;
        let status = response.status();
        if status.as_u16() == 429 {
            let mut retry_after = response
                .headers()
                .get("retry-after")
                .and_then(|v| v.to_str().ok())
                .and_then(|v| v.parse::<f64>().ok())
                .and_then(retry_seconds);
            let mut bytes = Vec::new();
            while let Ok(Some(chunk)) = response.chunk().await {
                if bytes.len().saturating_add(chunk.len()) > MAX_RESPONSE_BYTES {
                    break;
                }
                bytes.extend_from_slice(&chunk);
            }
            if retry_after.is_none()
                && let Ok(value) = serde_json::from_slice::<Value>(&bytes)
            {
                retry_after = value
                    .get("retry_after")
                    .or_else(|| value.pointer("/parameters/retry_after"))
                    .and_then(Value::as_f64)
                    .and_then(retry_seconds);
            }
            return Err(ProviderError::RateLimited { retry_after });
        }
        if !status.is_success() {
            return Err(match status.as_u16() {
                401 | 403 => ProviderError::Authentication,
                500..=599 if sending => ProviderError::Ambiguous,
                500..=599 => ProviderError::Unavailable,
                status => ProviderError::Rejected { status },
            });
        }
        if response
            .content_length()
            .is_some_and(|size| size > MAX_RESPONSE_BYTES as u64)
        {
            return Err(if sending {
                ProviderError::Ambiguous
            } else {
                ProviderError::Protocol
            });
        }
        let mut bytes = Vec::new();
        while let Some(chunk) = response.chunk().await.map_err(|_| uncertain())? {
            if bytes.len().saturating_add(chunk.len()) > MAX_RESPONSE_BYTES {
                return Err(if sending {
                    ProviderError::Ambiguous
                } else {
                    ProviderError::Protocol
                });
            }
            bytes.extend_from_slice(&chunk);
        }
        serde_json::from_slice(&bytes).map_err(|_| {
            if sending {
                ProviderError::Ambiguous
            } else {
                ProviderError::Protocol
            }
        })
    }
    async fn socket(&self, address: &str, service: Service) -> Result<Socket, ProviderError> {
        let url = Url::parse(address).map_err(|_| ProviderError::Protocol)?;
        if (self.local && (!is_loopback(&url) || url.scheme() != "ws"))
            || (!self.local && !provider_socket_url(&url, service))
            || !url.username().is_empty()
            || url.password().is_some()
        {
            return Err(ProviderError::Protocol);
        }
        let config = WebSocketConfig::default()
            .max_message_size(Some(MAX_RESPONSE_BYTES))
            .max_frame_size(Some(MAX_RESPONSE_BYTES));
        tokio::time::timeout(
            Duration::from_secs(10),
            tokio_tungstenite::connect_async_with_config(address, Some(config), false),
        )
        .await
        .map_err(|_| ProviderError::Unavailable)?
        .map(|(socket, _)| socket)
        .map_err(|_| ProviderError::Unavailable)
    }
}

fn provider_socket_url(url: &Url, service: Service) -> bool {
    if url.scheme() != "wss" || url.port_or_known_default() != Some(443) {
        return false;
    }
    let Some(host) = url.host_str() else {
        return false;
    };
    match service {
        Service::Discord => {
            host == "gateway.discord.gg"
                || (host.starts_with("gateway-") && host.ends_with(".discord.gg"))
        }
        Service::Slack => matches!(
            host,
            "wss-primary.slack.com" | "wss-backup.slack.com" | "wss-mobile.slack.com"
        ),
        Service::Telegram => false,
    }
}

fn retry_seconds(seconds: f64) -> Option<u64> {
    if seconds.is_finite() && seconds >= 0.0 && seconds < u64::MAX as f64 {
        Some(seconds.ceil() as u64)
    } else {
        None
    }
}

fn is_loopback(url: &Url) -> bool {
    url.host_str()
        .and_then(|host| {
            host.trim_matches(['[', ']'])
                .parse::<std::net::IpAddr>()
                .ok()
        })
        .is_some_and(|ip| ip.is_loopback())
}

fn nonempty(value: &Value, field: &str) -> Option<String> {
    let text = value.get(field)?.as_str()?;
    if text.is_empty() || text.len() > MAX_ID_BYTES {
        None
    } else {
        Some(text.to_owned())
    }
}
fn numeric_id(value: &Value) -> Option<String> {
    value
        .as_i64()
        .map(|v| v.to_string())
        .or_else(|| value.as_u64().map(|v| v.to_string()))
}
fn snowflake(value: &Value, field: &str) -> Option<String> {
    let id = nonempty(value, field)?;
    if id.bytes().all(|b| b.is_ascii_digit()) {
        Some(id)
    } else {
        None
    }
}
fn pairing_text(message: &Value, field: &str) -> bool {
    message[field]
        .as_str()
        .and_then(|s| s.strip_prefix("BC-"))
        .is_some_and(|s| s.len() == 16 && s.bytes().all(|b| b.is_ascii_hexdigit()))
}
fn reply_text(value: &Value, field: &str) -> Option<String> {
    let text = value.get(field)?.as_str()?;
    if text.is_empty() || text.len() > MAX_TEXT_BYTES {
        None
    } else {
        Some(text.to_owned())
    }
}
fn token_header(
    prefix: &str,
    token: &Secret,
) -> Result<reqwest::header::HeaderValue, ProviderError> {
    if token.expose_secret().is_empty()
        || token.expose_secret().len() > 8192
        || !token.expose_secret().bytes().all(|b| b.is_ascii_graphic())
    {
        return Err(ProviderError::Configuration);
    }
    let header = zeroize::Zeroizing::new(format!("{prefix}{}", token.expose_secret()));
    let mut value = reqwest::header::HeaderValue::from_str(&header)
        .map_err(|_| ProviderError::Configuration)?;
    value.set_sensitive(true);
    Ok(value)
}
async fn send_json(socket: &mut Socket, value: Value) -> Result<(), ProviderError> {
    socket
        .send(Message::Text(value.to_string().into()))
        .await
        .map_err(|_| ProviderError::Disconnected)
}
async fn next_json(socket: &mut Socket) -> Result<Value, ProviderError> {
    loop {
        match socket.next().await {
            Some(Ok(Message::Text(text))) => {
                return serde_json::from_str(&text).map_err(|_| ProviderError::Protocol);
            }
            Some(Ok(Message::Ping(_))) | Some(Ok(Message::Pong(_))) => {
                socket
                    .flush()
                    .await
                    .map_err(|_| ProviderError::Disconnected)?;
            }
            Some(Ok(Message::Close(_))) | None => return Err(ProviderError::Disconnected),
            Some(Ok(_)) => return Err(ProviderError::Protocol),
            Some(Err(_)) => return Err(ProviderError::Disconnected),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn credential_bearing_websockets_use_only_vendor_gateway_hosts() {
        for url in [
            "wss://gateway.discord.gg/",
            "wss://gateway-us-east1-c.discord.gg/",
        ] {
            assert!(provider_socket_url(
                &Url::parse(url).unwrap(),
                Service::Discord
            ));
        }
        for url in [
            "wss://wss-primary.slack.com/link/?ticket=fixture",
            "wss://wss-backup.slack.com/",
        ] {
            assert!(provider_socket_url(
                &Url::parse(url).unwrap(),
                Service::Slack
            ));
        }
        for url in [
            "wss://gateway.discord.gg.evil.example/",
            "wss://discord.gg/",
            "wss://wss-primary.slack.com.evil.example/",
            "wss://untrusted-slack.com/",
            "wss://evil.example/gateway.discord.gg",
            "ws://gateway.discord.gg/",
            "wss://gateway.discord.gg:8443/",
        ] {
            let url = Url::parse(url).unwrap();
            assert!(!provider_socket_url(&url, Service::Discord));
            assert!(!provider_socket_url(&url, Service::Slack));
        }
    }
}
