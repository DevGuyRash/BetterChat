#!/usr/bin/env python3
"""Cross-check Bridge/Wire.lua against an independent Python implementation.

Python builds 64 deterministic frames of mixed text from docs/protocol.md alone
(UTF-8, percent-escaping of bytes below 0x20, 0x25 and 0x7f and above, and the
payload Adler-32 from zlib). Lua must encode the same records to identical bytes
and decode Python's bytes back to the same fields.

Run from the repository root: python3 -I tests/wire-python-crosscheck.py [lua5.1]
"""
import os
import random
import subprocess
import sys
import tempfile
import zlib

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
LUA = sys.argv[1] if len(sys.argv) > 1 else "lua5.1"
PAYLOAD_LIMIT = 65536
FRAMES = 64

ALPHABET = (
    "abc XYZ 019 ~!\"#$&'()*+,-./:;<=>?@[]^_`{|}"
    "\t\n\r\x00\x1f%\x7f"
    "éüĀ߿ࠀ€中文￿"
    "\U00010000\U0001f600\U0010ffff"
)


def escape(field: bytes) -> bytes:
    out = bytearray()
    for byte in field:
        if byte < 32 or byte >= 127 or byte == 37:
            out += b"%%%02X" % byte
        else:
            out.append(byte)
    return bytes(out)


def encode(attachment, generation, first, records):
    lines = []
    for record in records:
        lines.append(b"\t".join(escape(field) for field in record) + b"\n")
    payload = b"".join(lines)
    count = len(records)
    last = first + count - 1 if count else 0
    metadata = "\t".join(
        ["1", attachment, str(generation), str(first), str(last), str(count), str(len(payload)), "%08x" % zlib.adler32(payload)]
    ).encode() + b"\n"
    return b"BCP\t" + metadata + payload + b"END\t" + metadata


def make_frames():
    rng = random.Random(20260501)
    frames = []
    for number in range(FRAMES):
        records, size = [], 0
        count = 0 if number == 0 else 64 if number % 8 == 0 else rng.randint(1, 12)
        for _ in range(count):
            fields = []
            for _ in range(rng.randint(1, 6)):
                text = "".join(rng.choice(ALPHABET) for _ in range(rng.randint(0, 40 if count < 64 else 12)))
                fields.append(text.encode("utf-8"))
            if number % 8 == 0 and count == 64:
                fields = [("é" * 340).encode("utf-8")]
            line = sum(len(escape(f)) for f in fields) + len(fields)
            if size + line > PAYLOAD_LIMIT:
                break
            size += line
            records.append(fields)
        first = 0 if not records else rng.randint(1, 1000000)
        frames.append(("att-%d_X" % number, number + 1, first, records))
    return frames


LUA_DRIVER = r"""
package.path = arg[1] .. "/Contents/mods/BetterChat/42/media/lua/client/?.lua;" .. package.path
local Wire = require "BetterChat/Bridge/Wire"
local function unhex(h) return (h:gsub("%x%x", function(x) return string.char(tonumber(x, 16)) end)) end
local function hex(s) return (s:gsub(".", function(c) return string.format("%02x", c:byte()) end)) end
local function split(s, sep)
    local out, start = {}, 1
    while true do
        local p = s:find(sep, start, true)
        if not p then out[#out + 1] = s:sub(start); return out end
        out[#out + 1] = s:sub(start, p - 1); start = p + #sep
    end
end
-- Input per frame: attachment generation first, then one line per record of
-- hex fields joined by commas ("-" for no fields never occurs: records have >= 1).
-- Output per frame: hex of Lua's encoding, hex of the frame Python supplied, and
-- the decoded fields of Python's frame.
local lines = {}
for line in io.lines(arg[2]) do lines[#lines + 1] = line end
local i = 1
while i <= #lines do
    local head = split(lines[i], " ")
    local count, records = tonumber(head[4]), {}
    for r = 1, count do
        local row = {}
        for _, f in ipairs(split(lines[i + r], ",")) do row[#row + 1] = unhex(f) end
        records[r] = row
    end
    local encoded = assert(Wire.encode({ attachment = head[1], generation = tonumber(head[2]), firstSequence = tonumber(head[3]), records = records }))
    local python = unhex(lines[i + count + 1])
    local decoded = assert(Wire.decode(python))
    assert(decoded.attachment == head[1] and decoded.generation == tonumber(head[2]) and #decoded.records == count)
    local rows = {}
    for r, row in ipairs(decoded.records) do
        local parts = {}
        for _, f in ipairs(row) do parts[#parts + 1] = hex(f) end
        rows[r] = table.concat(parts, ",")
    end
    print(hex(encoded) .. " " .. table.concat(rows, ";"))
    i = i + count + 2
end
"""


def main():
    frames = make_frames()
    expected = [encode(*frame) for frame in frames]
    with tempfile.TemporaryDirectory() as scratch:
        driver = os.path.join(scratch, "driver.lua")
        data = os.path.join(scratch, "frames.txt")
        with open(driver, "w") as handle:
            handle.write(LUA_DRIVER)
        with open(data, "w") as handle:
            for (attachment, generation, first, records), wire in zip(frames, expected):
                handle.write("%s %d %d %d\n" % (attachment, generation, first, len(records)))
                for record in records:
                    handle.write(",".join(field.hex() for field in record) + "\n")
                handle.write(wire.hex() + "\n")
        result = subprocess.run([LUA, driver, ROOT, data], capture_output=True, text=True, check=True)
    outputs = result.stdout.splitlines()
    assert len(outputs) == FRAMES, "Lua produced %d frames" % len(outputs)
    records_total = 0
    for number, (line, frame, wire) in enumerate(zip(outputs, frames, expected)):
        lua_wire, _, decoded = line.partition(" ")
        assert lua_wire == wire.hex(), "frame %d: encoded bytes differ" % number
        want = ";".join(",".join(field.hex() for field in record) for record in frame[3])
        assert decoded == want, "frame %d: decoded fields differ" % number
        records_total += len(frame[3])
    print("%d frames, %d records, %d wire bytes: Lua encodes and decodes exactly as Python and zlib do"
          % (FRAMES, records_total, sum(len(w) for w in expected)))


main()
