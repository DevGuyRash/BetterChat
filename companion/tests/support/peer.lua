-- An ordinary player's engine seam for the companion round-trip test.
package.path = "../Contents/mods/BetterChat/42/media/lua/client/?.lua;" .. package.path
local Engine = require "BetterChat/Bridge/Engine"
local directory = assert(arg[1]) .. "/"
local milliseconds, attempts = 0, 0
local engine = assert(Engine.new({
    identity = function() return { incarnation = "life1", server = "server1", account = "acct1" } end,
    unixSeconds = os.time,
    monotonicMilliseconds = function() return milliseconds end,
    selections = {{ "select", "whisper", "Test User", "notice", "1" }},
    io = {
        readBounded = function(name, limit)
            local f = io.open(directory .. name, "rb")
            if not f then return nil, "missing" end
            local data = f:read(limit + 1)
            f:close()
            return data
        end,
        writeTruncated = function(name, data)
            local f = assert(io.open(directory .. name, "wb"))
            assert(f:write(data))
            return f:close()
        end,
    },
    sendGate = function(intent, permit)
        assert(intent.stream == "whisper" and intent.target == "Test User" and intent.body == "reply from phone")
        assert(permit())
        attempts = attempts + 1
        return true
    end,
}, { connectionIdentity = true, unicodeByteFraming = true, boundedRead = true, observationStreams = { whisper = true },
     sendStreams = { whisper = true }, whisperCounterpart = true }))
for command in io.lines() do
    if command == "observe" then
        assert(engine:observe({ classified = true, routeable = true, stream = "whisper", target = "Test User",
            origin = "game", muted = false, selfEcho = false, author = "Test User", body = "private game body" }))
    else
        milliseconds = milliseconds + 1000
        assert(engine:poll())
    end
    print(attempts)
    io.stdout:flush()
end
