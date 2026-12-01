use std::{
    sync::{
        Arc, Mutex,
        atomic::{AtomicBool, AtomicI64, AtomicUsize, Ordering},
    },
    time::{Duration, SystemTime, UNIX_EPOCH},
};

use betterchat_companion::{
    credentials::Secret,
    providers::{OutgoingMessage, ProviderClient, Telegram},
    service::{
        MAX_OUTSTANDING_JOBS, OutgoingJob, ProviderWorker, SendOutcome, ServiceStatus, WorkerError,
        WorkerEvent,
    },
};
use serde_json::{Value, json};
use tokio::{
    io::{AsyncReadExt, AsyncWriteExt},
    net::{TcpListener, TcpStream},
    sync::{Semaphore, oneshot},
    task::JoinSet,
};

struct Fixture {
    base: String,
    stop: oneshot::Sender<()>,
    task: tokio::task::JoinHandle<()>,
    shared: Arc<Shared>,
}

struct Shared {
    installation: AtomicI64,
    incoming: AtomicBool,
    hold_sends: bool,
    block_connect: bool,
    connect_started: Semaphore,
    connect_gate: Semaphore,
    send_started: Semaphore,
    send_count: AtomicUsize,
    bodies: Mutex<Vec<Value>>,
    receive_failures: AtomicUsize,
    change_installation_on_failure: AtomicI64,
    connect_count: AtomicUsize,
    receive_error_status: AtomicUsize,
    retry_after: AtomicUsize,
}

impl Fixture {
    async fn start(incoming: bool, hold_sends: bool, block_connect: bool) -> Self {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let base = format!("http://{}/", listener.local_addr().unwrap());
        let (stop, mut stopped) = oneshot::channel();
        let shared = Arc::new(Shared {
            installation: AtomicI64::new(800),
            incoming: AtomicBool::new(incoming),
            hold_sends,
            block_connect,
            connect_started: Semaphore::new(0),
            connect_gate: Semaphore::new(0),
            send_started: Semaphore::new(0),
            send_count: AtomicUsize::new(0),
            bodies: Mutex::new(Vec::new()),
            receive_failures: AtomicUsize::new(0),
            change_installation_on_failure: AtomicI64::new(0),
            connect_count: AtomicUsize::new(0),
            receive_error_status: AtomicUsize::new(503),
            retry_after: AtomicUsize::new(0),
        });
        let server = shared.clone();
        let task = tokio::spawn(async move {
            let mut requests = JoinSet::new();
            loop {
                tokio::select! {
                    _ = &mut stopped => break,
                    accepted = listener.accept(), if requests.len() < 8 => {
                        let (socket, _) = accepted.unwrap();
                        requests.spawn(handle(socket, server.clone()));
                    }
                    joined = requests.join_next(), if !requests.is_empty() => {
                        joined.unwrap().unwrap();
                    }
                }
            }
            requests.abort_all();
            while let Some(joined) = requests.join_next().await {
                if let Err(error) = joined {
                    assert!(error.is_cancelled(), "fixture handler failed: {error}");
                }
            }
        });
        Self {
            base,
            stop,
            task,
            shared,
        }
    }

    fn client(&self) -> Telegram {
        Telegram::for_local_test(Secret::new("test-token".into()), 100, &self.base).unwrap()
    }

    async fn finish(self) {
        self.stop.send(()).unwrap();
        self.task.await.unwrap();
    }
}

