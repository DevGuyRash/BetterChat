use std::{
    fmt,
    sync::{
        Arc,
        atomic::{AtomicU64, Ordering},
    },
    thread,
    time::{Duration, SystemTime, UNIX_EPOCH},
};

use serde::Serialize;
use tokio::sync::{OwnedSemaphorePermit, Semaphore, mpsc, oneshot, watch};

use crate::{
    credentials::{CredentialError, CredentialKey, CredentialStore},
    providers::{
        Discord, IncomingReply, OutgoingMessage, ProviderClient, ProviderError, Receipt,
        ReceivedReply, Service, Slack, Telegram,
    },
};

pub const MAX_OUTSTANDING_JOBS: usize = 64;
const MAX_ID_BYTES: usize = 256;
const MAX_MESSAGE_BYTES: usize = 64 * 1024;
const MAX_RECONNECT_ATTEMPTS: u32 = 5;
const MAX_RECONNECT_WAIT_SECONDS: u64 = 60;

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(tag = "state", rename_all = "snake_case")]
pub enum ServiceStatus {
    Connecting,
    Reconnecting {
        attempt: u32,
        delay_seconds: u64,
        category: String,
    },
    Connected {
        installation: String,
        paused: bool,
    },
    Disconnected {
        category: String,
    },
    Stopped,
}

pub struct OutgoingJob {
    pub id: String,
    pub expected_installation: String,
    pub expires_unix: i64,
    pub message: OutgoingMessage,
}

impl fmt::Debug for OutgoingJob {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("OutgoingJob")
            .field("id", &self.id)
            .finish_non_exhaustive()
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum SendOutcome {
    Posted { message_id: String },
    Rejected { category: String },
    OutcomeUnknown,
}

pub enum WorkerEvent {
    Incoming {
        receipt_id: u64,
        reply: IncomingReply,
        paused: bool,
    },
    Outgoing {
        id: String,
        outcome: SendOutcome,
    },
}

impl fmt::Debug for WorkerEvent {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Incoming {
                receipt_id,
                reply,
                paused,
            } => f
                .debug_struct("Incoming")
                .field("receipt_id", receipt_id)
                .field("service", &reply.service)
                .field("message_id", &reply.message_id)
                .field("paused", paused)
                .finish_non_exhaustive(),
            Self::Outgoing { id, outcome } => f
                .debug_struct("Outgoing")
                .field("id", id)
                .field("outcome", outcome)
                .finish(),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum WorkerError {
    Credential {
        key: CredentialKey,
        error: CredentialError,
    },
    Configuration,
    Unavailable,
    Paused,
    Full,
    Stopped,
}

impl fmt::Display for WorkerError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Credential { key, error } => write!(f, "{}: {error}", key.as_str()),
            Self::Configuration => f.write_str("invalid worker configuration"),
            Self::Unavailable => f.write_str("provider worker unavailable"),
            Self::Paused => f.write_str("provider worker paused"),
            Self::Full => f.write_str("provider worker queue full"),
            Self::Stopped => f.write_str("provider worker stopped"),
        }
    }
}

impl std::error::Error for WorkerError {}

#[derive(Clone, Copy)]
struct Control {
    paused: bool,
    stopped: bool,
    pause_epoch: u64,
    /// Advances when the approval a job was queued under ends; a Pause alone does not advance it.
    approval_epoch: u64,
}

struct AcceptedJob {
    pause_requests: Option<Arc<AtomicU64>>,
    send_started: Option<oneshot::Sender<()>>,
    while_paused: bool,
    /// Approval-scoped feedback to the controller: it survives a Pause and is not interrupted by one.
    feedback: bool,
    job: OutgoingJob,
    permit: OwnedSemaphorePermit,
    pause_epoch: u64,
    approval_epoch: u64,
}

struct EventEnvelope {
    event: WorkerEvent,
    _permit: OwnedSemaphorePermit,
    pause_epoch: Option<u64>,
}

#[derive(Debug)]
pub struct ShutdownReport {
    pub events: Vec<WorkerEvent>,
    pub worker_panicked: bool,
}

pub struct ProviderWorker {
    service: Service,
    control: watch::Sender<Control>,
    jobs: mpsc::Sender<AcceptedJob>,
    acknowledgements: mpsc::Sender<u64>,
    events: mpsc::Receiver<EventEnvelope>,
    status: watch::Receiver<ServiceStatus>,
    capacity: Arc<Semaphore>,
    thread: Option<thread::JoinHandle<()>>,
}

