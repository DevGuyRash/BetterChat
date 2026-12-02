-- The real client entry point with the game's events, files and typed chat call supplied by the fixture.
package.path = "../Contents/mods/BetterChat/42/media/lua/client/?.lua;" .. package.path
local directory = assert(arg[1]) .. "/"
local milliseconds, attempts = 1000, 0
local player = {
    getUsername = function() return "acct1" end, getFullName = function() return "Test Player" end,
    isDead = function() return false end, getRole = function() return {hasCapability = function() return false end} end,
}
getTimestamp = os.time
getTimestampMs = function() return milliseconds end
GameTime = {getServerTimeMills = getTimestampMs}
getServerIP = function() return "127.0.0.1" end
getServerPort = function() return "16261" end
getRandomUUID = function() return "life1" end
getPlayer = function() return player end
getClientUsername = player.getUsername
isClient = function() return true end
getCore = function() return {getVersionNumber = function() return "42.22.2" end} end
Capability = {}
checkPlayerCanUseChat = function(command) return command == "/whisper " end
getServerOptions = function() return { getInteger = function(_, option)
    return option == "ChatMessageCharacterLimit" and 256 or 1
end } end
local function path(name)
    local fixed = assert(name:match("^BetterChat/([%w%-]+%.log)$"))
    return directory .. fixed
end
-- Behaves like java.io.BufferedReader over a live file, including its skipLF
-- state: readLine ends a line at LF, CR or CRLF but strips the delimiter, and a
-- CR leaves the reader skipping one following LF until the next read, skip or
-- readLine (mark and reset save and restore that state).
getFileReader = function(name)
    local f = io.open(path(name), "rb")
    if not f then return nil end
    local mark, markSkip, skipLF = 0, false, false
    local function peek()
        local c = f:read(1)
        if c then assert(f:seek("cur", -1)) end
        return c
    end
    local function dropLF()
        if skipLF then
            skipLF = false
            if peek() == "\n" then f:read(1) end
        end
    end
    return {
        mark = function() mark, markSkip = assert(f:seek()), skipLF end,
        reset = function() assert(f:seek("set", mark)); skipLF = markSkip end,
        skip = function(_, n)
            dropLF()
            return #(f:read(n) or "")
        end,
        read = function()
            dropLF()
            local c = f:read(1)
            return c and c:byte() or -1
        end,
        readLine = function()
            dropLF()
            local out = {}
            while true do
                local c = f:read(1)
                if c == nil then
                    return #out > 0 and table.concat(out) or nil
                elseif c == "\n" then
                    return table.concat(out)
                elseif c == "\r" then
                    skipLF = true
                    return table.concat(out)
                end
                out[#out + 1] = c
            end
        end,
        close = function() assert(f:close()) end,
    }
end
getFileWriter = function(name, create, append)
    assert(create and not append)
    return assert(io.open(path(name), "wb"))
end
proceedPM = function(wire)
    assert(wire == '"Test User" reply from phone')
    attempts = attempts + 1
    return "Test User"
end
local function event()
    local handlers = {}
    return {Add = function(f) handlers[f] = true end, Remove = function(f) handlers[f] = nil end,
        fire = function(...) for f in pairs(handlers) do f(...) end end}
end
Events = {}
for _, name in ipairs({"OnGameStart","OnCreatePlayer","OnTick","OnDisconnect","OnChatWindowInit",
        "OnScoreboardUpdate","SwitchChatStream","OnAddMessage"}) do Events[name] = event() end
ISChat = { allChatStreams = {{name = "whisper", command = "/whisper ", tabID = 1}},
    onSwitchStream = function() end, instance = { textEntry = {}, currentTabID = 1, chatText = {},
        timerMessageSlowMode = 0, isMuted = function() return false end } }
package.loaded["Chat/ISChat"] = true
package.loaded["BetterChat/UI/Settings"] = {onChange = function() end,
    relaySelections = function() return {{"select", "whisper", "", "notice", true}} end}
package.loaded["BetterChat/Bridge/BuildEvidence"] = { connectionIdentity = true, unicodeByteFraming = true,
    boundedRead = true, livePoll = true, observationStreams = {whisper = true}, sendStreams = {whisper = true},
    whisperCounterpart = true }
require "BetterChatClient"
Events.OnGameStart.fire()
BetterChat.setComposition({ stream = "whisper", recipient = "Someone Else", message = "unfinished" })
local function no() return false end
for command in io.lines() do
    if command == "observe" then
        Events.OnAddMessage.fire({getChat = function() return {getType = function() return "whisper" end} end,
            getAuthor = function() return "Test User" end, getText = function() return "private game body" end,
            isLocal = no, isServerAuthor = no, isServerAlert = no, isFromDiscord = no}, 1)
    else
        milliseconds = milliseconds + 1000
        Events.OnTick.fire()
    end
    local draft = BetterChat.composition()
    assert(draft.stream == "whisper" and draft.recipient == "Someone Else" and draft.message == "unfinished")
    print(attempts)
    io.stdout:flush()
end