async fn handle(mut socket: TcpStream, shared: Arc<Shared>) {
    let mut request = Vec::new();
    let header_end = loop {
        let mut chunk = [0; 1024];
        let count = socket.read(&mut chunk).await.unwrap();
        if count == 0 {
            return;
        }
        request.extend_from_slice(&chunk[..count]);
        assert!(request.len() < 128 * 1024);
        if let Some(end) = request.windows(4).position(|window| window == b"\r\n\r\n") {
            break end + 4;
        }
    };
    let header = String::from_utf8(request[..header_end].to_vec()).unwrap();
    let mut line = header.lines().next().unwrap().split_whitespace();
    assert_eq!(line.next(), Some("POST"));
    let path = line.next().unwrap();
    let length: usize = header
        .lines()
        .find_map(|line| {
            let (key, value) = line.split_once(':')?;
            key.eq_ignore_ascii_case("content-length")
                .then(|| value.trim().parse().unwrap())
        })
        .unwrap_or(0);
    assert!(length < 64 * 1024);
    while request.len() < header_end + length {
        let mut chunk = [0; 1024];
        let count = socket.read(&mut chunk).await.unwrap();
        if count == 0 {
            return;
        }
        request.extend_from_slice(&chunk[..count]);
    }
    let mut status = 200;
    let response = match path {
        "/bottest-token/getMe" => {
            shared.connect_count.fetch_add(1, Ordering::SeqCst);
            shared.connect_started.add_permits(1);
            if shared.block_connect {
                shared.connect_gate.acquire().await.unwrap().forget();
            }
            json!({"ok":true,"result":{"id":shared.installation.load(Ordering::SeqCst),"is_bot":true}})
        }
        "/bottest-token/getWebhookInfo" => json!({"ok":true,"result":{"url":""}}),
        "/bottest-token/getUpdates" if take_failure(&shared.receive_failures) => {
            status = shared.receive_error_status.load(Ordering::SeqCst);
            let installation = shared.change_installation_on_failure.load(Ordering::SeqCst);
            if installation != 0 {
                shared.installation.store(installation, Ordering::SeqCst);
            }
            json!({"ok":false,"error_code":status})
        }
        "/bottest-token/getUpdates" if shared.incoming.swap(false, Ordering::SeqCst) => json!({
            "ok":true,"result":[{"update_id":70,"message":{"message_id":71,"date":100,
                "from":{"id":901,"is_bot":false},"chat":{"id":42},"text":"controller reply",
                "reply_to_message":{"message_id":51,"chat":{"id":42}}}}]
        }),
        "/bottest-token/getUpdates" => std::future::pending().await,
        "/bottest-token/sendMessage" => {
            let body: Value =
                serde_json::from_slice(&request[header_end..header_end + length]).unwrap();
            shared.bodies.lock().unwrap().push(body);
            shared.send_count.fetch_add(1, Ordering::SeqCst);
            shared.send_started.add_permits(1);
            if shared.hold_sends {
                std::future::pending::<()>().await;
            }
            json!({"ok":true,"result":{"message_id":51,"chat":{"id":42}}})
        }
        other => panic!("unexpected request: {other}"),
    };
    let body = response.to_string();
    let retry_after = shared.retry_after.load(Ordering::SeqCst);
    let extra_header = if retry_after == 0 {
        String::new()
    } else {
        format!("Retry-After: {retry_after}\r\n")
    };
    let response = format!(
        "HTTP/1.1 {status} fixture\r\n{extra_header}Content-Type: application/json\r\nConnection: close\r\nContent-Length: {}\r\n\r\n{body}",
        body.len()
    );
    let _ = socket.write_all(response.as_bytes()).await;
}

fn take_failure(remaining: &AtomicUsize) -> bool {
    let mut current = remaining.load(Ordering::SeqCst);
    while current != 0 {
        match remaining.compare_exchange(current, current - 1, Ordering::SeqCst, Ordering::SeqCst) {
            Ok(_) => return true,
            Err(actual) => current = actual,
        }
    }
    false
}

fn job(id: &str) -> OutgoingJob {
    OutgoingJob {
        id: id.into(),
        expected_installation: "800".into(),
        expires_unix: SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_secs() as i64
            + 120,
        message: OutgoingMessage {
            conversation: "42".into(),
            text: "test message".into(),
            idempotency_key: id.into(),
        },
    }
}

