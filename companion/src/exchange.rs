//! The exchange can supply data, never a filename or a private destination.
use crate::wire::{self, Frame};
#[cfg(target_os = "linux")]
use std::fs::File;
use std::fs::{self, OpenOptions};
use std::io::{self, Read, Write};
use std::path::{Path, PathBuf};

pub(crate) struct Exchange {
    directory: PathBuf,
    #[cfg(target_os = "linux")]
    _handle: File,
}

impl Exchange {
    pub(crate) fn open(directory: &Path) -> io::Result<Self> {
        let directory = fs::canonicalize(directory)?;
        if !directory.is_dir() {
            return Err(io::Error::other("exchange is not a directory"));
        }
        #[cfg(target_os = "linux")]
        {
            use std::os::fd::AsRawFd;
            let handle = File::open(directory)?;
            Ok(Self {
                directory: format!("/proc/self/fd/{}", handle.as_raw_fd()).into(),
                _handle: handle,
            })
        }
        #[cfg(not(target_os = "linux"))]
        Ok(Self { directory })
    }

    pub(crate) fn read(&self, name: &'static str) -> Result<Option<Frame>, &'static str> {
        let path = self.directory.join(name);
        let mut options = OpenOptions::new();
        options.read(true);
        #[cfg(unix)]
        {
            use std::os::unix::fs::OpenOptionsExt;
            options.custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK);
        }
        #[cfg(windows)]
        {
            use std::os::windows::fs::OpenOptionsExt;
            options.custom_flags(0x00200000); // FILE_FLAG_OPEN_REPARSE_POINT
        }
        let file = match options.open(path) {
            Err(e) if e.kind() == io::ErrorKind::NotFound => return Ok(None),
            value => value.map_err(|_| "exchange_read")?,
        };
        let metadata = file.metadata().map_err(|_| "exchange_read")?;
        if !metadata.is_file() || metadata.len() > wire::MAX_FRAME_BYTES as u64 {
            return Err("invalid_file");
        }
        let mut bytes = Vec::with_capacity(metadata.len() as usize);
        file.take(wire::MAX_FRAME_BYTES as u64 + 1)
            .read_to_end(&mut bytes)
            .map_err(|_| "exchange_read")?;
        wire::decode(&bytes).map(Some).map_err(|e| e.code())
    }

    pub(crate) fn publish(&self, frame: &Frame) -> Result<(), &'static str> {
        let bytes = wire::encode(frame).map_err(|e| e.code())?;
        if bytes.len() > 16 * 1024 {
            return Err("snapshot_limit");
        }
        let mut tmp =
            tempfile::NamedTempFile::new_in(&self.directory).map_err(|_| "exchange_write")?;
        tmp.write_all(&bytes).map_err(|_| "exchange_write")?;
        tmp.persist(self.directory.join("inbound.log"))
            .map_err(|_| "exchange_replace")?;
        Ok(())
    }
}

#[cfg(all(test, unix))]
mod tests {
    use super::*;
    #[test]
    fn oversized_snapshot_preserves_the_last_publication() {
        let tmp = tempfile::tempdir().unwrap();
        let exchange = Exchange::open(tmp.path()).unwrap();
        let mut frame = Frame {
            attachment: "game".into(),
            generation: 1,
            first_sequence: 1,
            records: vec![vec!["ok".into()]],
        };
        exchange.publish(&frame).unwrap();
        // Two 8192-byte fields already fill 16 KiB before framing and delimiters.
        frame.records = vec![vec!["x".repeat(8192), "y".repeat(8192)]];
        assert_eq!(exchange.publish(&frame), Err("snapshot_limit"));
        assert_eq!(
            exchange.read("inbound.log").unwrap().unwrap().records[0][0],
            "ok"
        );
    }

    #[test]
    fn untrusted_slot_cannot_redirect_file_io() {
        use std::os::unix::fs::symlink;
        let tmp = tempfile::tempdir().unwrap();
        let dir = tmp.path().join("exchange");
        fs::create_dir(&dir).unwrap();
        let victim = tmp.path().join("private");
        fs::write(&victim, b"sentinel").unwrap();
        symlink(&victim, dir.join("outbox-0.log")).unwrap();
        symlink(&victim, dir.join("inbound.log")).unwrap();
        let x = Exchange::open(&dir).unwrap();
        assert_eq!(x.read("outbox-0.log"), Err("exchange_read"));
        x.publish(&Frame {
            attachment: "a".into(),
            generation: 1,
            first_sequence: 0,
            records: vec![],
        })
        .unwrap();
        assert_eq!(fs::read(&victim).unwrap(), b"sentinel");
        assert!(x.read("inbound.log").unwrap().is_some());
    }
}
