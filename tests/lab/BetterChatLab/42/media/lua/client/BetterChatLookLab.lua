-- Lab verbs for how the chat looks: every theme with chat lines of several
-- streams, the composer row with a whisper, the stream drop-up, the name
-- picker, the gear menu and the stream tabs; where the row, the scroll bar and
-- the jump buttons end against the chat's right edge; the scroll bar and the
-- buttons shown independently; and where the slow-mode countdown is shown.
local readLines = Stagehand.readLines

local function verb(id, fn)
    Stagehand.register("bc-look-" .. id, fn)
end

local frames = 0
Events.OnPostUIDraw.Add(function() frames = frames + 1 end)
local pending
local function later(probe)
    pending = {seq = Stagehand.current, probe = probe, untilMs = getTimestampMs() + 30000}
    return Stagehand.LATER
end
Events.OnTick.Add(function()
    if not pending then return end
    local p = pending
    local ok, result = pcall(p.probe)
    if ok and not result and getTimestampMs() < p.untilMs then return end
    pending = nil
    Stagehand.answer(p.seq, ok and result ~= nil and result ~= false, Stagehand.pending[p.seq], result or "timed out")
end)

local function afterFrames(n, answer)
    local target = frames + n
    return later(function() if frames >= target then return answer() end end)
end

local function page() return assert(PZAPI.ModOptions:getOptions("BetterChat"), "missing BetterChat options") end
local function setOption(id, value)
    local p = page()
    p:getOption(id):setValue(value)
    p:apply()
end

local function chat() return ISChat.instance end

local function widget(kind, name)
    for _, child in pairs(chat().children) do
        if child.Type == kind and (not name or child.kind == name) then return child end
    end
    error("missing chat child " .. kind .. " " .. tostring(name))
end

local function draft(stream, recipient, message)
    assert(BetterChat.setComposition({stream = stream, recipient = recipient, message = message}))
end

-- The game's own chat colours (zombie.chat.defaultChats.*: SayChat white,
-- ShoutChat 255,51,51, WhisperChat 85,26,139, GeneralChat 255,165,0, RadioChat
-- Color.lightGray 0.7, ServerChat 0,128,255), carried the way the game carries
-- them: an <RGB:> tag at the start of the line.
local COLOURS = {
    say = "1.00,1.00,1.00", shout = "1.00,0.20,0.20", whisper = "0.33,0.10,0.55",
    general = "1.00,0.65,0.00", radio = "0.70,0.70,0.70", server = "0.00,0.50,1.00",
}

local function message(kind, author, text)
    local m = {}
    local body = text
    function m:getText() return body end
    function m:getTextWithPrefix()
        local who = author ~= "" and (author .. ": ") or ""
        return "<RGB:" .. COLOURS[kind] .. ">[12:04] " .. who .. body
    end
    function m:setText(t) body = t end
    function m:getAuthor() return author end
    function m:getChat() return {getType = function() return kind end} end
    function m:isServerAlert() return kind == "server" end
    function m:isLocal() return false end
    function m:isServerAuthor() return kind == "server" end
    function m:isFromDiscord() return false end
    return m
end

local LINES = {
    {"server", "", "Server restarts in 30 minutes."},
    {"say", "Bob Smith", "anyone near the hospital?"},
    {"shout", "Zed Carter", "HORDE COMING FROM THE NORTH"},
    {"general", "Ana Ruiz", "trading nails for canned food at the mall"},
    {"whisper", "Zed Carter", "bring the bandages, I'm by the gas station"},
    {"radio", "", "Radio (91.2): ...emergency broadcast..."},
    {"say", "Bob Smith", "Lab [50%] Friend, over here"},
}

local ROSTER = {"Bob Smith", "Zed Carter", "Ana Ruiz", "Lab [50%] Friend"}