async fn event(worker: &mut ProviderWorker) -> WorkerEvent {
    tokio::time::timeout(Duration::from_secs(5), async {
        loop {
            if let Some(event) = worker.try_event() {
                return event;
            }
            tokio::time::sleep(Duration::from_millis(1)).await;
        }
    })
    .await
    .expect("worker event deadline")
}

async fn connected(worker: &ProviderWorker) {
    tokio::time::timeout(Duration::from_secs(5), async {
        loop {
            if matches!(worker.status(), ServiceStatus::Connected { .. }) {
                return;
            }
            tokio::time::sleep(Duration::from_millis(1)).await;
        }
    })
    .await
    .expect("provider connect deadline");
}

async fn reconnecting(worker: &ProviderWorker) {
    tokio::time::timeout(Duration::from_secs(5), async {
        loop {
            if matches!(worker.status(), ServiceStatus::Reconnecting { .. }) {
                return;
            }
            tokio::time::sleep(Duration::from_millis(1)).await;
        }
    })
    .await
    .expect("provider reconnect deadline");
}

#[tokio::test(flavor = "current_thread")]
async fn paused_setup_receives_rejectable_actions_then_explicit_resume_posts() {
    let fixture = Fixture::start(true, false, false).await;
    let mut worker =
        ProviderWorker::start_client(ProviderClient::Telegram(fixture.client())).unwrap();
    assert_eq!(
        worker.try_submit(job("before-resume")),
        Err(WorkerError::Paused)
    );
    connected(&worker).await;
    let receipt_id = match event(&mut worker).await {
        WorkerEvent::Incoming {
            receipt_id,
            reply,
            paused,
        } => {
            assert!(paused);
            assert_eq!(reply.controller, "901");
            assert_eq!(reply.reply_to, "51");
            receipt_id
        }
        other => panic!("unexpected event: {other:?}"),
    };
    worker.acknowledge(receipt_id).unwrap();
    worker.set_paused(false).unwrap();
    worker.try_submit(job("test-request")).unwrap();
    assert!(matches!(event(&mut worker).await,
        WorkerEvent::Outgoing { id, outcome: SendOutcome::Posted { message_id } }
        if id == "test-request" && message_id == "51"));
    assert_eq!(
        fixture.shared.bodies.lock().unwrap().as_slice(),
        &[json!({
            "chat_id":"42","text":"test message","link_preview_options":{"is_disabled":true}
        })]
    );
    worker.set_paused(true).unwrap();
    assert_eq!(
        worker.try_submit(job("after-pause")),
        Err(WorkerError::Paused)
    );
    let report = worker.shutdown();
    assert!(!report.worker_panicked);
    assert!(report.events.is_empty());
    fixture.finish().await;
}

#[tokio::test(flavor = "current_thread")]
async fn pause_during_send_reports_unknown_and_never_retries() {
    let fixture = Fixture::start(false, true, false).await;
    let mut worker =
        ProviderWorker::start_client(ProviderClient::Telegram(fixture.client())).unwrap();
    connected(&worker).await;
    worker.set_paused(false).unwrap();
    worker.try_submit(job("uncertain-request")).unwrap();
    tokio::time::timeout(
        Duration::from_secs(5),
        fixture.shared.send_started.acquire(),
    )
    .await
    .unwrap()
    .unwrap()
    .forget();
    worker.set_paused(true).unwrap();
    assert!(
        matches!(event(&mut worker).await, WorkerEvent::Outgoing { id, outcome: SendOutcome::OutcomeUnknown } if id == "uncertain-request")
    );
    worker.set_paused(false).unwrap();
    let report = worker.shutdown();
    assert!(!report.worker_panicked);
    assert!(report.events.is_empty());
    assert_eq!(fixture.shared.send_count.load(Ordering::SeqCst), 1);
    fixture.finish().await;
}