impl ProviderWorker {
    pub fn start(
        service: Service,
        credentials: &impl CredentialStore,
        attachment_started_unix: i64,
    ) -> Result<Self, WorkerError> {
        let load = |key| {
            credentials
                .load(key)
                .map_err(|error| WorkerError::Credential { key, error })
        };
        let client = match service {
            Service::Discord => ProviderClient::Discord(
                Discord::new(load(CredentialKey::DiscordBot)?)
                    .map_err(|_| WorkerError::Configuration)?,
            ),
            Service::Slack => ProviderClient::Slack(
                Slack::new(
                    load(CredentialKey::SlackApp)?,
                    load(CredentialKey::SlackBot)?,
                )
                .map_err(|_| WorkerError::Configuration)?,
            ),
            Service::Telegram => ProviderClient::Telegram(
                Telegram::new(load(CredentialKey::TelegramBot)?, attachment_started_unix)
                    .map_err(|_| WorkerError::Configuration)?,
            ),
        };
        Self::start_client(client)
    }

    pub fn start_client(client: ProviderClient) -> Result<Self, WorkerError> {
        let service = client.service();
        let (control, control_rx) = watch::channel(Control {
            paused: true,
            stopped: false,
            pause_epoch: 0,
            approval_epoch: 0,
        });
        let (jobs, jobs_rx) = mpsc::channel(MAX_OUTSTANDING_JOBS);
        let (acknowledgements, ack_rx) = mpsc::channel(1);
        let (events_tx, events) = mpsc::channel(MAX_OUTSTANDING_JOBS + 1);
        let (status_tx, status) = watch::channel(ServiceStatus::Connecting);
        let capacity = Arc::new(Semaphore::new(MAX_OUTSTANDING_JOBS));
        let runtime = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .map_err(|_| WorkerError::Unavailable)?;
        let thread = thread::Builder::new()
            .name(format!("betterchat-{service}"))
            .spawn(move || {
                runtime.block_on(run_worker(
                    client, control_rx, jobs_rx, ack_rx, events_tx, status_tx,
                ))
            })
            .map_err(|_| WorkerError::Unavailable)?;
        Ok(Self {
            service,
            control,
            jobs,
            acknowledgements,
            events,
            status,
            capacity,
            thread: Some(thread),
        })
    }

    pub fn service(&self) -> Service {
        self.service
    }

    pub fn status(&self) -> ServiceStatus {
        self.status.borrow().clone()
    }

    /// Pause and invalidate every queued job, including approval-scoped feedback.
    pub fn set_paused(&self, paused: bool) -> Result<(), WorkerError> {
        self.set_paused_keeping(paused, false)
    }

    /// Pause and invalidate queued jobs except approval-scoped feedback, which a Pause alone
    /// does not cancel.
    pub fn pause_keeping_feedback(&self) -> Result<(), WorkerError> {
        self.set_paused_keeping(true, true)
    }

    fn set_paused_keeping(&self, paused: bool, keep_feedback: bool) -> Result<(), WorkerError> {
        if self.control.borrow().stopped || self.jobs.is_closed() {
            return Err(WorkerError::Stopped);
        }
        self.control.send_if_modified(|state| {
            let changed = state.paused != paused;
            if paused {
                match state.pause_epoch.checked_add(1) {
                    Some(epoch) => state.pause_epoch = epoch,
                    None => state.stopped = true,
                }
                if !keep_feedback {
                    match state.approval_epoch.checked_add(1) {
                        Some(epoch) => state.approval_epoch = epoch,
                        None => state.stopped = true,
                    }
                }
            }
            state.paused = paused;
            changed || paused
        });
        Ok(())
    }

