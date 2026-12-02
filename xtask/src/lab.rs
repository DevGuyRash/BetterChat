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
const PLAYER_SCENES: [&str; 3] = ["composer", "stream-menu", "recipient-picker"];
const SCROLL_SCENES: [&str; 6] = [
    "scroll-bar",
    "scroll-ends",
    "scroll-bottom",
    "scroll-top",
    "scroll-tabs-single",
    "scroll-tabs",
];
// Keys the scroll suite may ask the host to press on the private display, as X keysyms.
const SCROLL_KEYS: [&str; 2] = ["Prior", "Next"];

// Move the real pointer on the client's private display and click, or press,
// move and release (a drag). Coordinates must be inside the 800x600 window.
fn pointer(display: &str, action: &str, from: (u32, u32), to: (u32, u32)) -> Result<()> {
    let number = display
        .strip_prefix(':')
        .ok_or("expected a local X display")?;
    number.parse::<u32>()?;
    for (x, y) in [from, to] {
        if x >= 800 || y >= 600 {
            return Err("pointer outside the window".into());
        }
    }
    let xdotool = |args: &[String]| -> Result<()> {
        let status = Command::new("timeout")
            .args(["10", "xdotool"])
            .args(args)
            .env("DISPLAY", display)
            .status()?;
        if status.success() {
            Ok(())
        } else {
            Err(format!("xdotool {} failed: {status}", args.join(" ")).into())
        }
    };
    let go = |x: u32, y: u32| ["mousemove".to_string(), x.to_string(), y.to_string()];
    xdotool(&go(from.0, from.1))?;
    // The lab renders in software at a few frames a second: let several frames draw so the game sees
    // the pointer before the button, and holds of a button or key last longer than a frame.
    thread::sleep(Duration::from_millis(1500));
    match action {
        "click" => {
            xdotool(&["mousedown".into(), "1".into()])?;
            thread::sleep(Duration::from_millis(1000));
            xdotool(&["mouseup".into(), "1".into()])
        }
        "drag" => {
            xdotool(&["mousedown".into(), "1".into()])?;
            thread::sleep(Duration::from_millis(1000));
            xdotool(&go(to.0, (from.1 + to.1) / 2))?;
            thread::sleep(Duration::from_millis(1000));
            xdotool(&go(to.0, to.1))?;
            thread::sleep(Duration::from_millis(1500));
            xdotool(&["mouseup".into(), "1".into()])
        }
        _ => Err("unknown pointer action".into()),
    }
}

// The lab's events carry numbers as floats and booleans as text.
fn number(v: &Value) -> Option<u64> {
    v.as_u64()
        .or_else(|| v.as_f64().map(|f| f as u64))
        .or_else(|| {
            v.as_str()
                .and_then(|t| t.parse::<f64>().ok())
                .map(|f| f as u64)
        })
}

fn flag(v: &Value) -> bool {
    v.as_bool().unwrap_or_else(|| v.as_str() == Some("true"))
}

fn scenes(suite: &str) -> &'static [&'static str] {
    match suite {
        "player" => &PLAYER_SCENES,
        "scroll" => &SCROLL_SCENES,
        _ => &[],
    }
}

// Hold one real key (with Control when asked) on the client's private display.
fn press(display: &str, key: &str, ctrl: bool) -> Result<()> {
    let number = display
        .strip_prefix(':')
        .ok_or("expected a local X display")?;
    number.parse::<u32>()?;
    if !SCROLL_KEYS.contains(&key) {
        return Err(format!("key {key} is not allowed").into());
    }
    let xdotool = |args: &[&str]| -> Result<()> {
        let status = Command::new("timeout")
            .args(["10", "xdotool"])
            .args(args)
            .env("DISPLAY", display)
            .status()?;
        if status.success() {
            Ok(())
        } else {
            Err(format!("xdotool {} failed: {status}", args.join(" ")).into())
        }
    };
    // The game reads key state once a frame (a few a second in this lab), so the key is held across several.
    xdotool(&["mousemove", "400", "300"])?;
    if ctrl {
        xdotool(&["keydown", "Control_L"])?;
    }
    xdotool(&["keydown", key])?;
    thread::sleep(Duration::from_millis(700));
    xdotool(&["keyup", key])?;
    if ctrl {
        xdotool(&["keyup", "Control_L"])?;
    }
    Ok(())
}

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
    scenes: &'static [&'static str],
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
                if !self.scenes.contains(&scene) {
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
            if event["kind"] == "bc-pointer-ready" && event["source"] == "client0" {
                let action = event["action"].as_str().ok_or("missing pointer action")?;
                let n = number(&event["n"]).ok_or("missing pointer sequence")?;
                let at = |k: &str| {
                    number(&event[k])
                        .map(|v| v as u32)
                        .ok_or("missing coordinate")
                };
                let from = (at("x")?, at("y")?);
                let to = (at("x2").unwrap_or(from.0), at("y2").unwrap_or(from.1));
                let result = pointer(&self.display, action, from, to);
                let ack = dir.join(format!("client0-cache/Lua/bc-pointer-{n}.txt"));
                let tmp = ack.with_extension("tmp");
                fs::write(&tmp, if result.is_ok() { "done\n" } else { "failed\n" })?;
                fs::rename(tmp, ack)?;
                result?;
            }
            if event["kind"] == "bc-key-ready" && event["source"] == "client0" {
                let key = event["key"].as_str().ok_or("missing key")?;
                let ctrl = flag(&event["ctrl"]);
                let n = number(&event["n"]).ok_or("missing key sequence")?;
                let result = press(&self.display, key, ctrl);
                let ack = dir.join(format!("client0-cache/Lua/bc-key-{n}.txt"));
                let tmp = ack.with_extension("tmp");
                fs::write(
                    &tmp,
                    if result.is_ok() {
                        "pressed\n"
                    } else {
                        "failed\n"
                    },
                )?;
                fs::rename(tmp, ack)?;
                result?;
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
        Some("scroll") => ("scroll", 1),
        _ => return Err("usage: cargo xtask lab [player|peer|scroll]".into()),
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
        .args(["-c", "0,1", "stagehand", "scenario"])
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
    let mut screens = Screens {
        scenes: scenes(suite),
        ..Screens::default()
    };
    let mut capture_error = false;
    let status = loop {
        if suite == "player" || suite == "scroll" {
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
        || screens.saved.len() != screens.scenes.len()
    {
        return Err(format!("suite incomplete or failed; inspect {}", dir.display()).into());
    }
    eprintln!(
        "Passed {suite}, including the client Lua log check. Evidence: {}",
        dir.display()
    );
    Ok(())
}