#[tokio::test(flavor = "current_thread")]
async fn coalesced_pause_resume_cancels_all_accepted_jobs_and_preserves_capacity() {
    let fixture = Fixture::start(false, false, true).await;
    let mut worker =
        ProviderWorker::start_client(ProviderClient::Telegram(fixture.client())).unwrap();
    tokio::time::timeout(
        Duration::from_secs(5),
        fixture.shared.connect_started.acquire(),
    )
    .await
    .unwrap()
    .unwrap()
    .forget();
    worker.set_paused(false).unwrap();
    for index in 0..MAX_OUTSTANDING_JOBS {
        worker.try_submit(job(&format!("queued-{index}"))).unwrap();
    }
    assert_eq!(
        worker.try_submit(job("over-capacity")),
        Err(WorkerError::Full)
    );
    worker.set_paused(true).unwrap();
    worker.set_paused(false).unwrap();
    fixture.shared.connect_gate.add_permits(4);
    for _ in 0..MAX_OUTSTANDING_JOBS {
        assert!(
            matches!(event(&mut worker).await, WorkerEvent::Outgoing { outcome: SendOutcome::Rejected { category }, .. } if category == "paused")
        );
    }
    assert_eq!(fixture.shared.send_count.load(Ordering::SeqCst), 0);
    worker.try_submit(job("fresh-after-resume")).unwrap();
    assert!(matches!(
        event(&mut worker).await,
        WorkerEvent::Outgoing {
            outcome: SendOutcome::Posted { .. },
            ..
        }
    ));
    assert!(!worker.shutdown().worker_panicked);
    fixture.finish().await;
}

#[tokio::test(flavor = "current_thread")]
async fn verified_installation_is_checked_for_every_job() {
    let fixture = Fixture::start(false, false, false).await;
    let mut worker =
        ProviderWorker::start_client(ProviderClient::Telegram(fixture.client())).unwrap();
    connected(&worker).await;
    worker.set_paused(false).unwrap();
    let mut stale = job("wrong-installation");
    stale.expected_installation = "799".into();
    worker.try_submit(stale).unwrap();
    assert!(
        matches!(event(&mut worker).await, WorkerEvent::Outgoing { outcome: SendOutcome::Rejected { category }, .. } if category == "provider installation changed")
    );
    assert_eq!(fixture.shared.send_count.load(Ordering::SeqCst), 0);
    assert!(!worker.shutdown().worker_panicked);
    fixture.finish().await;
}

#[tokio::test(flavor = "current_thread")]
async fn changed_installation_on_reconnect_never_receives_queued_work() {
    let fixture = Fixture::start(false, false, false).await;
    let mut client = fixture.client();
    client.connect().await.unwrap();
    client.close();
    fixture.shared.installation.store(801, Ordering::SeqCst);
    let mut worker = ProviderWorker::start_client(ProviderClient::Telegram(client)).unwrap();
    worker.set_paused(false).unwrap();
    worker.try_submit(job("old-installation")).unwrap();
    assert!(matches!(
        event(&mut worker).await,
        WorkerEvent::Outgoing {
            outcome: SendOutcome::Rejected { .. },
            ..
        }
    ));
    assert!(
        matches!(worker.status(), ServiceStatus::Disconnected { category } if category == "provider authentication failed")
    );
    assert_eq!(fixture.shared.send_count.load(Ordering::SeqCst), 0);
    assert!(!worker.shutdown().worker_panicked);
    fixture.finish().await;
}

#[tokio::test(flavor = "current_thread")]
async fn transient_receive_failure_reconnects_with_same_identity() {
    let fixture = Fixture::start(true, false, false).await;
    fixture.shared.receive_failures.store(1, Ordering::SeqCst);
    let mut worker =
        ProviderWorker::start_client(ProviderClient::Telegram(fixture.client())).unwrap();
    reconnecting(&worker).await;
    assert!(
        matches!(event(&mut worker).await, WorkerEvent::Incoming { reply, paused: true, .. } if reply.installation == "800")
    );
    assert_eq!(fixture.shared.connect_count.load(Ordering::SeqCst), 2);
    assert_eq!(fixture.shared.send_count.load(Ordering::SeqCst), 0);
    assert!(!worker.shutdown().worker_panicked);
    fixture.finish().await;
}

