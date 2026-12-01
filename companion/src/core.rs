use crate::{
    credentials::{CredentialKey, CredentialStore, OsCredentialStore, Secret},
    exchange::Exchange,
    providers::Service,
    relay::{Relay, Status, now},
    service::ProviderWorker,
    state::{Grant, Limits, PrivateState, SessionKey},
};
use directories::ProjectDirs;
use std::{
    fs::{self, File, OpenOptions},
    path::Path,
    sync::{Arc, Mutex, MutexGuard, mpsc},
    thread,
    time::Duration,
};
use uuid::Uuid;

pub struct Core {
    relay: Arc<Mutex<Relay>>,
    stop: mpsc::Sender<()>,
    thread: Option<thread::JoinHandle<()>>,
    setup: Mutex<()>,
    _lock: File,
}
type Result<T> = std::result::Result<T, &'static str>;

impl Core {
    /// Initialize only during explicit first-time setup; reopening never creates a missing ledger.
    pub fn initialize(exchange: &Path) -> Result<Self> {
        fs::create_dir_all(exchange).map_err(|_| "exchange_unavailable")?;
        Self::start(exchange, true)
    }
    pub fn open(exchange: &Path) -> Result<Self> {
        Self::start(exchange, false)
    }
    fn start(exchange: &Path, initialize: bool) -> Result<Self> {
        let exchange = exchange.canonicalize().map_err(|_| "exchange_missing")?;
        let dirs =
            ProjectDirs::from("org", "BetterChat", "BetterChat").ok_or("private_directory")?;
        let base = dirs.data_local_dir();
        if base.starts_with(&exchange) || exchange.starts_with(base) {
            return Err("overlapping_directories");
        }
        fs::create_dir_all(base).map_err(|_| "private_directory")?;
        let base = base.canonicalize().map_err(|_| "private_directory")?;
        if base.starts_with(&exchange) || exchange.starts_with(&base) {
            return Err("overlapping_directories");
        }
        let key = Uuid::new_v5(
            &Uuid::NAMESPACE_URL,
            exchange.as_os_str().as_encoded_bytes(),
        );
        let private = base.join(key.to_string());
        if initialize {
            let mut builder = fs::DirBuilder::new();
            #[cfg(unix)]
            {
                use std::os::unix::fs::DirBuilderExt;
                builder.mode(0o700);
            }
            builder
                .create(&private)
                .map_err(|_| "already_initialized_or_unavailable")?;
        }
        let lock = OpenOptions::new()
            .create(true)
            .truncate(false)
            .write(true)
            .open(private.join("relay.lock"))
            .map_err(|_| "private_directory")?;
        fs2::FileExt::try_lock_exclusive(&lock).map_err(|_| "already_running")?;
        let path = private.join("relay.sqlite");
        let db = if initialize {
            PrivateState::initialize(&path, Limits::default())
        } else {
            PrivateState::open(&path, Limits::default())
        }
        .map_err(|_| "ledger_unavailable")?;
        let exchange = Exchange::open(&exchange).map_err(|_| "exchange_unavailable")?;
        let relay = Arc::new(Mutex::new(Relay::new(
            db,
            exchange,
            crate::relay::BUILD_EVIDENCE,
        )));
        let worker = relay.clone();
        let (stop, rx) = mpsc::channel();
        let thread = thread::Builder::new()
            .name("betterchat-relay".into())
            .spawn(move || {
                loop {
                    {
                        let Ok(mut r) = worker.lock() else { break };
                        if let Err(reason) = r.tick() {
                            let _ = r.pause();
                            r.status.error = Some(reason);
                        }
                    }
                    if rx.recv_timeout(Duration::from_secs(1))
                        != Err(mpsc::RecvTimeoutError::Timeout)
                    {
                        break;
                    }
                }
            })
            .map_err(|_| "worker_start")?;
        Ok(Self {
            relay,
            stop,
            thread: Some(thread),
            setup: Mutex::new(()),
            _lock: lock,
        })
    }
    fn relay(&self) -> Result<MutexGuard<'_, Relay>> {
        self.relay.lock().map_err(|_| "worker_failed")
    }
    pub fn capabilities(&self) -> crate::Capabilities {
        crate::relay::BUILD_EVIDENCE
    }
    pub fn status(&self) -> Result<Status> {
        Ok(self.relay()?.status.clone())
    }
    pub fn command_status(&self, id: &str) -> Result<Option<crate::state::CommandStatus>> {
        self.relay()?.db.status(id).map_err(|_| "ledger")
    }
    pub fn grants(&self, session: &SessionKey) -> Result<Vec<Grant>> {
        self.relay()?.db.grants(session).map_err(|_| "ledger")
    }
    pub fn confirm(&self, g: &Grant) -> Result<()> {
        if !crate::policy::scope(&g.stream, g.target.as_deref().unwrap_or("")) {
            return Err("invalid_grant");
        }
        let mut r = self.relay()?;
        r.revoke_attachment()?;
        r.db.approve_grant(g, now()).map_err(|_| "grant_rejected")
    }
    pub fn revoke(&self, id: &str) -> Result<()> {
        let mut r = self.relay()?;
        r.revoke_attachment()?;
        r.db.revoke_grant(id, now()).map_err(|_| "ledger")
    }
    pub fn store_credential(
        &self,
        key: CredentialKey,
        secret: Secret,
    ) -> std::result::Result<(), crate::credentials::CredentialError> {
        let _setup = self
            .setup
            .lock()
            .map_err(|_| crate::credentials::CredentialError::Unavailable)?;
        let service = match key {
            CredentialKey::DiscordBot => Service::Discord,
            CredentialKey::TelegramBot => Service::Telegram,
            CredentialKey::SlackBot | CredentialKey::SlackApp => Service::Slack,
        };
        let mut r = self
            .relay()
            .map_err(|_| crate::credentials::CredentialError::Unavailable)?;
        if r.workers.contains_key(&service) {
            r.revoke_attachment()
                .map_err(|_| crate::credentials::CredentialError::Unavailable)?;
            r.workers.remove(&service);
        }
        drop(r);
        OsCredentialStore.store(key, secret)
    }
    pub fn connect(&self, service: Service) -> Result<()> {
        let _setup = self.setup.lock().map_err(|_| "worker_failed")?;
        {
            let mut relay = self.relay()?;
            if relay.workers.contains_key(&service) {
                relay.revoke_attachment()?;
                relay.workers.remove(&service);
            }
        }
        let worker = ProviderWorker::start(service, &OsCredentialStore, now()).map_err(
            |error| match error {
                crate::service::WorkerError::Credential { error, .. } => error.message(),
                _ => "provider_setup_failed",
            },
        )?;
        self.relay()?.workers.insert(service, worker);
        Ok(())
    }
    pub fn pause(&self) -> Result<()> {
        self.relay()?.pause()
    }
    pub fn resume(&self) -> Result<()> {
        self.relay()?.resume()
    }
    pub fn test_message(&self, session: &SessionKey, grant_id: &str) -> Result<String> {
        let mut r = self.relay()?;
        let g =
            r.db.grants(session)
                .map_err(|_| "ledger")?
                .into_iter()
                .find(|g| g.id == grant_id)
                .ok_or("unconfirmed_destination")?;
        r.test_post(&g)
    }
}
impl Drop for Core {
    fn drop(&mut self) {
        let _ = self.stop.send(());
        if let Some(t) = self.thread.take() {
            let _ = t.join();
        }
        if let Ok(mut r) = self.relay.lock() {
            let _ = r.pause();
        }
    }
}
