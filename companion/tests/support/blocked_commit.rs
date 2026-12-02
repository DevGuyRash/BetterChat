use rusqlite::{Connection, ErrorCode};
use std::{
    path::Path,
    thread,
    time::{Duration, Instant},
};

/// Hold a shared read lock until the writer requests an exclusive commit lock.
/// In DELETE journal mode that pending lock prevents new readers from entering.
pub(crate) fn while_commit_is_blocked(
    path: &Path,
    start_write: impl FnOnce() + Send,
    during_commit: impl FnOnce(),
) {
    let reader = Connection::open(path).unwrap();
    reader
        .execute_batch("BEGIN; SELECT value FROM meta")
        .unwrap();
    let probe = Connection::open(path).unwrap();
    probe.busy_timeout(Duration::ZERO).unwrap();
    thread::scope(|scope| {
        scope.spawn(start_write);
        let deadline = Instant::now() + Duration::from_secs(4);
        loop {
            match probe.execute_batch("SELECT value FROM meta") {
                Err(e) if e.sqlite_error_code() == Some(ErrorCode::DatabaseBusy) => break,
                result => result.unwrap(),
            }
            assert!(Instant::now() < deadline, "writer did not reach commit");
            thread::sleep(Duration::from_millis(2));
        }
        during_commit();
        reader.execute_batch("ROLLBACK").unwrap();
    });
}