#[tokio::test(flavor = "current_thread")]
async fn identity_change_during_receive_recovery_rejects_waiting_jobs() {
    let fixture = Fixture::start(false, false, false).await;
    fixture.shared.receive_failures.store(1, Ordering::SeqCst);
    fixture
        .shared
        .change_installation_on_failure
        .store(801, Ordering::SeqCst);
    let mut worker =
        ProviderWorker::start_client(ProviderClient::Telegram(fixture.client())).unwrap();
    reconnecting(&worker).await;
    worker.set_paused(false).unwrap();
    worker.try_submit(job("waiting-for-reconnect")).unwrap();
    assert!(matches!(
        event(&mut worker).await,
        WorkerEvent::Outgoing {
            outcome: SendOutcome::Rejected { .. },
            ..
        }
    ));
    assert!(
        matches!(worker.status(), ServiceStatus::Disconnected { category } if category == "provider authentication failed")
    );
    assert_eq!(fixture.shared.send_count.load(Ordering::SeqCst), 0);
    assert!(!worker.shutdown().worker_panicked);
    fixture.finish().await;
}

#[tokio::test(flavor = "current_thread")]
async fn server_retry_after_beyond_recovery_budget_stays_disconnected() {
    let fixture = Fixture::start(false, false, false).await;
    fixture.shared.receive_failures.store(1, Ordering::SeqCst);
    fixture
        .shared
        .receive_error_status
        .store(429, Ordering::SeqCst);
    fixture.shared.retry_after.store(61, Ordering::SeqCst);
    let worker = ProviderWorker::start_client(ProviderClient::Telegram(fixture.client())).unwrap();
    tokio::time::timeout(Duration::from_secs(5), async {
        loop {
            if let ServiceStatus::Disconnected { category } = worker.status() {
                assert_eq!(category, "provider rate limited the operation");
                break;
            }
            tokio::time::sleep(Duration::from_millis(1)).await;
        }
    })
    .await
    .unwrap();
    assert_eq!(fixture.shared.connect_count.load(Ordering::SeqCst), 1);
    assert!(!worker.shutdown().worker_panicked);
    fixture.finish().await;
}

#[tokio::test(flavor = "current_thread")]
async fn expired_job_is_rejected_at_the_dispatch_boundary() {
    let fixture = Fixture::start(false, false, false).await;
    let mut worker =
        ProviderWorker::start_client(ProviderClient::Telegram(fixture.client())).unwrap();
    connected(&worker).await;
    worker.set_paused(false).unwrap();
    let mut expired = job("expired-request");
    expired.expires_unix = 1;
    worker.try_submit(expired).unwrap();
    assert!(
        matches!(event(&mut worker).await, WorkerEvent::Outgoing { outcome: SendOutcome::Rejected { category }, .. } if category == "expired")
    );
    assert_eq!(fixture.shared.send_count.load(Ordering::SeqCst), 0);
    assert!(!worker.shutdown().worker_panicked);
    fixture.finish().await;
}

#[tokio::test(flavor = "current_thread")]
async fn shutdown_interrupts_receive_backoff_and_joins_the_worker() {
    let fixture = Fixture::start(false, false, false).await;
    fixture.shared.receive_failures.store(1, Ordering::SeqCst);
    let worker = ProviderWorker::start_client(ProviderClient::Telegram(fixture.client())).unwrap();
    reconnecting(&worker).await;
    let (completed, completion) = std::sync::mpsc::channel();
    let shutting_down = std::thread::spawn(move || {
        let report = worker.shutdown();
        completed.send(report).unwrap();
    });
    let report = completion.recv_timeout(Duration::from_millis(500));
    shutting_down.join().unwrap();
    assert!(
        !report
            .expect("shutdown must wake the one-second backoff")
            .worker_panicked
    );
    assert_eq!(fixture.shared.connect_count.load(Ordering::SeqCst), 1);
    fixture.finish().await;
}
