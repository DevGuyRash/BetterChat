//! Run the in-game scenarios and capture frames on the private client display.
use serde_json::Value;
use std::{
    collections::HashSet,
    error::Error,
    fs::{self, File},
    io::{BufRead, BufReader, Read, Seek, SeekFrom},
    path::Path,
    process::Command,
    thread,
    time::{Duration, SystemTime, UNIX_EPOCH},
};

type Result<T> = std::result::Result<T, Box<dyn Error>>;
const SCENES: [&str; 3] = ["composer", "stream-menu", "recipient-picker"];

fn capture(dir: &Path, display: &str, scene: &str) -> Result<()> {
    let number = display
        .strip_prefix(':')
        .ok_or("expected a local X display")?;
    number.parse::<u32>()?;
    let image = dir.join(format!("{scene}.png"));
    let status = Command::new("timeout")
        .args(["15", "import", "-display", display, "-window", "root"])
        .arg(&image)
        .status()?;
    if !status.success() || fs::metadata(image)?.len() == 0 {
        return Err(format!("capture of {scene} on {display} failed: {status}").into());
    }
    Ok(())
}

#[derive(Default)]
struct Screens {
    offset: u64,
    display: String,
    saved: HashSet<String>,
}

impl Screens {
    fn poll(&mut self, dir: &Path) -> Result<()> {
        let mut log = match File::open(dir.join("events.jsonl")) {
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(()),
            result => result?,
        };
        log.seek(SeekFrom::Start(self.offset))?;
        let mut bytes = Vec::new();
        log.read_to_end(&mut bytes)?;
        for line in bytes.split_inclusive(|&b| b == b'\n') {
            if !line.ends_with(b"\n") {
                break;
            }
            self.offset += line.len() as u64;
            let event: Value = serde_json::from_slice(line)?;
            if event["kind"] == "spawn" && event["source"] == "lab" && event["what"] == "display0" {
                self.display = event["display"]
                    .as_str()
                    .ok_or("missing spawn display")?
                    .into();
            }
            if event["kind"] == "bc-shot-ready" && event["source"] == "client0" {
                let scene = event["scene"].as_str().ok_or("missing screenshot name")?;
                if !SCENES.contains(&scene) {
                    return Err("unknown screenshot requested".into());
                }
                let result = capture(dir, &self.display, scene);
                let ack = dir.join(format!("client0-cache/Lua/bc-shot-{scene}.txt"));
                let tmp = ack.with_extension("tmp");
                fs::write(
                    &tmp,
                    if result.is_ok() {
                        "captured\n"
                    } else {
                        "failed\n"
                    },
                )?;
                fs::rename(tmp, ack)?;
                result?;
                self.saved.insert(scene.into());
            }
        }
        Ok(())
    }
}

fn check_lua(dir: &Path, clients: usize) -> Result<()> {
    let mut count = 0;
    for client in 0..clients {
        for suffix in ["-full.log", ".log"] {
            let path = dir.join(format!("client{client}{suffix}"));
            let log = File::open(&path)?;
            for (index, line) in BufReader::new(log).split(b'\n').enumerate() {
                let bytes = line?;
                let line = String::from_utf8_lossy(&bytes);
                // Vanilla logs this map-data diagnostic at startup even without BetterChat.
                if line.contains("Lua(Vanilla).handleMannequinZone")
                    && line.contains("Mannequin zone missing properties")
                {
                    continue;
                }
                if line.contains("ERROR: Lua")
                    || line.contains("STACK TRACE")
                    || line.contains("LuaException")
                    || line.contains("KahluaException")
                    || line.contains("Object tried to call nil")
                {
                    if count < 12 {
                        eprintln!("{}:{}: {}", path.display(), index + 1, line);
                    }
                    count += 1;
                }
            }
        }
    }
    if count > 0 {
        return Err(format!("{count} Lua error/stack markers in client logs").into());
    }
    Ok(())
}

pub fn run(suite: Option<&str>) -> Result<()> {
    let (suite, clients) = match suite {
        None | Some("player") => ("player", 1),
        Some("peer") => ("peer", 2),
        _ => return Err("usage: cargo xtask lab [player|peer]".into()),
    };
    let now = SystemTime::now().duration_since(UNIX_EPOCH)?.as_millis();
    let dir = Path::new(".lab").join(format!("{suite}-{now}-{}", std::process::id()));
    eprintln!("Evidence: {}", dir.display());
    // By default a held lab slot fails at once (exit 75). LAB_WAIT_MAX=<seconds> queues for the
    // slot instead, since the slot is shared with other sessions and polling for it can starve.
    let wait: Vec<String> = match std::env::var("LAB_WAIT_MAX") {
        Ok(seconds) if seconds.parse::<u32>().is_ok() => vec!["--wait-max".into(), seconds],
        _ => vec!["--no-wait".into()],
    };
    let mut child = Command::new("taskset")
        .args([
            "-c",
            "0,1",
            "stagehand",
            "scenario",
        ])
        .args(&wait)
        .args([
            "--attempts",
            "1",
            "--software-gl",
            "--server-heap",
            "1800",
            "--client-heap",
            "2048",
            "--clients",
            &clients.to_string(),
            "--window",
            "800x600",
            "--server-ini",
            "ChatMessageSlowModeTime=20",
            "--server-ini",
            "ChatMessageCharacterLimit=64",
            "--mod",
            "Contents/mods/BetterChat",
            "--mod",
            "tests/lab/BetterChatLab",
            "--evidence",
        ])
        .arg(&dir)
        .arg(format!("tests/lab/{suite}.toml"))
        .env("LIBGL_ALWAYS_SOFTWARE", "1")
        .env(
            "__EGL_VENDOR_LIBRARY_FILENAMES",
            "/usr/share/glvnd/egl_vendor.d/50_mesa.json",
        )
        .spawn()?;
    let mut screens = Screens::default();
    let mut capture_error = false;
    let status = loop {
        if suite == "player" {
            if let Err(e) = screens.poll(&dir) {
                eprintln!("Screenshot monitor: {e}");
                capture_error = true;
            }
        }
        if let Some(status) = child.try_wait()? {
            break status;
        }
        thread::sleep(Duration::from_millis(150));
    };
    if status.code() == Some(75) {
        std::process::exit(75);
    }
    let logs = check_lua(&dir, clients);
    if let Err(e) = &logs {
        eprintln!("Client log check: {e}");
    }
    if !status.success()
        || logs.is_err()
        || capture_error
        || (suite == "player" && screens.saved.len() != SCENES.len())
    {
        return Err(format!("suite incomplete or failed; inspect {}", dir.display()).into());
    }
    eprintln!(
        "Passed {suite}, including the client Lua log check. Evidence: {}",
        dir.display()
    );
    Ok(())
}
