//! Bounded version-one file framing. Chat operation validation lives above this module.

use std::fmt;

pub const MAX_FRAME_BYTES: usize = 69_632;
pub const MAX_PAYLOAD_BYTES: usize = 65_536;
pub const MAX_RECORDS: usize = 64;
pub const MAX_FIELDS: usize = 24;
pub const MAX_FIELD_BYTES: usize = 8_192;
pub const MAX_COUNTER: u32 = 2_147_483_647;

pub type Record = Vec<String>;

#[derive(Clone, PartialEq, Eq)]
pub struct Frame {
    pub attachment: String,
    pub generation: u32,
    pub first_sequence: u32,
    pub records: Vec<Record>,
}

impl Frame {
    pub fn last_sequence(&self) -> Result<u32, WireError> {
        sequence_end(self.first_sequence, self.records.len())
    }
}

impl fmt::Debug for Frame {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter
            .debug_struct("Frame")
            .field("attachment", &self.attachment)
            .field("generation", &self.generation)
            .field("first_sequence", &self.first_sequence)
            .field("record_count", &self.records.len())
            .finish()
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum WireError {
    FrameTooLarge,
    InvalidUtf8,
    UnsupportedVersion,
    InvalidFraming,
    InvalidCounter,
    InvalidAttachment,
    InvalidRecord,
    InvalidEscape,
    ChecksumMismatch,
}

impl WireError {
    pub fn code(self) -> &'static str {
        match self {
            Self::FrameTooLarge => "frame_too_large",
            Self::InvalidUtf8 => "invalid_utf8",
            Self::UnsupportedVersion => "unsupported_version",
            Self::InvalidFraming => "invalid_framing",
            Self::InvalidCounter => "invalid_counter",
            Self::InvalidAttachment => "invalid_attachment",
            Self::InvalidRecord => "invalid_record",
            Self::InvalidEscape => "invalid_escape",
            Self::ChecksumMismatch => "checksum_mismatch",
        }
    }
}

impl fmt::Display for WireError {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter.write_str(self.code())
    }
}

impl std::error::Error for WireError {}

pub fn encode(frame: &Frame) -> Result<Vec<u8>, WireError> {
    validate_attachment(&frame.attachment)?;
    positive_counter(frame.generation)?;
    let last = frame.last_sequence()?;
    let mut payload = Vec::new();
    for record in &frame.records {
        if record.is_empty() || record.len() > MAX_FIELDS {
            return Err(WireError::InvalidRecord);
        }
        for (index, field) in record.iter().enumerate() {
            if field.len() > MAX_FIELD_BYTES {
                return Err(WireError::InvalidRecord);
            }
            if index != 0 {
                payload.push(b'\t');
            }
            for byte in field.bytes() {
                if must_escape(byte) {
                    payload.extend_from_slice(&[b'%', upper_hex(byte >> 4), upper_hex(byte & 15)]);
                } else {
                    payload.push(byte);
                }
                if payload.len() > MAX_PAYLOAD_BYTES {
                    return Err(WireError::FrameTooLarge);
                }
            }
        }
        payload.push(b'\n');
        if payload.len() > MAX_PAYLOAD_BYTES {
            return Err(WireError::FrameTooLarge);
        }
    }
    let metadata = format!(
        "1\t{}\t{}\t{}\t{}\t{}\t{}\t{:08x}\n",
        frame.attachment,
        frame.generation,
        frame.first_sequence,
        last,
        frame.records.len(),
        payload.len(),
        adler32(&payload)
    );
    let mut output = Vec::with_capacity(payload.len() + metadata.len() * 2 + 8);
    output.extend_from_slice(b"BCP\t");
    output.extend_from_slice(metadata.as_bytes());
    output.extend_from_slice(&payload);
    output.extend_from_slice(b"END\t");
    output.extend_from_slice(metadata.as_bytes());
    if output.len() > MAX_FRAME_BYTES {
        return Err(WireError::FrameTooLarge);
    }
    Ok(output)
}

