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