    pub fn try_submit(&self, job: OutgoingJob) -> Result<(), WorkerError> {
        self.submit(job, false, None, None)
    }
    pub(crate) fn submit(
        &self,
        job: OutgoingJob,
        while_paused: bool,
        pause_requests: Option<Arc<AtomicU64>>,
        send_started: Option<oneshot::Sender<()>>,
    ) -> Result<(), WorkerError> {
        if job.id.is_empty()
            || job.id.len() > MAX_ID_BYTES
            || job.expected_installation.is_empty()
            || job.expected_installation.len() > MAX_ID_BYTES
            || job.expires_unix <= 0
            || job.message.conversation.is_empty()
            || job.message.conversation.len() > MAX_ID_BYTES
            || job.message.idempotency_key.is_empty()
            || job.message.idempotency_key.len() > MAX_ID_BYTES
            || job.message.text.is_empty()
            || job.message.text.len() > MAX_MESSAGE_BYTES
        {
            return Err(WorkerError::Configuration);
        }
        let state = *self.control.borrow();
        if state.stopped || self.jobs.is_closed() {
            return Err(WorkerError::Stopped);
        }
        if (state.paused && !while_paused)
            || pause_requests
                .as_ref()
                .is_some_and(|p| p.load(Ordering::Acquire) != 0)
        {
            return Err(WorkerError::Paused);
        }
        let feedback = while_paused && pause_requests.is_none();
        let permit = self
            .capacity
            .clone()
            .try_acquire_owned()
            .map_err(|_| WorkerError::Full)?;
        self.jobs
            .try_send(AcceptedJob {
                pause_requests,
                send_started,
                while_paused,
                feedback,
                job,
                permit,
                pause_epoch: state.pause_epoch,
                approval_epoch: state.approval_epoch,
            })
            .map_err(|error| match error {
                mpsc::error::TrySendError::Full(_) => WorkerError::Full,
                mpsc::error::TrySendError::Closed(_) => WorkerError::Stopped,
            })
    }

    /// Release the outstanding provider receipt after processing or declining the event.
    pub fn acknowledge(&self, receipt_id: u64) -> Result<(), WorkerError> {
        self.acknowledgements
            .try_send(receipt_id)
            .map_err(|error| match error {
                mpsc::error::TrySendError::Full(_) => WorkerError::Full,
                mpsc::error::TrySendError::Closed(_) => WorkerError::Stopped,
            })
    }

    pub fn try_event(&mut self) -> Option<WorkerEvent> {
        self.events.try_recv().ok().map(|mut envelope| {
            if let WorkerEvent::Incoming { paused, .. } = &mut envelope.event {
                let control = *self.control.borrow();
                *paused |= control.paused
                    || control.stopped
                    || envelope.pause_epoch != Some(control.pause_epoch);
            }
            envelope.event
        })
    }

    pub fn shutdown(mut self) -> ShutdownReport {
        let worker_panicked = self.stop_and_join();
        let mut events = Vec::new();
        while let Some(event) = self.try_event() {
            events.push(event);
        }
        ShutdownReport {
            events,
            worker_panicked,
        }
    }

    fn stop_and_join(&mut self) -> bool {
        self.control.send_modify(|state| {
            state.paused = true;
            state.stopped = true;
        });
        self.thread
            .take()
            .is_some_and(|thread| thread.join().is_err())
    }
}

impl Drop for ProviderWorker {
    fn drop(&mut self) {
        self.stop_and_join();
    }
}

enum Ready {
    Control,
    Acknowledge(Option<u64>),
    Job(Option<AcceptedJob>),
    Incoming(Result<(ReceivedReply, OwnedSemaphorePermit), ProviderError>),
}