pub fn decode(input: &[u8]) -> Result<Frame, WireError> {
    if input.len() > MAX_FRAME_BYTES {
        return Err(WireError::FrameTooLarge);
    }
    let text = std::str::from_utf8(input).map_err(|_| WireError::InvalidUtf8)?;
    let header_end = text.find('\n').ok_or(WireError::InvalidFraming)?;
    let header = &text[..header_end];
    let fields: Vec<_> = header.split('\t').collect();
    if fields.first() != Some(&"BCP") || fields.len() < 2 {
        return Err(WireError::InvalidFraming);
    }
    if fields[1] != "1" {
        return Err(WireError::UnsupportedVersion);
    }
    if fields.len() != 9 {
        return Err(WireError::InvalidFraming);
    }
    validate_attachment(fields[2])?;
    let generation = parse_counter(fields[3])?;
    positive_counter(generation)?;
    let first = parse_counter(fields[4])?;
    let last = parse_counter(fields[5])?;
    let count = parse_counter(fields[6])? as usize;
    if sequence_end(first, count)? != last {
        return Err(WireError::InvalidCounter);
    }
    let payload_len = parse_counter(fields[7])? as usize;
    if payload_len > MAX_PAYLOAD_BYTES {
        return Err(WireError::FrameTooLarge);
    }
    let checksum = parse_checksum(fields[8])?;
    let payload_start = header_end + 1;
    let payload_end = payload_start
        .checked_add(payload_len)
        .ok_or(WireError::InvalidFraming)?;
    let payload = input
        .get(payload_start..payload_end)
        .ok_or(WireError::InvalidFraming)?;
    let expected_trailer = format!("END\t{}\n", &header[4..]);
    if input.get(payload_end..) != Some(expected_trailer.as_bytes()) {
        return Err(WireError::InvalidFraming);
    }
    if adler32(payload) != checksum {
        return Err(WireError::ChecksumMismatch);
    }
    let payload_text = std::str::from_utf8(payload).map_err(|_| WireError::InvalidUtf8)?;
    if count == 0 {
        if !payload.is_empty() {
            return Err(WireError::InvalidFraming);
        }
        return Ok(Frame {
            attachment: fields[2].into(),
            generation,
            first_sequence: first,
            records: Vec::new(),
        });
    }
    if !payload.ends_with(b"\n") {
        return Err(WireError::InvalidFraming);
    }
    let mut records = Vec::with_capacity(count);
    for line in payload_text.split_terminator('\n') {
        if records.len() == count {
            return Err(WireError::InvalidFraming);
        }
        let mut record = Vec::new();
        for field in line.split('\t') {
            if record.len() == MAX_FIELDS {
                return Err(WireError::InvalidRecord);
            }
            record.push(decode_field(field)?);
        }
        records.push(record);
    }
    if records.len() != count {
        return Err(WireError::InvalidFraming);
    }
    Ok(Frame {
        attachment: fields[2].into(),
        generation,
        first_sequence: first,
        records,
    })
}

fn decode_field(input: &str) -> Result<String, WireError> {
    let mut output = Vec::with_capacity(input.len().min(MAX_FIELD_BYTES));
    let bytes = input.as_bytes();
    let mut index = 0;
    while index < bytes.len() {
        let byte = bytes[index];
        if byte == b'%' {
            let high = bytes.get(index + 1).copied().and_then(from_upper_hex);
            let low = bytes.get(index + 2).copied().and_then(from_upper_hex);
            let decoded = high.zip(low).map(|(high, low)| high * 16 + low);
            match decoded {
                Some(decoded) if must_escape(decoded) => output.push(decoded),
                _ => return Err(WireError::InvalidEscape),
            }
            index += 3;
        } else {
            if must_escape(byte) {
                return Err(WireError::InvalidEscape);
            }
            output.push(byte);
            index += 1;
        }
        if output.len() > MAX_FIELD_BYTES {
            return Err(WireError::InvalidRecord);
        }
    }
    String::from_utf8(output).map_err(|_| WireError::InvalidUtf8)
}

fn validate_attachment(attachment: &str) -> Result<(), WireError> {
    if attachment.is_empty()
        || attachment.len() > 64
        || !attachment
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || byte == b'_' || byte == b'-')
    {
        return Err(WireError::InvalidAttachment);
    }
    Ok(())
}

fn sequence_end(first: u32, count: usize) -> Result<u32, WireError> {
    if count > MAX_RECORDS {
        return Err(WireError::InvalidRecord);
    }
    if count == 0 {
        return if first == 0 {
            Ok(0)
        } else {
            Err(WireError::InvalidCounter)
        };
    }
    positive_counter(first)?;
    first
        .checked_add(count as u32 - 1)
        .filter(|last| *last <= MAX_COUNTER)
        .ok_or(WireError::InvalidCounter)
}

fn positive_counter(value: u32) -> Result<(), WireError> {
    if value == 0 || value > MAX_COUNTER {
        return Err(WireError::InvalidCounter);
    }
    Ok(())
}

fn parse_counter(input: &str) -> Result<u32, WireError> {
    if input.is_empty()
        || input.len() > 10
        || (input.len() > 1 && input.starts_with('0'))
        || !input.bytes().all(|byte| byte.is_ascii_digit())
    {
        return Err(WireError::InvalidCounter);
    }
    input
        .parse::<u32>()
        .ok()
        .filter(|value| *value <= MAX_COUNTER)
        .ok_or(WireError::InvalidCounter)
}

fn parse_checksum(input: &str) -> Result<u32, WireError> {
    if input.len() != 8
        || !input
            .bytes()
            .all(|byte| byte.is_ascii_digit() || (b'a'..=b'f').contains(&byte))
    {
        return Err(WireError::InvalidFraming);
    }
    u32::from_str_radix(input, 16).map_err(|_| WireError::InvalidFraming)
}

fn must_escape(byte: u8) -> bool {
    !(32..127).contains(&byte) || byte == b'%'
}

fn upper_hex(value: u8) -> u8 {
    b"0123456789ABCDEF"[value as usize]
}

fn from_upper_hex(byte: u8) -> Option<u8> {
    match byte {
        b'0'..=b'9' => Some(byte - b'0'),
        b'A'..=b'F' => Some(byte - b'A' + 10),
        _ => None,
    }
}

fn adler32(input: &[u8]) -> u32 {
    let mut a = 1_u32;
    let mut b = 0_u32;
    for byte in input {
        a = (a + u32::from(*byte)) % 65_521;
        b = (b + a) % 65_521;
    }
    b * 65_536 + a
}
