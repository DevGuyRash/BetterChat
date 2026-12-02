//! Cross-check `Bridge/Wire.lua` against an independent encoder written here
//! from docs/protocol.md alone: UTF-8 from Rust's `str`, percent-escaping of
//! bytes below 0x20, 0x25 and 0x7f and above, and a separate Adler-32. Lua must
//! encode the same records to identical bytes and decode these bytes back to
//! the same fields. Skipped unless lua5.1 is installed, or
//! BETTERCHAT_REQUIRE_LUA is set (then a missing lua5.1 fails).

use std::{fmt::Write as _, path::Path, process::Command};

const PAYLOAD_LIMIT: usize = 65_536;
const FRAMES: usize = 64;
const ALPHABET: &str = "abc XYZ 019 ~!\"#$&'()*+,-./:;<=>?@[]^_`{|}\t\n\r\u{0}\u{1f}%\u{7f}éüĀ߿ࠀ€中文\u{ffff}\u{10000}\u{1f600}\u{10ffff}";

struct Frame {
    attachment: String,
    generation: u32,
    first: u32,
    records: Vec<Vec<Vec<u8>>>,
}

struct Rng(u64);

impl Rng {
    fn next(&mut self) -> u64 {
        self.0 ^= self.0 << 13;
        self.0 ^= self.0 >> 7;
        self.0 ^= self.0 << 17;
        self.0
    }
    fn range(&mut self, low: usize, high: usize) -> usize {
        low + (self.next() % (high - low + 1) as u64) as usize
    }
}

fn escape(field: &[u8]) -> Vec<u8> {
    let mut out = Vec::new();
    for &byte in field {
        if !(32..127).contains(&byte) || byte == 37 {
            out.extend(format!("%{byte:02X}").bytes());
        } else {
            out.push(byte);
        }
    }
    out
}

fn adler32(data: &[u8]) -> u32 {
    let (mut a, mut b) = (1u32, 0u32);
    for &byte in data {
        a = (a + u32::from(byte)) % 65_521;
        b = (b + a) % 65_521;
    }
    (b << 16) | a
}

fn encode(frame: &Frame) -> Vec<u8> {
    let mut payload = Vec::new();
    for record in &frame.records {
        let fields: Vec<Vec<u8>> = record.iter().map(|f| escape(f)).collect();
        payload.extend(fields.join(&b'\t'));
        payload.push(b'\n');
    }
    let count = frame.records.len() as u32;
    let last = if count == 0 {
        0
    } else {
        frame.first + count - 1
    };
    let metadata = format!(
        "1\t{}\t{}\t{}\t{last}\t{count}\t{}\t{:08x}\n",
        frame.attachment,
        frame.generation,
        frame.first,
        payload.len(),
        adler32(&payload)
    );
    let mut wire = b"BCP\t".to_vec();
    wire.extend(metadata.bytes());
    wire.extend(&payload);
    wire.extend(b"END\t");
    wire.extend(metadata.bytes());
    wire
}

fn make_frames() -> Vec<Frame> {
    let alphabet: Vec<char> = ALPHABET.chars().collect();
    let mut rng = Rng(20_260_501);
    let mut frames = Vec::new();
    for number in 0..FRAMES {
        let count = match number {
            0 => 0,
            n if n % 8 == 0 => 64,
            _ => rng.range(1, 12),
        };
        let (mut records, mut size) = (Vec::new(), 0);
        for _ in 0..count {
            let mut fields: Vec<Vec<u8>> = (0..rng.range(1, 6))
                .map(|_| {
                    let length = rng.range(0, if count < 64 { 40 } else { 12 });
                    let text: String = (0..length)
                        .map(|_| alphabet[rng.range(0, alphabet.len() - 1)])
                        .collect();
                    text.into_bytes()
                })
                .collect();
            if number % 8 == 0 && count == 64 {
                fields = vec!["é".repeat(340).into_bytes()];
            }
            let line: usize = fields.iter().map(|f| escape(f).len()).sum::<usize>() + fields.len();
            if size + line > PAYLOAD_LIMIT {
                break;
            }
            size += line;
            records.push(fields);
        }
        let first = if records.is_empty() {
            0
        } else {
            rng.range(1, 1_000_000) as u32
        };
        frames.push(Frame {
            attachment: format!("att-{number}_X"),
            generation: number as u32 + 1,
            first,
            records,
        });
    }
    frames
}

fn hex(bytes: &[u8]) -> String {
    bytes.iter().fold(String::new(), |mut out, b| {
        write!(out, "{b:02x}").unwrap();
        out
    })
}

#[test]
fn lua_wire_codec_matches_independent_encoder() {
    let frames = make_frames();
    let expected: Vec<Vec<u8>> = frames.iter().map(encode).collect();
    let scratch = tempfile::tempdir().unwrap();
    let data = scratch.path().join("frames.txt");
    let mut text = String::new();
    for (frame, wire) in frames.iter().zip(&expected) {
        writeln!(
            text,
            "{} {} {} {}",
            frame.attachment,
            frame.generation,
            frame.first,
            frame.records.len()
        )
        .unwrap();
        for record in &frame.records {
            let fields: Vec<String> = record.iter().map(|f| hex(f)).collect();
            writeln!(text, "{}", fields.join(",")).unwrap();
        }
        writeln!(text, "{}", hex(wire)).unwrap();
    }
    std::fs::write(&data, text).unwrap();

    let root = Path::new(env!("CARGO_MANIFEST_DIR")).parent().unwrap();
    let driver = Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/support/wire_crosscheck.lua");
    let output = match Command::new("lua5.1")
        .arg(&driver)
        .arg(root)
        .arg(&data)
        .output()
    {
        Ok(output) => output,
        Err(e)
            if e.kind() == std::io::ErrorKind::NotFound
                && std::env::var_os("BETTERCHAT_REQUIRE_LUA").is_none() =>
        {
            eprintln!("skipping the Lua wire cross-check: lua5.1 is not installed");
            return;
        }
        Err(e) => panic!("cannot start lua5.1: {e}"),
    };
    assert!(
        output.status.success(),
        "lua failed: {}",
        String::from_utf8_lossy(&output.stderr)
    );
    let stdout = String::from_utf8(output.stdout).unwrap();
    let lines: Vec<&str> = stdout.lines().collect();
    assert_eq!(lines.len(), FRAMES, "Lua produced {} frames", lines.len());
    for (number, ((line, frame), wire)) in lines.iter().zip(&frames).zip(&expected).enumerate() {
        let (lua_wire, decoded) = line.split_once(' ').unwrap_or((line, ""));
        assert_eq!(lua_wire, hex(wire), "frame {number}: encoded bytes differ");
        let want: Vec<String> = frame
            .records
            .iter()
            .map(|r| r.iter().map(|f| hex(f)).collect::<Vec<_>>().join(","))
            .collect();
        assert_eq!(
            decoded,
            want.join(";"),
            "frame {number}: decoded fields differ"
        );
    }
}
