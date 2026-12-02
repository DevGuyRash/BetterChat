-- The runner supplies wall and thread CPU clocks in seconds, and cumulative thread allocation in bytes.
local Engine = require "BetterChat/Bridge/Engine"
local Wire = require "BetterChat/Bridge/Wire"
local commandCount = tonumber(ARGS[1])
local selection = { "select", "general", "", "body", "1" }
local body = string.rep(string.char(195, 169), 1024)
local evidence = { connectionIdentity = true, boundedRead = true, unicodeByteFraming = true,
    observationStreams = { general = true }, sendStreams = { general = true } }
local files = REAL_FILES and require "BetterChat/Bridge/GameFiles"
local function publishInbound(bytes)
    local w = assert(getFileWriter("BetterChat/inbound.log", true, false))
    w:write(bytes)
    w:close()
end
-- Append an unterminated tail just after the reader observes EOF. Bytes that
-- arrive later must not enlarge a line read from the already sized snapshot.
local function checkConcurrentAppend(original, expected)
    publishInbound(original)
    local open, appended = getFileReader, false
    local function append()
        if appended then return end
        local writer = assert(getFileWriter("BetterChat/inbound.log", true, true))
        writer:write(string.rep("X", Wire.MAX_FRAME_BYTES))
        writer:close()
        appended = true
    end
    getFileReader = function(...)
        local reader = assert(open(...))
        return {
            mark = function(_, n) reader:mark(n) end,
            reset = function() reader:reset() end,
            readLine = function() return reader:readLine() end,
            close = function() reader:close() end,
            skip = function(_, n)
                local skipped = reader:skip(n)
                if skipped < n then append() end
                return skipped
            end,
            read = function()
                local c = reader:read()
                if c == -1 then append() end
                return c
            end,
        }
    end
    local bytes = files.readBounded("inbound.log", Wire.MAX_FRAME_BYTES)
    getFileReader = open
    assert(appended and bytes == expected)
    assert(files.readBounded("inbound.log", Wire.MAX_FRAME_BYTES) == nil)
