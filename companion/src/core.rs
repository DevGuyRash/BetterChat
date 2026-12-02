use crate::{
    credentials::{CredentialKey, CredentialStore, OsCredentialStore, Secret},
    exchange::Exchange,
    providers::Service,
    relay::{Relay, Status, now},
    service::ProviderWorker,
    state::{Grant, GrantLifetime, Limits, PrivateState, SavedGrant, SessionKey},
};
use directories::ProjectDirs;
use std::{
    fs::{self, File, OpenOptions},
    path::Path,
    sync::{
        Arc, Mutex, MutexGuard,
        atomic::{AtomicBool, AtomicU64, Ordering},
        mpsc,
    },
    thread,
    time::{Duration, Instant},
};
use uuid::Uuid;

pub struct Core {
    shared: Arc<Shared>,
    wake: Option<mpsc::SyncSender<()>>,
    thread: Option<thread::JoinHandle<()>>,
    setup: Mutex<()>,
    _lock: File,
}
type Result<T> = std::result::Result<T, &'static str>;

struct View {
    identity_fresh_until: Option<Instant>,
    status: Status,
    bindings: std::collections::HashMap<Service, crate::ControllerBinding>,
    grants: Result<Vec<SavedGrant>>,
}

struct Shared {
    relay: Mutex<Relay>,
    view: Mutex<View>,
    pause_requests: Arc<AtomicU64>,
}

impl Shared {
    fn update<T>(&self, action: impl FnOnce(&mut Relay) -> Result<T>) -> Result<T> {
        let mut relay = self.relay.lock().map_err(|_| "worker_failed")?;
        let result = action(&mut relay);
        self.publish_view(&mut relay, 0)?;
        result
    }

    fn poll(&self) -> Result<()> {
        let mut relay = self.relay.lock().map_err(|_| "worker_failed")?;
        let requested = self.pause_requests.load(Ordering::Acquire);
        if requested != 0 {
            relay.status.pause_error = relay.pause().err();
        } else {
            relay.poll();
        }
        self.publish_view(&mut relay, requested)
    }