async fn run_worker(
    mut client: ProviderClient,
    mut control: watch::Receiver<Control>,
    mut jobs: mpsc::Receiver<AcceptedJob>,
    mut acknowledgements: mpsc::Receiver<u64>,
    events: mpsc::Sender<EventEnvelope>,
    status: watch::Sender<ServiceStatus>,
) {
    let mut failure = None;
    let mut recovery = RecoveryBudget::default();
    let connected = match connect_interruptible(&mut client, &mut control).await {
        Connection::Connected => true,
        Connection::Stopped => false,
        Connection::Failed(error) => {
            match recover(&mut client, &mut control, &status, error, &mut recovery).await {
                Connection::Connected => true,
                Connection::Stopped => false,
                Connection::Failed(error) => {
                    failure = Some(error.to_string());
                    false
                }
            }
        }
    };
    let mut connected_since = tokio::time::Instant::now();
    let installation = client.installation().map(str::to_owned);
    let incoming_capacity = Arc::new(Semaphore::new(1));
    let mut pending_receipt: Option<(u64, Receipt)> = None;
    let mut next_receipt = 1_u64;
    if connected && installation.is_none() {
        failure = Some("provider identity unavailable".into());
    }
    while connected && failure.is_none() {
        let state = *control.borrow_and_update();
        if state.stopped {
            break;
        }
        status.send_replace(ServiceStatus::Connected {
            installation: installation
                .as_ref()
                .expect("connected identity was checked before the loop")
                .clone(),
            paused: state.paused,
        });

        let receive_enabled = pending_receipt.is_none();
        let ready = tokio::select! {
            biased;
            _ = control.changed() => Ready::Control,
            acknowledgement = acknowledgements.recv() => Ready::Acknowledge(acknowledgement),
            job = jobs.recv() => Ready::Job(job),
            incoming = async {
                if receive_enabled {
                    let permit = incoming_capacity.clone().acquire_owned().await
                        .expect("the incoming semaphore is never closed");
                    client.next_reply().await.map(|reply| (reply, permit))
                } else { std::future::pending().await }
            } => Ready::Incoming(incoming),
        };
        match ready {
            Ready::Control => {}
            Ready::Job(None) | Ready::Acknowledge(None) => break,
            Ready::Job(Some(accepted)) => {
                let current = *control.borrow();
                let outcome = if (current.paused && !accepted.while_paused)
                    || accepted
                        .pause_requests
                        .as_ref()
                        .is_some_and(|p| p.load(Ordering::Acquire) != 0)
                    || current.stopped
                    || if accepted.feedback {
                        accepted.approval_epoch != current.approval_epoch
                    } else {
                        accepted.pause_epoch != current.pause_epoch
                    } {
                    SendOutcome::Rejected {
                        category: "paused".into(),
                    }
                } else if client.installation() != Some(accepted.job.expected_installation.as_str())
                {
                    SendOutcome::Rejected {
                        category: "provider installation changed".into(),
                    }
                } else if unix_now().is_none_or(|now| accepted.job.expires_unix <= now) {
                    SendOutcome::Rejected {
                        category: "expired".into(),
                    }
                } else {
                    let interrupted = async {
                        if accepted.feedback {
                            // Only shutdown interrupts feedback; a Pause must not lose it.
                            let _ = control.wait_for(|state| state.stopped).await;
                        } else {
                            let _ = control.changed().await;
                        }
                    };
                    let send = async {
                        // Signal inside the future, so shutdown can still win before its first poll.
                        if let Some(started) = accepted.send_started {
                            let _ = started.send(());
                        }
                        client.send_message(&accepted.job.message).await
                    };
                    tokio::select! {
                        biased;
                        () = interrupted => SendOutcome::OutcomeUnknown,
                        result = send => match result {
                            Ok(posted) => SendOutcome::Posted { message_id: posted.message_id },
                            Err(ProviderError::Ambiguous) => SendOutcome::OutcomeUnknown,
                            Err(error) => SendOutcome::Rejected { category: error.to_string() },
                        }
                    }
                };
                emit(
                    &events,
                    EventEnvelope {
                        event: WorkerEvent::Outgoing {
                            id: accepted.job.id,
                            outcome,
                        },
                        _permit: accepted.permit,
                        pause_epoch: None,
                    },
                );
            }
            Ready::Acknowledge(Some(id)) => {
                if pending_receipt
                    .as_ref()
                    .is_some_and(|(pending, _)| *pending == id)
                {
                    let (_, receipt) = pending_receipt
                        .take()
                        .expect("receipt id matched the pending receipt");
                    let result = tokio::select! {
                        biased;
                        _ = control.changed() => Err(ProviderError::Disconnected),
                        result = client.acknowledge(receipt) => result,
                    };
                    if let Err(error) = result {
                        match recover(&mut client, &mut control, &status, error, &mut recovery)
                            .await
                        {
                            Connection::Connected => {
                                connected_since = tokio::time::Instant::now();
                                if client.installation() != installation.as_deref() {
                                    failure = Some("provider installation changed".into());
                                }
                            }
                            Connection::Stopped => break,
                            Connection::Failed(error) => failure = Some(error.to_string()),
                        }
                    }
                }
            }
            Ready::Incoming(Ok((received, permit))) => {
                recovery = RecoveryBudget::default();
                let Some(following) = next_receipt.checked_add(1) else {
                    failure = Some("receipt counter exhausted".into());
                    continue;
                };
                let id = next_receipt;
                next_receipt = following;
                pending_receipt = Some((id, received.receipt));
                let current = *control.borrow();
                emit(
                    &events,
                    EventEnvelope {
                        event: WorkerEvent::Incoming {
                            receipt_id: id,
                            reply: received.reply,
                            paused: current.paused,
                        },
                        _permit: permit,
                        pause_epoch: Some(current.pause_epoch),
                    },
                );
            }
            Ready::Incoming(Err(error)) => {
                if connected_since.elapsed() >= Duration::from_secs(60) {
                    recovery = RecoveryBudget::default();
                }
                match recover(&mut client, &mut control, &status, error, &mut recovery).await {
                    Connection::Connected => {
                        connected_since = tokio::time::Instant::now();
                        if client.installation() != installation.as_deref() {
                            failure = Some("provider installation changed".into());
                        }
                    }
                    Connection::Stopped => break,
                    Connection::Failed(error) => failure = Some(error.to_string()),
                }
            }
        }
    }
    jobs.close();
    cancel_queued(&mut jobs, &events, "worker stopped");
    client.close();
    status.send_replace(match failure {
        Some(category) => ServiceStatus::Disconnected { category },
        None => ServiceStatus::Stopped,
    });
}