-- Empty the chat, fill it with lines of several streams, set a roster for the
-- name picker, put the chat where every shot expects it and show the scroll
-- bar with its buttons at both ends.
verb("setup", function()
    local c = chat()
    c:focus()
    local shownTab = c.chatText
    for _, t in ipairs(c.tabs) do
        c.chatText = t
        c:onContextClear()
    end
    c.chatText = shownTab
    local now = getTimestampMs()
    local set = {}
    for _, name in ipairs(ROSTER) do set[name] = now end
    BetterChat.refreshRoster = function() end
    BetterChat.snapshot("nearby", set)
    BetterChat.snapshot("scoreboard", set)
    setOption("layout", 1)
    setOption("jumpButtons", 2)
    setOption("scrollBar", true)
    c:setX(20)
    c:setY(40)
    c:setWidth(500)
    c:setHeight(300)
    for _, line in ipairs(LINES) do
        triggerEvent("OnAddMessage", message(line[1], line[2], line[3]), 0)
    end
    c.chatText:setYScroll(-10000)
    return afterFrames(4, function() return "ready lines=" .. #c.chatText.chatTextLines end)
end)

verb("theme", function(args)
    setOption("theme", tonumber(args[1]))
    return afterFrames(3, function()
        return "theme " .. require("BetterChat/UI/Theme").id()
    end)
end)

local function closeAll()
    local chip, field = widget("BCStreamChip"), widget("BCRecipientField")
    if chip:isMenuOpen() then chip.menu:close() end
    if field:isPickerOpen() then field.picker:close() end
    local menu = getPlayerContextMenu(0)
    if menu and menu:getIsVisible() then menu:closeAll() end
end

local function capture(scene, check)
    local after, signalled = frames + 4, false
    return later(function()
        if frames < after then return end
        if check then check() end
        if not signalled then
            Stagehand.event("bc-shot-ready", {scene = scene})
            signalled = true
        end
        local ack = readLines("bc-shot-" .. scene .. ".txt")
        if ack then
            assert(ack[1] == "captured", "host capture failed")
            return "captured " .. scene
        end
    end)
end

-- One scene of the current theme, captured as `name`:
-- row     the segmented row with a whisper and the stream drop-up open
-- picker  the same row with the name picker open
-- gear    the chat's gear menu
-- tabs    the stream tabs layout on Everything
verb("scene", function(args)
    local scene, name = args[1], args[2]
    local c = chat()
    closeAll()
    c:focus()
    if scene == "tabs" then
        setOption("layout", 4)
    else
        setOption("layout", 1)
        draft("whisper", "Zed Carter", "on my way, two minutes")
    end
    local chip, field = widget("BCStreamChip"), widget("BCRecipientField")
    if scene == "row" then
        chip:onMouseDown(2, 2)
    elseif scene == "picker" then
        field:onMouseDown(field:getWidth() - 1, 2)
    elseif scene == "gear" then
        c:onGearButtonClick()
    end
    return capture(name, function()
        if scene == "row" then assert(chip:isMenuOpen(), "the stream drop-up did not open") end
        if scene == "picker" then assert(field:isPickerOpen(), "the name picker did not open") end
    end)
end)

verb("close", function()
    closeAll()
    setOption("layout", 1)
    return afterFrames(2, function() return "closed" end)
end)

local function right(el)
    return el:getAbsoluteX() + el:getWidth()
end

-- Put the chat at x y w h with a font size and a whisper in the row, so all
-- three boxes and the scroll bar with both buttons show.
verb("size", function(args)
    local c = chat()
    closeAll()
    c:focus()
    setOption("layout", 1)
    setOption("jumpButtons", 2)
    setOption("scrollBar", true)
    ISChat.onFontSizeChange(c, args[5])
    draft("whisper", "Zed Carter", "on my way, two minutes")
    c:setX(tonumber(args[1]))
    c:setY(tonumber(args[2]))
    c:setWidth(tonumber(args[3]))
    c:setHeight(tonumber(args[4]))
    c.chatText:setYScroll(-10000)
    return afterFrames(4, function() return "sized font=" .. c.chatFont end)
end)

-- Where each piece ends against the chat's inner right edge (the window's
-- right edge less its inset, where vanilla ends its own message box). Every
-- right edge here is exclusive: the last drawn column is one less. The rows
-- are where to sample the screenshot for each piece.
verb("edges", function()
    return afterFrames(3, function()
        local c = chat()
        local inset = c.inset or 2
        local inner = c:getAbsoluteX() + c:getWidth() - inset
        local native = c.textEntry.javaObject
        local frame = native:getFrame()
        local up, down, track = widget("BCJumpButton", "up"), widget("BCJumpButton", "down"), widget("BCScrollTrack")
        local field = widget("BCRecipientField")
        local function mid(el) return el:getAbsoluteY() + math.floor(el:getHeight() / 2) end
        local parts = {
            {"entry", right(native), mid(native)},
            {"frame", frame and right(frame) or -1, mid(native)},
            {"up", up:getIsVisible() and right(up) or -1, mid(up)},
            {"track", track:getIsVisible() and right(track) or -1, mid(track)},
            {"down", down:getIsVisible() and right(down) or -1, mid(down)},
        }
        local out, bad = {}, {}
        for _, p in ipairs(parts) do
            out[#out + 1] = p[1] .. "=" .. p[2] .. "@" .. p[3]
            if p[2] ~= inner then bad[#bad + 1] = p[1] .. " " .. (p[2] - inner) end
        end
        local text = c.chatText
        local detail = string.format("chat=%d..%d inner=%d text=%d name=%d..%d font=%s %s", c:getAbsoluteX(),
            c:getAbsoluteX() + c:getWidth(), inner, right(text), field:getAbsoluteX(), right(field), c.chatFont,
            table.concat(out, " "))
        assert(#bad == 0, "off the inner right edge (px past it): " .. table.concat(bad, ", ") .. " | " .. detail)
        return "edges " .. detail
    end)
end)

verb("shot", function(args) return capture(args[1]) end)

-- The scroll bar and the buttons as set: a button placement by its index and
-- the bar 0 or 1, and what must show (up, down, track, or none).
verb("scroll", function(args)
    local c = chat()
    closeAll()
    c:focus()
    setOption("jumpButtons", tonumber(args[1]))
    setOption("scrollBar", args[2] == "1")
    local want = {}
    for part in string.gmatch(args[3] or "", "[^,]+") do want[part] = true end
    return afterFrames(4, function()
        local shown = {
            up = widget("BCJumpButton", "up"):getIsVisible(),
            down = widget("BCJumpButton", "down"):getIsVisible(),
            track = widget("BCScrollTrack"):getIsVisible(),
        }
        local got = {}
        for _, k in ipairs({"up", "down", "track"}) do
            if shown[k] then got[#got + 1] = k end
            assert(shown[k] == (want[k] == true), k .. (shown[k] and " shown" or " hidden") .. "; shown: "
                .. (#got > 0 and table.concat(got, ",") or "none"))
        end
        return "shown " .. (#got > 0 and table.concat(got, ",") or "none")
    end)
end)

-- The slow-mode countdown. `refuse` sends once and has the second Enter
-- refused in the segmented layout; `command` hands a local slash command to
-- the game's own handler while slow mode lasts (the handler raises the game's
-- countdown); `classic` has an Enter refused in the classic layout. Each then
-- reports the window title, the game's countdown flag and border, and whether
-- the composer drew its own countdown at the message box's right edge.
local Composer = require("BetterChat/UI/Composer")

local function typeText(entry, text)
    entry:setText(text)
    entry:onTextChange()
end

verb("slow", function(args)
    local phase = args[1]
    local c = chat()
    closeAll()
    if phase == "refuse" then
        setOption("layout", 1)
        c:focus()
        draft("say", "", "first look probe")
        c.textEntry:onCommandEntered()
        assert(BetterChat.lastResult == "handed-to-game", "first send: " .. tostring(BetterChat.lastResult))
        c:focus()
        -- Long enough to run under the countdown at the box's right edge (the lab's limit is 64).
        typeText(c.textEntry, "a long draft that runs right under the countdown at the edge")
        Composer.sampleEnter(true)
        c.textEntry:onCommandEntered()
        assert(BetterChat.lastResult == "slow-mode", "second send: " .. tostring(BetterChat.lastResult))
    elseif phase == "command" then
        assert(c.timerMessageSlowMode > getTimestampMs(), "slow mode ended before this step")
        setOption("layout", 1)
        c:focus()
        typeText(c.textEntry, "/labprobe")
        Composer.sampleEnter(true)
        -- See that the game's own handler ran and raised its countdown.
        local handler, raised = ISChat.onCommandEntered, false
        ISChat.onCommandEntered = function(...)
            local r = handler(...)
            raised = raised or c.showSlowModeFeedback == true
            return r
        end
        c.textEntry:onCommandEntered()
        ISChat.onCommandEntered = handler
        assert(raised, "the game's handler did not raise its countdown")
    elseif phase == "switch" then
        -- No new send: the countdown the composer was showing moves to the game's title.
        assert(c.timerMessageSlowMode > getTimestampMs(), "slow mode ended before this step")
        setOption("layout", 3)
        c:focus()
    else
        assert(c.timerMessageSlowMode > getTimestampMs(), "slow mode ended before this step")
        setOption("layout", 3)
        c:focus()
        typeText(c.textEntry, "classic look probe")
        Composer.sampleEnter(true)
        c.textEntry:onCommandEntered()
        assert(BetterChat.lastResult == "slow-mode", "classic send: " .. tostring(BetterChat.lastResult))
    end
    local side, backed, lastRect
    local original, originalRect = c.drawTextRight, c.drawRect
    c.drawRect = function(self, x, y, w, h, ...)
        lastRect = {x, w}
        return originalRect(self, x, y, w, h, ...)
    end
    c.drawTextRight = function(self, text, x, ...)
        if tostring(text):match("^[1-9]%d*s$") then
            side = text
            -- The countdown sits on a backing in the box's colour, drawn just before it.
            local tw = getTextManager():MeasureStringX(UIFont.Small, text)
            backed = lastRect ~= nil and lastRect[1] <= x - tw and lastRect[1] + lastRect[2] >= x
        end
        return original(self, text, x, ...)
    end
    return afterFrames(6, function()
        c.drawTextRight, c.drawRect = original, originalRect
        local title = c.title
        local border = c.borderColor and c.borderColor.a or -1
        local detail = string.format("title=%s flag=%s border=%.2f side=%s", tostring(title),
            tostring(c.showSlowModeFeedback), border, tostring(side))
        if phase == "classic" or phase == "switch" then
            assert(title and tostring(title):find("%(%d+%)"), "classic lost the game's countdown: " .. detail)
            assert(not side, "classic drew a second countdown: " .. detail)
        else
            assert(title == nil and not c.showSlowModeFeedback and border < 0.01,
                "the game's countdown shows beside the composer's: " .. detail)
            assert(side, "the composer's countdown was not drawn: " .. detail)
            assert(backed, "the composer's countdown has no backing: " .. detail)
        end
        return "slow " .. phase .. " " .. detail
    end)
end)

-- A row too narrow for the composer's countdown (a 128 px chat with a whisper):
-- the countdown that was showing passes to the game's title before any send,
-- and a refused send there keeps it; the composer draws none of its own.
verb("slownarrow", function()
    local c = chat()
    closeAll()
    assert(c.timerMessageSlowMode > getTimestampMs(), "slow mode ended before this step")
    assert(not c.showSlowModeFeedback, "the game's countdown was already up")
    c:focus()
    draft("whisper", "Zed Carter", "narrow probe")
    c:setWidth(128)
    local side
    local original = c.drawTextRight
    c.drawTextRight = function(self, text, ...)
        if tostring(text):match("^[1-9]%d*s$") then side = text end
        return original(self, text, ...)
    end
    local stage, handed, target = 1, nil, frames + 4
    return later(function()
        if frames < target then return end
        if stage == 1 then
            handed = c.showSlowModeFeedback == true
            Composer.sampleEnter(true)
            c.textEntry:onCommandEntered()
            stage, target = 2, frames + 6
            return
        end
        c.drawTextRight = original
        local detail = string.format("box=%d handed=%s result=%s title=%s flag=%s side=%s",
            c.textEntry:getWidth(), tostring(handed), tostring(BetterChat.lastResult), tostring(c.title),
            tostring(c.showSlowModeFeedback), tostring(side))
        assert(handed, "the countdown was not handed to the game's title: " .. detail)
        assert(BetterChat.lastResult == "slow-mode", "the narrow send was not refused: " .. detail)
        assert(c.title and tostring(c.title):find("%(%d+%)") and c.showSlowModeFeedback,
            "the game's countdown is not shown: " .. detail)
        assert(not side, "the composer drew a countdown it has no room for: " .. detail)
        return "slow narrow " .. detail
    end)
end)

-- Back to the segmented layout with an empty Say draft.
verb("reset", function()
    local c = chat()
    closeAll()
    c:focus()
    typeText(c.textEntry, "")
    setOption("layout", 1)
    draft("say", "", "")
    return afterFrames(3, function() return "reset" end)
end)