    fn publish_view(&self, relay: &mut Relay, applied_requests: u64) -> Result<()> {
        let (generation, retry_grants) = {
            let view = self.view.lock().map_err(|_| "worker_failed")?;
            (view.status.grants_generation, view.grants.is_err())
        };
        let grants = (retry_grants || generation != relay.status.grants_generation)
            .then(|| relay.db.saved_grants().map_err(|_| "ledger"));
        if retry_grants && grants.as_ref().is_some_and(|g| g.is_ok()) {
            relay.status.grants_generation = relay.status.grants_generation.wrapping_add(1);
        }
        let mut view = self.view.lock().map_err(|_| "worker_failed")?;
        view.identity_fresh_until = relay.identity_fresh_until;
        view.status = relay.status.clone();
        view.bindings.clone_from(&relay.bindings);
        if let Some(grants) = grants {
            view.grants = grants;
        }
        if applied_requests != 0 {
            self.pause_requests
                .fetch_sub(applied_requests, Ordering::AcqRel);
        }
        Ok(())
    }
}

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
        let dirs =
            ProjectDirs::from("org", "BetterChat", "BetterChat").ok_or("private_directory")?;
        Self::start_in(exchange, initialize, dirs.data_local_dir())
    }
    fn start_in(exchange: &Path, initialize: bool, base: &Path) -> Result<Self> {
        let exchange = exchange.canonicalize().map_err(|_| "exchange_missing")?;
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
            #[cfg_attr(not(unix), allow(unused_mut))]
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
        let relay = Relay::new(db, exchange, crate::relay::BUILD_EVIDENCE);
        Self::start_worker(relay, lock)
    }

    fn start_worker(relay: Relay, lock: File) -> Result<Self> {
        let view = View {
            identity_fresh_until: relay.identity_fresh_until,
            status: relay.status.clone(),
            bindings: relay.bindings.clone(),
            grants: relay.db.saved_grants().map_err(|_| "ledger"),
        };
        let shared = Arc::new(Shared {
            pause_requests: relay.pause_requests.clone(),
            relay: Mutex::new(relay),
            view: Mutex::new(view),
        });
        let worker = shared.clone();
        let (wake, rx) = mpsc::sync_channel(1);
        let thread = thread::Builder::new()
            .name("betterchat-relay".into())
            .spawn(move || {
                loop {
                    if worker.poll().is_err() {
                        break;
                    }
                    if rx.recv_timeout(Duration::from_secs(1))
                        == Err(mpsc::RecvTimeoutError::Disconnected)
                    {
                        break;
                    }
                }
            })
            .map_err(|_| "worker_start")?;
        Ok(Self {
            shared,
            wake: Some(wake),
            thread: Some(thread),
            setup: Mutex::new(()),
            _lock: lock,
        })
    }
    fn view(&self) -> Result<MutexGuard<'_, View>> {
        if self
            .thread
            .as_ref()
            .is_none_or(|thread| thread.is_finished())
        {
            return Err("worker_failed");
        }
        self.shared.view.lock().map_err(|_| "worker_failed")
    }
    pub fn capabilities(&self) -> crate::Capabilities {
        crate::relay::BUILD_EVIDENCE
    }
    pub fn status(&self) -> Result<Status> {
        let view = self.view()?;
        let mut status = view.status.clone();
        status.identity_fresh = view
            .identity_fresh_until
            .is_some_and(|until| Instant::now() < until);
        status.pause_requested = self.shared.pause_requests.load(Ordering::Acquire) != 0;
        Ok(status)
    }
    pub fn command_status(&self, id: &str) -> Result<Option<crate::state::CommandStatus>> {
        self.shared
            .relay
            .lock()
            .map_err(|_| "worker_failed")?
            .db
            .status(id)
            .map_err(|_| "ledger")
    }
    pub fn begin_pairing(&self, service: Service) -> Result<String> {
        self.shared.update(|r| r.begin_pairing(service))
    }
    pub fn controller_binding(&self, service: Service) -> Result<Option<crate::ControllerBinding>> {
        Ok(self.view()?.bindings.get(&service).cloned())
    }
    pub fn grants(&self, session: &SessionKey) -> Result<Vec<Grant>> {
        Ok(self
            .saved_grants(session)?
            .into_iter()
            .map(|row| row.grant)
            .collect())
    }
    pub fn saved_grants(&self, session: &SessionKey) -> Result<Vec<SavedGrant>> {
        Ok(self
            .view()?
            .grants
            .as_ref()
            .map_err(|e| *e)?
            .iter()
            .filter(|row| &row.grant.session == session)
            .cloned()
            .collect())
    }
    pub fn confirm(&self, g: &Grant) -> Result<()> {
        self.confirm_batch(std::slice::from_ref(g), GrantLifetime::Remembered)
    }
    pub fn confirm_session(&self, g: &Grant) -> Result<()> {
        self.confirm_batch(std::slice::from_ref(g), GrantLifetime::Session)
    }
    pub fn confirm_batch(&self, grants: &[Grant], lifetime: GrantLifetime) -> Result<()> {
        self.shared.update(|r| r.confirm_batch(grants, lifetime))
    }
    /// `confirm_batch` for the game session the player saw (`Status::peer_epoch`
    /// when they chose): an approval queued across a reconnect is refused
    /// rather than granted to the next session.
    pub fn confirm_batch_seen(
        &self,
        grants: &[Grant],
        lifetime: GrantLifetime,
        peer_epoch: u64,
    ) -> Result<()> {
        self.shared.update(|r| {
            if r.status.peer_epoch != peer_epoch {
                return Err("session_changed");
            }
            r.confirm_batch(grants, lifetime)
        })
    }
    pub fn revoke(&self, id: &str) -> Result<()> {
        self.shared.update(|r| r.revoke_grant(id))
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
        self.disconnect(service)
            .map_err(|_| crate::credentials::CredentialError::Unavailable)?;
        OsCredentialStore.store(key, secret)
    }
    pub fn connect(&self, service: Service) -> Result<()> {
        let _setup = self.setup.lock().map_err(|_| "worker_failed")?;
        self.disconnect(service)?;
        let worker = ProviderWorker::start(service, &OsCredentialStore, now()).map_err(
            |error| match error {
                crate::service::WorkerError::Credential { error, .. } => error.message(),
                _ => "provider_setup_failed",
            },
        )?;
        self.shared.update(|r| {
            r.workers.insert(service, worker);
            Ok(())
        })
    }
    fn disconnect(&self, service: Service) -> Result<()> {
        self.shared.update(|r| {
            if r.workers.contains_key(&service) {
                r.revoke_attachment()?;
                r.workers.remove(&service);
                r.reset_pairing(service);
            }
            Ok(())
        })
    }
    pub fn pause(&self) -> Result<()> {
        let wake = self.wake.as_ref().ok_or("worker_failed")?;
        self.shared
            .pause_requests
            .try_update(Ordering::AcqRel, Ordering::Acquire, |n| n.checked_add(1))
            .map_err(|_| "pause_capacity")?;
        match wake.try_send(()) {
            Ok(()) | Err(mpsc::TrySendError::Full(())) => Ok(()),
            Err(mpsc::TrySendError::Disconnected(())) => Err("worker_failed"),
        }
    }
    pub fn resume(&self) -> Result<()> {
        self.resume_unless(&AtomicBool::new(false))
    }
    /// Resume unless `cancelled` is set by the time the relay lock is held, so
    /// a Cancel decided before the resume commits always wins.
    pub fn resume_unless(&self, cancelled: &AtomicBool) -> Result<()> {
        // An exited worker never drains the Pause counter; report that rather than a pending Pause.
        if self.thread.as_ref().is_none_or(|t| t.is_finished()) {
            return Err("worker_failed");
        }
        if self.shared.pause_requests.load(Ordering::Acquire) != 0 {
            return Err("pause_pending");
        }
        self.shared.update(|r| {
            if cancelled.load(Ordering::Acquire) {
                return Err("resume_cancelled");
            }
            if self.shared.pause_requests.load(Ordering::Acquire) != 0 {
                return Err("pause_pending");
            }
            r.resume()?;
            r.status.pause_error = None;
            Ok(())
        })
    }
    pub fn test_message(&self, session: &SessionKey, grant_id: &str) -> Result<String> {
        let mut r = self.shared.relay.lock().map_err(|_| "worker_failed")?;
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
        self.shared.pause_requests.fetch_max(1, Ordering::Release);
        self.wake.take();
        if let Some(t) = self.thread.take() {
            let _ = t.join();
        }
        if let Ok(mut r) = self.shared.relay.lock() {
            let _ = r.pause();
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::state::{ExportMode, GrantLifetime};
    use std::process::Command;

    #[test]
    fn pause_received_during_an_earlier_commit_is_applied_again() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("ledger");
        let db = PrivateState::initialize(&path, Limits::default()).unwrap();
        let relay = Relay::new(
            db,
            Exchange::open(dir.path()).unwrap(),
            crate::relay::BUILD_EVIDENCE,
        );
        let core = Core::start_worker(relay, tempfile::tempfile().unwrap()).unwrap();
        core.resume().unwrap();

        let ledger = rusqlite::Connection::open(&path).unwrap();
        ledger
            .execute_batch(
                "CREATE TABLE applied(n INTEGER);
            CREATE TRIGGER count_pauses AFTER UPDATE OF value ON meta
            WHEN NEW.key='paused' AND NEW.value='1' BEGIN INSERT INTO applied VALUES (1); END;",
            )
            .unwrap();
        crate::blocked_commit::while_commit_is_blocked(
            &path,
            || core.pause().unwrap(),
            || {
                core.pause().unwrap();
                assert_eq!(core.resume(), Err("pause_pending"));
            },
        );
        let deadline = Instant::now() + Duration::from_secs(5);
        while core.status().unwrap().pause_requested {
            assert!(Instant::now() < deadline);
            thread::sleep(Duration::from_millis(2));
        }
        let status = core.status().unwrap();
        assert!(status.paused && status.pause_error.is_none());
        let count: i64 = ledger
            .query_row("SELECT count(*) FROM applied", [], |r| r.get(0))
            .unwrap();
        assert_eq!(count, 2);
    }

    #[test]
    fn resume_reports_a_failed_worker_instead_of_a_pause_that_never_drains() {
        let dir = tempfile::tempdir().unwrap();
        let db = PrivateState::initialize(&dir.path().join("ledger"), Limits::default()).unwrap();
        let relay = Relay::new(
            db,
            Exchange::open(dir.path()).unwrap(),
            crate::relay::BUILD_EVIDENCE,
        );
        let core = Core::start_worker(relay, tempfile::tempfile().unwrap()).unwrap();
        // A panic while the relay lock is held makes the worker's next poll fail and stop.
        let _ = thread::scope(|s| {
            s.spawn(|| {
                let _held = core.shared.relay.lock().unwrap();
                panic!("poison the relay lock");
            })
            .join()
        });
        let _ = core.pause();
        let deadline = Instant::now() + Duration::from_secs(5);
        while !core.thread.as_ref().unwrap().is_finished() {
            assert!(Instant::now() < deadline, "the worker did not stop");
            thread::sleep(Duration::from_millis(2));
        }
        assert_ne!(core.shared.pause_requests.load(Ordering::Acquire), 0);
        assert_eq!(core.resume(), Err("worker_failed"));
    }

    #[test]
    fn an_approval_for_a_game_session_that_has_since_changed_is_refused() {
        let dir = tempfile::tempdir().unwrap();
        let db = PrivateState::initialize(&dir.path().join("ledger"), Limits::default()).unwrap();
        let relay = Relay::new(
            db,
            Exchange::open(dir.path()).unwrap(),
            crate::relay::BUILD_EVIDENCE,
        );
        let core = Core::start_worker(relay, tempfile::tempfile().unwrap()).unwrap();
        let session = crate::state::SessionKey {
            server: "127.0.0.1:16261".into(),
            account: "acct1".into(),
        };
        let grant = Grant {
            audience: crate::state::Audience::Personal,
            id: "g".into(),
            session: session.clone(),
            service: crate::providers::Service::Telegram,
            installation: "7".into(),
            conversation: "8".into(),
            controller: "9".into(),
            stream: "whisper".into(),
            target: None,
            mode: ExportMode::Notice,
            speak: true,
        };
        let seen = core.status().unwrap().peer_epoch;
        // The player clicked while looking at an earlier game session: refused
        // as such, before anything else is checked, and nothing is saved.
        assert_eq!(
            core.confirm_batch_seen(
                std::slice::from_ref(&grant),
                GrantLifetime::Session,
                seen.wrapping_add(1)
            ),
            Err("session_changed")
        );
        // The same click for the session still shown goes on to the usual checks.
        let current =
            core.confirm_batch_seen(std::slice::from_ref(&grant), GrantLifetime::Session, seen);
        assert!(current.is_err() && current != Err("session_changed"));
        assert!(core.saved_grants(&session).unwrap().is_empty());
    }

    #[test]
    fn window_can_poll_and_request_pause_while_the_relay_is_busy() {
        let dir = tempfile::tempdir().unwrap();
        let session = SessionKey {
            server: "server".into(),
            account: "account".into(),
        };
        let grant = Grant {
            id: "name-session-is-arbitrary".into(),
            session: session.clone(),
            audience: Default::default(),
            service: Service::Telegram,
            installation: "7".into(),
            controller: "9".into(),
            conversation: "8".into(),
            stream: "general".into(),
            target: None,
            mode: ExportMode::Notice,
            speak: false,
        };
        let mut db =
            PrivateState::initialize(&dir.path().join("ledger"), Limits::default()).unwrap();
        db.approve_grant(&grant, now()).unwrap();
        let relay = Relay::new(
            db,
            Exchange::open(dir.path()).unwrap(),
            crate::relay::BUILD_EVIDENCE,
        );
        let core = Core::start_worker(relay, tempfile::tempfile().unwrap()).unwrap();
        assert!(!core.status().unwrap().stop_pending);
        core.resume().unwrap();
        let ledger = rusqlite::Connection::open(dir.path().join("ledger")).unwrap();
        ledger.execute_batch("BEGIN EXCLUSIVE").unwrap();
        thread::scope(|scope| {
            let core = &core;
            let (entered, reading) = mpsc::channel();
            scope.spawn(move || {
                let relay = core.shared.relay.lock().unwrap();
                entered.send(()).unwrap();
                assert!(!relay.db.is_paused().unwrap());
            });
            reading.recv().unwrap();
            let (done, ui) = mpsc::channel();
            scope.spawn(move || {
                core.pause().unwrap();
                let status = core.status().unwrap();
                assert!(status.pause_requested && !status.paused);
                assert!(
                    core.controller_binding(Service::Telegram)
                        .unwrap()
                        .is_none()
                );
                let rows = core.saved_grants(&session).unwrap();
                assert_eq!(rows.len(), 1);
                assert_eq!(rows[0].lifetime, GrantLifetime::Remembered);
                assert_eq!(rows[0].grant, grant);
                done.send(()).unwrap();
            });
            let completed_while_busy = ui.recv_timeout(Duration::from_secs(2));
            ledger.execute_batch("ROLLBACK").unwrap();
            completed_while_busy.unwrap();
        });
        let deadline = Instant::now() + Duration::from_secs(5);
        loop {
            let status = core.status().unwrap();
            if !status.pause_requested {
                assert!(status.identity.is_none() && status.paused && status.stop_pending);
                assert!(!status.stop_acknowledged && status.pause_error.is_none());
                break;
            }
            assert!(Instant::now() < deadline);
            thread::yield_now();
        }
    }

    #[test]
    fn lock_is_per_exchange_and_released_on_process_exit() {
        const CHILD_DIR: &str = "BETTERCHAT_LOCK_TEST_CHILD_DIR";
        if let Some(root) = std::env::var_os(CHILD_DIR) {
            let root = Path::new(&root);
            let data = root.join("data");
            let other = root.join("other");
            let alias = other.join("..").join("exchange");
            assert_eq!(
                Core::start_in(&alias, false, &data).err(),
                Some("already_running")
            );
            #[cfg(any(windows, target_os = "macos"))]
            if root.join("EXCHANGE").try_exists().unwrap() {
                let alternate_case = root.join("EXCHANGE");
                assert_eq!(
                    Core::start_in(&alternate_case, false, &data).err(),
                    Some("already_running")
                );
            }
            let _independent = Core::start_in(&other, true, &data).unwrap();
            // Exit with the other exchange locked, without running Core::drop.
            std::process::exit(0);
        }

        let tmp = tempfile::tempdir().unwrap();
        let data = tmp.path().join("data");
        let exchange = tmp.path().join("exchange");
        let other = tmp.path().join("other");
        fs::create_dir(&exchange).unwrap();
        fs::create_dir(&other).unwrap();
        let _owner = Core::start_in(&exchange, true, &data).unwrap();
        let child = Command::new(std::env::current_exe().unwrap())
            .args([
                "--exact",
                "core::tests::lock_is_per_exchange_and_released_on_process_exit",
            ])
            .env(CHILD_DIR, tmp.path())
            .output()
            .unwrap();
        assert!(child.status.success(), "{child:?}");
        #[cfg(windows)]
        {
            // LockFileEx may release a terminated process's locks after wait returns.
            let deadline = std::time::Instant::now() + Duration::from_secs(5);
            loop {
                match Core::start_in(&other, false, &data) {
                    Err("already_running") if std::time::Instant::now() < deadline => {
                        thread::sleep(Duration::from_millis(25));
                    }
                    result => {
                        result.unwrap();
                        break;
                    }
                }
            }
        }
        #[cfg(not(windows))]
        Core::start_in(&other, false, &data).unwrap();
    }
}
