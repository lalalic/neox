//! Bounded, chronological shell output. Capture helpers outlive the MCP connection.
use std::fs::{File, OpenOptions};
use std::io::{self, Read, Seek, SeekFrom, Write};
use std::os::fd::OwnedFd;
use std::os::unix::{fs::OpenOptionsExt, net::UnixStream, process::CommandExt};
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};

pub const MAX_LOG_BYTES: u64 = 5 * 1024 * 1024;
const KEEP_ON_ROTATION: u64 = MAX_LOG_BYTES / 2;

pub fn sidecar(path: &Path, suffix: &str) -> PathBuf {
    let mut name = path.as_os_str().to_os_string();
    name.push(".");
    name.push(suffix);
    name.into()
}

pub fn was_truncated(path: &str) -> bool {
    sidecar(Path::new(path), "truncated").exists()
}

pub struct LogCapture(Option<Child>);

impl LogCapture {
    pub fn start(path: &Path) -> io::Result<(Stdio, Self)> {
        OpenOptions::new()
            .create_new(true)
            .write(true)
            .mode(0o600)
            .open(path)?;
        let (reader, writer) = UnixStream::pair()?;
        let helper = Command::new(std::env::current_exe()?)
            .arg("--job-log-capture")
            .arg(path)
            .env_clear()
            .process_group(0)
            .stdin(Stdio::from(OwnedFd::from(reader)))
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .spawn()?;
        Ok((Stdio::from(OwnedFd::from(writer)), Self(Some(helper))))
    }

    pub fn finished(&mut self) -> bool {
        if let Some(child) = self.0.as_mut() {
            if matches!(child.try_wait(), Ok(None)) {
                return false;
            }
            self.0 = None;
        }
        true
    }
}

impl Drop for LogCapture {
    fn drop(&mut self) {
        if let Some(mut child) = self.0.take() {
            // A descendant may still be writing. Reap asynchronously, never
            // terminate it merely because the leading shell has exited.
            std::thread::spawn(move || {
                let _ = child.wait();
            });
        }
    }
}

fn mark_truncated(path: &Path) -> io::Result<()> {
    OpenOptions::new()
        .create(true)
        .write(true)
        .truncate(false)
        .mode(0o600)
        .open(sidecar(path, "truncated"))
        .map(|_| ())
}

fn rotate(path: &Path, file: &mut File, size: u64) -> io::Result<File> {
    mark_truncated(path)?;
    let temporary = sidecar(path, "rotating");
    let result = (|| {
        let mut next = OpenOptions::new()
            .create_new(true)
            .read(true)
            .write(true)
            .mode(0o600)
            .open(&temporary)?;
        let keep = size.min(KEEP_ON_ROTATION);
        file.seek(SeekFrom::Start(size - keep))?;
        io::copy(&mut file.take(keep), &mut next)?;
        std::fs::rename(&temporary, path)?;
        Ok(next)
    })();
    if result.is_err() {
        let _ = std::fs::remove_file(temporary);
    }
    result
}

fn pump(path: &Path, mut input: impl Read) {
    let mut file = OpenOptions::new().read(true).write(true).open(path).ok();
    let mut size = 0;
    let mut buffer = [0u8; 64 * 1024];
    loop {
        let count = match input.read(&mut buffer) {
            Ok(0) => break,
            Ok(n) => n,
            Err(e) if e.kind() == io::ErrorKind::Interrupted => continue,
            Err(_) => {
                let _ = mark_truncated(path);
                break;
            }
        };
        let result = (|| -> io::Result<()> {
            let current = file
                .as_mut()
                .ok_or_else(|| io::Error::other("capture unavailable"))?;
            if size + count as u64 > MAX_LOG_BYTES {
                *current = rotate(path, current, size)?;
                size = size.min(KEEP_ON_ROTATION);
            }
            current.write_all(&buffer[..count])?;
            size += count as u64;
            Ok(())
        })();
        if result.is_err() {
            // Continue draining even on I/O failure; do not block or SIGPIPE
            // the user's job, and never revert to unbounded output.
            let _ = mark_truncated(path);
            file = None;
        }
    }
}

pub fn capture(path: &Path) {
    pump(path, io::stdin().lock());
}