#[derive(Default)]
struct RecoveryBudget {
    attempts: u32,
    waited_seconds: u64,
}

enum Connection {
    Connected,
    Stopped,
    Failed(ProviderError),
}

async fn connect_interruptible(
    client: &mut ProviderClient,
    control: &mut watch::Receiver<Control>,
) -> Connection {
    if control.borrow().stopped {
        return Connection::Stopped;
    }
    let connecting = client.connect();
    tokio::pin!(connecting);
    loop {
        tokio::select! {
            biased;
            changed = control.changed() => {
                if changed.is_err() || control.borrow().stopped { return Connection::Stopped; }
            }
            result = &mut connecting => return match result {
                Ok(()) => Connection::Connected,
                Err(error) => Connection::Failed(error),
            },
        }
    }
}

async fn recover(
    client: &mut ProviderClient,
    control: &mut watch::Receiver<Control>,
    status: &watch::Sender<ServiceStatus>,
    mut error: ProviderError,
    budget: &mut RecoveryBudget,
) -> Connection {
    loop {
        if control.borrow().stopped {
            return Connection::Stopped;
        }
        if !matches!(
            error,
            ProviderError::Unavailable
                | ProviderError::Disconnected
                | ProviderError::RateLimited { .. }
        ) || budget.attempts >= MAX_RECONNECT_ATTEMPTS
        {
            return Connection::Failed(error);
        }
        let exponential = 1_u64 << budget.attempts;
        let delay = match error {
            ProviderError::RateLimited {
                retry_after: Some(seconds),
            } => seconds.max(exponential),
            _ => exponential,
        };
        if delay > MAX_RECONNECT_WAIT_SECONDS.saturating_sub(budget.waited_seconds) {
            return Connection::Failed(error);
        }
        budget.attempts += 1;
        budget.waited_seconds += delay;
        status.send_replace(ServiceStatus::Reconnecting {
            attempt: budget.attempts,
            delay_seconds: delay,
            category: error.to_string(),
        });
        client.close();
        let waiting = tokio::time::sleep(Duration::from_secs(delay));
        tokio::pin!(waiting);
        loop {
            tokio::select! {
                biased;
                changed = control.changed() => {
                    if changed.is_err() || control.borrow().stopped { return Connection::Stopped; }
                }
                _ = &mut waiting => break,
            }
        }
        match connect_interruptible(client, control).await {
            Connection::Connected => return Connection::Connected,
            Connection::Stopped => return Connection::Stopped,
            Connection::Failed(failed) => error = failed,
        }
    }
}

fn unix_now() -> Option<i64> {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .ok()?
        .as_secs()
        .try_into()
        .ok()
}

fn cancel_queued(
    jobs: &mut mpsc::Receiver<AcceptedJob>,
    events: &mpsc::Sender<EventEnvelope>,
    category: &str,
) {
    while let Ok(accepted) = jobs.try_recv() {
        emit(
            events,
            EventEnvelope {
                event: WorkerEvent::Outgoing {
                    id: accepted.job.id,
                    outcome: SendOutcome::Rejected {
                        category: category.into(),
                    },
                },
                _permit: accepted.permit,
                pause_epoch: None,
            },
        );
    }
}

fn emit(events: &mpsc::Sender<EventEnvelope>, envelope: EventEnvelope) {
    // Each event retains one of 64 send permits or the single incoming permit.
    // The channel has 65 slots, so it cannot fill before its permits run out.
    if let Err(error) = events.try_send(envelope) {
        assert!(
            !matches!(error, mpsc::error::TrySendError::Full(_)),
            "event permits bound the channel"
        );
    }
}