end
if files and ARGS[3] ~= "reader" then
    local input = assert(getFileInput("BetterChat/binary.probe"))
    assert(input:available() == 2 and input:readUnsignedByte() == 0)
    assert(files.readBounded("inbound.log", 4) == nil)
    publishInbound("a\r\nb\n")
    assert(files.readBounded("inbound.log", 5) == "a\r\nb\n")
    assert(files.readBounded("inbound.log", 4) == nil)
    -- Every valid frame ends in LF: an unterminated or torn file is rejected.
    publishInbound("a\r\nb")
    assert(select(2, files.readBounded("inbound.log", 4)) == "invalid_frame")
    assert(files.readBounded("binary.probe", 2) == nil)
    publishInbound(string.rep("A", 65536))
    assert(files.readBounded("inbound.log", 16) == nil)
    publishInbound(string.char(233))
    assert(files.readBounded("inbound.log", 16) == nil)
    for _, bytes in ipairs({ "", "\n", string.char(0) .. "\n", "a\r\nb\rc\n", string.rep("\n", Wire.MAX_RECORDS + 2),
        string.rep("X", 8190) .. "\n", string.rep("X", 8191) .. "\n",
        string.rep("Z", Wire.MAX_FRAME_BYTES - 1) .. "\n" }) do
        publishInbound(bytes)
        assert(files.readBounded("inbound.log", #bytes) == bytes)
        if #bytes > 0 then assert(files.readBounded("inbound.log", #bytes - 1) == nil) end
    end
    publishInbound(string.rep("\n", Wire.MAX_RECORDS + 3))
    assert(files.readBounded("inbound.log", Wire.MAX_FRAME_BYTES) == nil)
    for _, bytes in ipairs({ string.rep("X", 8190), string.rep("X", 8191), string.rep("X", 8192),
        string.rep("X", 68 * 1024), string.rep("X", Wire.MAX_FRAME_BYTES), string.rep("X", Wire.MAX_FRAME_BYTES - 1),
        string.rep("X", Wire.MAX_FRAME_BYTES + 1) .. "\n", "X\nY" }) do
        publishInbound(bytes)
        local result, reason = files.readBounded("inbound.log", Wire.MAX_FRAME_BYTES)
        assert(result == nil and reason == "invalid_frame")
    end
    -- A frame longer than one 8,191-unit window, with the window ending mid-line.
    local rows = {}
    for i = 1, Wire.MAX_RECORDS do rows[i] = { string.rep("x", 1023) } end
    local frame = assert(Wire.encode({ attachment = "large", generation = 1, firstSequence = 1, records = rows }))
    assert(#frame > 8191 * 8)
    publishInbound(frame)
    assert(files.readBounded("inbound.log", Wire.MAX_FRAME_BYTES) == frame)
    publishInbound(string.char(233) .. "\n")
    assert(files.readBounded("inbound.log", 16) == nil)
    assert(input:readUnsignedByte() == 255 and input:available() == 0)
    endFileInput()
    checkConcurrentAppend("a\r\nb\n", "a\r\nb\n")
    checkConcurrentAppend("partial", nil)
end
-- Reader-only cost of worst-case inbound files, counting every Lua-to-Java reader call.
-- Argument 5 ("reader") selects it.
local function benchReader(label, bytes)
    publishInbound(bytes)
    local open, calls = getFileReader, 0
    getFileReader = function(...)
        local reader = assert(open(...))
        local wrapped = {}
        for _, name in ipairs({ "mark", "reset", "skip", "read", "readLine", "close" }) do
            wrapped[name] = function(_, ...) calls = calls + 1; return reader[name](reader, ...) end
        end
        return wrapped
    end
    local result = files.readBounded("inbound.log", Wire.MAX_FRAME_BYTES)
    getFileReader = open
    local wall, cpu, allocations = {}, {}, {}
    for i = 1, 70 do
        local b, c, t = allocated(), threadCpu(), clock()
        local again = files.readBounded("inbound.log", Wire.MAX_FRAME_BYTES)
        local elapsed, used, bytesAllocated = (clock() - t) * 1000, (threadCpu() - c) * 1000, allocated() - b
        assert(again == result)
        if i > 20 then wall[#wall + 1], cpu[#cpu + 1], allocations[#allocations + 1] = elapsed, used, bytesAllocated end
    end
    table.sort(wall); table.sort(cpu); table.sort(allocations)
    -- Steady state: the same bytes were already verified, so pass them as known.
    local steady = {}
    for i = 1, 70 do
        local b = allocated()
        assert(files.readBounded("inbound.log", Wire.MAX_FRAME_BYTES, result) == result)
        if i > 20 then steady[#steady + 1] = allocated() - b end
    end
    table.sort(steady)
    print(string.format("reader %s: %d bytes, %s, %d Java calls, p50 %.3f ms, p95 %.3f ms, CPU p50 %.3f ms, allocated p50 %.0f, known allocated p50 %.0f",
        label, #bytes, result == bytes and "accepted" or "rejected", calls, wall[25], wall[48], cpu[25], allocations[25], steady[25]))
end
if files and ARGS[3] == "reader" then
    local rows = {}
    for i = 1, Wire.MAX_RECORDS do rows[i] = { string.rep("x", 1023) } end
    benchReader("64-record frame", assert(Wire.encode({ attachment = "large", generation = 1, firstSequence = 1, records = rows })))
    benchReader("68 KB without LF", string.rep("X", 68 * 1024))
    benchReader("69,632 LF bytes", string.rep("\n", Wire.MAX_FRAME_BYTES))
    benchReader("idle frame", assert(Wire.encode({ attachment = "companion", generation = 1, firstSequence = 1,
        records = { { "policy", "game", "attachment", "1" }, selection } })))
    return
end
for _, scenario in ipairs({ "idle", "deferred", "dispatch", "export" }) do
    local now, data, attempts, deferred = 1000, "", 0, 0
    local identity = { server = "server", account = "account", incarnation = "game" }
    local expectedBody = string.rep(string.char(233), 1024)
    local exported, exportCount = "", tonumber(ARGS[2]) or 1
    local engine = assert(Engine.new({
        identity = function() return identity end,
        selections = { selection }, unixSeconds = function() return now end,
        monotonicMilliseconds = function() return now * 1000 end,
        io = { readBounded = files and files.readBounded or function() return data end, writeTruncated = function(name, bytes)
            if name == "outbox-0.log" then exported = bytes end
            return not files or assert(files.writeTruncated(name, bytes))
        end },
        sendGate = function(intent, permit)
            assert(intent.body == expectedBody)
            if scenario == "deferred" then deferred = deferred + 1; return false, "deferred" end
            assert(permit())
            attempts = attempts + 1
            return true
        end,
    }, evidence))
    local samples, allocations, cpu = {}, {}, {}
    local count = scenario == "dispatch" and 1 or commandCount
    for generation = 1, 70 do
        now = now + 1
        local records = { { "policy", "game", "attachment", "1" }, selection }
        if scenario == "export" and generation > 1 then
            if generation > 2 then
                records[#records + 1] = { "ack", "0", "attachment", tostring(generation - 2),
                    tostring((generation - 3) * exportCount + 1), tostring((generation - 2) * exportCount) }
            end
            for i = 1, exportCount do
                assert(engine:observe({stream = "general", target = "", author = "player",
                    body = string.rep(string.char(233), 1024), classified = true, muted = false,
                    origin = "game", selfEcho = false}))
            end
        elseif scenario == "deferred" or scenario == "dispatch" then
            for index = 1, count do
                local id = scenario == "deferred" and tostring(index) or tostring(generation * commandCount + index)
                records[#records + 1] = { "send", id, "general", "", body, "1120" }
            end
        end
        data = assert(Wire.encode({ attachment = "companion", generation = generation, firstSequence = 1, records = records }))
        if files then publishInbound(data) end
        local bytesBefore = allocated()
        local cpuBefore = threadCpu()
        local before = clock()
        assert(engine:poll())
        local elapsed = (clock() - before) * 1000
        local cpuElapsed = (threadCpu() - cpuBefore) * 1000
        if generation > 20 then
            samples[#samples + 1] = elapsed
            allocations[#allocations + 1] = allocated() - bytesBefore
            cpu[#cpu + 1] = cpuElapsed
        end
    end
    assert(attempts == (scenario == "dispatch" and 70 or 0))
    assert(deferred == (scenario == "deferred" and 70 or 0))
    if scenario == "export" then
        local batch = assert(Wire.decode(exported))
        assert(#batch.records == exportCount and batch.firstSequence == 68 * exportCount + 1)
        for i = 1, exportCount do assert(batch.records[i][5] == body) end
    end
    table.sort(allocations)
    table.sort(cpu)
    table.sort(samples)
    print(string.format("%s %d commands %d bytes: p50 %.3f ms, p95 %.3f ms, max %.3f ms, p50 allocations %.0f bytes, p50 CPU %.3f ms", scenario,
        (scenario == "idle" or scenario == "export") and 0 or count, scenario == "export" and #exported or #data, samples[25], samples[48], samples[50], allocations[25], cpu[25]))
end
