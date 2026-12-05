-- Stagehand normally connects client0 as its generated admin. Use a real ordinary account
-- instead. The server console keeps its independent admin access.
local name = "Lab [50%] Friend"
local readLines = Stagehand.readLines
Stagehand.readLines = function(path)
    local lines = readLines(path)
    if path == "stagehand-connect.txt" and lines and lines[3] and lines[3]:match("^labadmin") then
        lines[3] = name
    end
    return lines
end

local function verb(id, fn)
    Stagehand.register("bc-" .. id, fn)
end

local function widget(kind)
    for _, child in pairs(ISChat.instance.children) do
        if child.Type == kind then return child end
    end
    error("missing chat child " .. kind)
end

local function optionPage()
    return assert(PZAPI.ModOptions:getOptions("BetterChat"), "missing Options > Mods > BetterChat")
end

local function layout(index)
    local page = optionPage()
    page:getOption("layout"):setValue(index)
    page:apply()
end

local function draft(stream, recipient, message)
    assert(BetterChat.setComposition({stream = stream, recipient = recipient, message = message}))
end

local function typeText(entry, text)
    entry:setText(text)
    entry:onTextChange()
end

verb("load", function()
    local chat = assert(ISChat.instance, "missing vanilla chat")
    assert(chat.betterChatInstalled and BetterChatUI.attachedTo == chat, "engine or UI did not attach")
    assert(getPlayer():getUsername() == name, "wrong connected account")
    assert(not getPlayer():getRole():hasCapability(Capability.AdminChat), "expected ordinary account")
    return "attached"
end)

verb("layout", function(args)
    local index = tonumber(args[1])
    local chat = ISChat.instance
    chat:focus()
    draft("whisper", name, "layout probe")
    layout(index)
    assert(widget("BCStreamChip"):getIsVisible() == (index ~= 3), "stream chip visibility")
    assert(widget("BCRecipientField"):getIsVisible() == (index == 1), "recipient visibility")
    -- Only the segmented layout (1) has a recipient box; the chip and classic
    -- layouts keep the whisper's recipient in the row, where it stays editable.
    local expected = index == 1 and "layout probe" or '/w "Lab [50%] Friend" layout probe'
    assert(chat.textEntry:getInternalText() == expected, "message entry: " .. chat.textEntry:getInternalText())
    return "layout matched"
end)

verb("settings", function()
    local page = optionPage()
    local words = page:getOption("mentionWords")
    words:setValue(" beacon,  Night Watch ")
    page:apply()
    assert(BetterChat.mentionsPlayer("NIGHT WATCH!", "", ""), "missing configured phrase")
    assert(BetterChat.mentionsPlayer("Beacon!", "", ""), "missing configured word")
    assert(not BetterChat.mentionsPlayer("beacons", "", ""), "matched inside a word")
    words:setValue("Lookout")
    page:apply()
    assert(not BetterChat.mentionsPlayer("Beacon!", "", ""), "stale setting")
    assert(BetterChat.mentionsPlayer("LOOKOUT!", "", ""), "new setting missing")
    return "terms applied"
end)

verb("draft", function()
    layout(1)
    local chat = ISChat.instance
    chat:focus()
    draft("whisper", name, "")
    typeText(chat.textEntry, "Keep /s literal")
    chat:unfocus()
    assert(not ISChat.focused, "did not lose focus")
    chat:focus()
    local d = BetterChat.composition()
    assert(d.stream == "whisper" and d.recipient == name and d.message == "Keep /s literal", "model lost draft")
    assert(chat.textEntry:getInternalText() == d.message and widget("BCRecipientField").entry:getInternalText() == name,
        "draft not restored to visible editors")
    return "draft restored"
end)

-- Defer geometry reads and screenshot signals until the game has drawn the changed UI.
local frames = 0
Events.OnPostUIDraw.Add(function() frames = frames + 1 end)
local pending
local function later(probe)
    pending = {seq = Stagehand.current, probe = probe, untilMs = getTimestampMs() + 120000}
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

verb("place", function(args)
    local chat = ISChat.instance
    layout(1)
    chat:focus()
    draft("whisper", name, "On my way")
    chat:setX(tonumber(args[1]))
    chat:setY(tonumber(args[2]))
    chat:setWidth(tonumber(args[3]))
    chat:setHeight(tonumber(args[4]))
    local after = frames + 2
    return later(function() if frames >= after then return "drawn" end end)
end)

local function bounds(el)
    local x, y = el:getAbsoluteX(), el:getAbsoluteY()
    return {x, y, x + el:getWidth(), y + el:getHeight()}
end

local function inside(label, box, outer)
    assert(box[1] >= outer[1] and box[2] >= outer[2] and box[3] <= outer[3]
        and box[4] <= outer[4] and box[3] > box[1] and box[4] > box[2],
        label .. " [" .. table.concat(box, ",") .. "] outside [" .. table.concat(outer, ",") .. "]")
end

verb("bounds", function(args)
    local c = ISChat.instance
    local outer = bounds(c)
    assert(c:getX() == tonumber(args[1]) and c:getY() == tonumber(args[2]) and c:getWidth() == tonumber(args[3])
        and c:getHeight() == tonumber(args[4]), "chat did not reach requested rectangle: " .. table.concat(outer, ","))
    local chip, recipient = widget("BCStreamChip"), widget("BCRecipientField")
    assert(chip:getIsVisible() and recipient:getIsVisible(), "whisper row is incomplete")
    local chipBox, recipientBox = bounds(chip), bounds(recipient)
    local native = c.textEntry.javaObject
    assert(native:isVisible(), "message entry is hidden")
    local entry = bounds(native)
    inside("chip", chipBox, outer)
    inside("recipient", recipientBox, outer)
    inside("UITextBox2", entry, outer)
    assert(chipBox[3] <= recipientBox[1] and recipientBox[3] <= entry[1], "overlapping segments")
    -- The game's text box draws its text `inset` below its top; the field
    -- draws the suggestion and the cut-off name at textY, so the two must be
    -- the same line. (The name has no quote marks to line up.)
    local name = recipient.entry
    assert(name:getY() + name.javaObject:getInset() == recipient.textY, "recipient suggestion and name on different lines")
    assert(name:getY() >= 0 and name:getY() + name:getHeight() <= recipient:getHeight(), "recipient entry leaves its field")
    local frame = native:getFrame()
    if native:getHasFrame() and frame and frame:isVisible() then
        inside("UINineGrid", bounds(frame), entry)
    end
    return "contained " .. table.concat(entry, ",")
end)

verb("shot", function(args)
    local scene = args[1]
    local chip, field = widget("BCStreamChip"), widget("BCRecipientField")
    if chip:isMenuOpen() then chip.menu:close() end
    if field:isPickerOpen() then field.picker:close() end
    ISChat.instance:focus()
    if scene == "stream-menu" then chip:onMouseDown(2, 2)
    elseif scene == "recipient-picker" then field:onMouseDown(field:getWidth() - 1, 2)
    else assert(scene == "composer") end
    local after, signalled = frames + 3, false
    return later(function()
        if frames < after then return end
        assert(ISChat.instance:getIsVisible() and chip:getIsVisible() and field:getIsVisible(), "composer hidden")
        assert(chip:isMenuOpen() == (scene == "stream-menu") and field:isPickerOpen() == (scene == "recipient-picker"),
            "unexpected popup state for " .. scene)
        if not signalled then
            Stagehand.event("bc-shot-ready", {scene = scene})
            signalled = true
        end
        local ack = readLines("bc-shot-" .. scene .. ".txt")
        if ack then
            assert(ack[1] == "captured", "host capture failed")
            return "captured"
        end
    end)
end)

verb("streams", function(args)
    local admin = args[1] == "admin"
    local chat = ISChat.instance
    return later(function()
        local role = getPlayer():getRole()
        if role:hasCapability(Capability.AdminChat) ~= admin or role:hasCapability(Capability.IgnoreChatSlowMode) ~= admin then return end
        if admin and not chat.tabs[2] then return end
        if admin then
            chat.panel:activateView(chat.tabs[2].tabTitle)
            chat:onActivateView()
        end
        local wanted = {say = not admin, yell = not admin, general = not admin, whisper = not admin,
            admin = admin, faction = false, safehouse = false}
        local observed = {}
        for _, row in ipairs(BetterChat.streams()) do observed[row.name] = row.available end
        for stream, allowed in pairs(wanted) do
            assert(observed[stream] == allowed, stream .. " expected " .. tostring(allowed) .. " got " .. tostring(observed[stream]))
        end
        return "role matched"
    end)
end)

-- Observe status text actually drawn by the chat, forwarding every draw unchanged.
local function statusAfterRender(predicate)
    local chat = ISChat.instance
    local original = chat.drawTextRight
    local found
    chat.drawTextRight = function(self, text, ...)
        if predicate(text) then found = text end
        return original(self, text, ...)
    end
    local after = frames + 5
    return later(function()
        if not found and frames < after and getTimestampMs() < pending.untilMs then return end
        chat.drawTextRight = original
        assert(found, "expected composer status was not drawn")
        return found
    end)
end

verb("limit", function()
    layout(1)
    ISChat.instance:focus()
    draft("say", "", "")
    typeText(ISChat.instance.textEntry, string.rep("x", 64))
    return statusAfterRender(function(text) return text == "64/64" end)
end)

verb("slow", function()
    local c = ISChat.instance
    layout(1)
    c:focus()
    draft("say", "", "first probe")
    c.textEntry:onCommandEntered()
    assert(BetterChat.lastResult == "handed-to-game", "first send: " .. tostring(BetterChat.lastResult))
    c:focus()
    typeText(c.textEntry, "second probe")
    -- A second Enter in the same instant would read as a held key's repeat.
    require("BetterChat/UI/Composer").sampleEnter(true)
    c.textEntry:onCommandEntered()
    -- Refused, with the countdown at the message box rather than the game's title countdown.
    assert(BetterChat.lastResult == "slow-mode" and not c.showSlowModeFeedback, "missing slow-mode refusal")
    assert(BetterChat.composition().message == "second probe", "lost rate-limited draft")
    return statusAfterRender(function(text) return tostring(text):match("^[1-9]%d*s$") end)
end)

verb("complete", function()
    local c = ISChat.instance
    assert(not getPlayer():getRole():hasCapability(Capability.AdminChat), "expected ordinary sender")
    layout(3)
    c:focus()
    return later(function()
        local nearby = false
        for _, row in ipairs(BetterChat.roster("Lab [50%")) do
            if row.name == name and (row.sources.nearby or row.sources.scoreboard) then nearby = true end
        end
        if not nearby then return end
        typeText(c.textEntry, '/w "Lab [50%')
        c.textEntry:onOtherKey(Keyboard.KEY_TAB)
        triggerEvent("SwitchChatStream")
        assert(c.textEntry:getInternalText() == '/w "Lab [50%] Friend" ', "Tab produced: " .. c.textEntry:getInternalText())
        assert(BetterChat.composition().recipient == name, "changed recipient")
        return "quoted online account"
    end)
end)

verb("marked", function()
    return later(function()
        for _, tab in ipairs(ISChat.instance.tabs) do
            for _, line in ipairs(tab.chatTextLines) do
                if line:find("Lookout! peer probe", 1, true) then
                    assert(line:find("@ ", 1, true), "received chat line has no mention mark: " .. line)
                    for _, m in ipairs(BetterChat.messages()) do
                        if m.author == "labplayer1" and m.message == "Lookout! peer probe" and m.mention then
                            return "peer line marked"
                        end
                    end
                end
            end
        end
    end)
end)

-- ---------------------------------------------------------------------------
-- Composer row: keyboard, focus, geometry, live names, click to open.
-- Real key presses and clicks come from the host (xdotool on the client's own
-- X display), so these verbs exercise the game's keyboard path, not the widgets.
-- ---------------------------------------------------------------------------
local Composer = require("BetterChat/UI/Composer")
local inputId = 0

local function hostInput(kind, fields, finish)
    inputId = inputId + 1
    local id = inputId
    fields.id = id
    local sent, settle = false, nil
    return later(function()
        if not sent then
            Stagehand.event(kind, fields)
            sent = true
        end
        local ack = readLines("bc-input-" .. id .. ".txt")
        if ack then
            assert(ack[1] == "sent", "host input failed")
            settle = settle or frames + 10
            if frames >= settle then return finish and finish() or "sent" end
        end
    end)
end

verb("keys", function(args)
    -- Stagehand joins a verb's words with underscores ("Down Down" arrives as one word
    -- "Down_Down"); key names have none, so they turn back into spaces.
    return hostInput("bc-keys-ready", {keys = (table.concat(args, " "):gsub("_", " "))})
end)

-- The text box that has the keyboard right now, and its name.
local function focusedEntry()
    local field = widget("BCRecipientField")
    if field:isPickerOpen() and field.picker.search:isFocused() then return field.picker.search, "search" end
    local box = Composer.focusedBox()
    if box == "name" then return field.entry, box end
    if box == "message" then return ISChat.instance.textEntry, box end
    if box == "stream" then return widget("BCStreamChip").sink, box end
end

-- Type letters with real key presses and require them to arrive: into the box
-- appended to what it held, or (argument "replace") replacing it, as typing over a
-- selected name must. The player must not have moved either: a letter that
-- reached the game instead of the box would be a leak.
verb("type", function(args)
    local text = args[1]
    local entry, box = focusedEntry()
    assert(entry, "no box has the keyboard")
    local before, stream0 = entry:getInternalText(), BetterChat.composition().stream
    local player = getPlayer()
    local x0, y0 = player:getX(), player:getY()
    local keys = {}
    for ch in text:gmatch(".") do keys[#keys + 1] = ch end
    return hostInput("bc-keys-ready", {keys = table.concat(keys, " ")}, function()
        assert(math.abs(player:getX() - x0) < 0.05 and math.abs(player:getY() - y0) < 0.05,
            "the player moved while typing: the letters reached the game")
        local got = entry:getInternalText()
        if box == "stream" then
            assert(BetterChat.composition().stream == (args[2] or stream0), "the stream box did not take the letter")
        elseif args[2] == "replace" then
            assert(got == text, "typing did not replace the selection: [" .. tostring(got) .. "] was [" .. before .. "]")
        else
            assert(got == before .. text, "the box held [" .. tostring(got) .. "], expected [" .. before .. text .. "]")
        end
        return "typed by real keys"
    end)
end)

local function focusCount()
    local chip, field = widget("BCStreamChip"), widget("BCRecipientField")
    local n = 0
    if chip.sink:isFocused() then n = n + 1 end
    if field.entry:isFocused() then n = n + 1 end
    if ISChat.instance.textEntry:isFocused() then n = n + 1 end
    if field:isPickerOpen() and field.picker.search:isFocused() then n = n + 1 end
    return n
end

-- Read the composer state; each argument key=value (underscores stand for
-- spaces) must hold, e.g. `bc-state stream=whisper box=name focused=1`.
verb("state", function(args)
    local field = widget("BCRecipientField")
    local d = BetterChat.composition()
    local state = {
        stream = d.stream, recipient = d.recipient, message = d.message,
        box = tostring(Composer.focusedBox()), focused = tostring(focusCount()),
        chatfocus = tostring(ISChat.focused), name = field.entry:getInternalText(),
        ghost = tostring(field.ghost),
        note = tostring(field.note),
    }
    local focusedText = focusedEntry()
    state.menu = tostring(widget("BCStreamChip"):isMenuOpen())
    local chipMenu = widget("BCStreamChip").menu
    state.selected = tostring(chipMenu and chipMenu.selected)
    state.caret = focusedText and tostring(focusedText:getCursorPos()) or "nil"
    state.len = focusedText and tostring(#focusedText:getInternalText()) or "nil"
    local text = string.format("stream=%s recipient=[%s] message=[%s] box=%s focused=%s chatfocus=%s name=[%s] ghost=[%s] raw=%s/%s/%s",
        state.stream, state.recipient, state.message, state.box, state.focused, state.chatfocus, state.name, state.ghost,
        tostring(widget("BCStreamChip").sink:isFocused()), tostring(field.entry:isFocused()),
        tostring(ISChat.instance.textEntry:isFocused())) .. " caret=" .. state.caret .. "/" .. state.len .. " menu=" .. state.menu
        .. " selected=" .. tostring(widget("BCStreamChip").menu and widget("BCStreamChip").menu.selected)
    for _, arg in ipairs(args) do
        local key, op, value = arg:match("^(%w+)(!?=)(.*)$")
        assert(key and state[key] ~= nil, "bad state check " .. arg)
        local want = value:gsub("_", " ")
        if op == "=" then
            assert(state[key] == want, key .. " expected [" .. want .. "] in: " .. text)
        else
            assert(state[key] ~= want, key .. " must not be [" .. want .. "] in: " .. text)
        end
    end
    return "state ok: " .. text
end)

-- The roster the lab controls: nobody else is online in the one-client suite,
-- so names are injected and the game's own polling is switched off.
local ROSTER = {["Luca Zat"] = true, ["Bob Smith"] = true, Blueberry = true,
    ["Lab [50%] Friend"] = true, ["Zed Carter"] = true}
-- With `board`, the same names also arrive as a fresh scoreboard reply (a role
-- that may see who is connected), so a name outside them is known to be offline.
local function setRoster(names, board)
    local now = getTimestampMs()
    local set = {}
    for name in pairs(names) do set[name] = now end
    BetterChat.refreshRoster = function() end
    BetterChat.snapshot("nearby", set)
    local reply = {}
    if board then
        for name in pairs(names) do reply[name] = now end
    end
    BetterChat.snapshot("scoreboard", reply)
end

verb("roster", function(args)
    setRoster(ROSTER, args[1] == "board")
    return "roster set" .. (args[1] == "board" and " with a scoreboard reply" or "")
end)

verb("reset", function(args)
    layout(tonumber(args[2]) or 1)
    local c = ISChat.instance
    c:focus()
    draft(args[1] or "say", "", "")
    Composer.focusBox("message")
    -- The arrow keys act once the caret has rested a few frames at an edge.
    local target = frames + 8
    return later(function()
        if frames >= target then return "ready" end
    end)
end)

-- A fresh frame count to wait on.
local function afterFrames(n)
    local target = frames + n
    return later(function() if frames >= target then return "drawn" end end)
end

verb("wait", function(args) return afterFrames(tonumber(args[1]) or 4) end)
-- The "Player offline" note lasts 3 s, shorter than a real key press takes in the lab,
-- so `bc-notewatch` records it as it happens: what the box said when the note went up
-- (and a capture of it one drawn frame later), and when the note ended, and
-- whether the box held typed text then. `bc-note timer|typing` checks the record.
local note
verb("notewatch", function(args)
    local field = widget("BCRecipientField")
    note = {capture = args[1]}
    if not field.labNoteWrapped then
        field.labNoteWrapped = true
        local warn, done = field.warnOffline, field.endWarning
        field.warnOffline = function(self, ...)
            warn(self, ...)
            if note and not note.shownAt then
                note.shown, note.shownAt, note.drawAfter = self.note, getTimestampMs(), frames + 1
            end
        end
        field.endWarning = function(self, ...)
            local was = self.note
            done(self, ...)
            if was and note and note.shownAt and not note.endedAt then
                note.endedAt, note.ended = getTimestampMs(), tostring(self.note)
                note.typed = self.entry:getInternalText() or ""
            end
        end
        Events.OnPostUIDraw.Add(function()
            if note and note.capture and note.drawAfter and frames >= note.drawAfter and not note.signalled then
                note.signalled = true
                Stagehand.event("bc-shot-ready", {scene = note.capture})
            end
        end)
    end
    return "watching"
end)

verb("note", function(args)
    local how = args[1]
    return later(function()
        if not (note and note.endedAt) then return end
        if note.capture and not readLines("bc-shot-" .. note.capture .. ".txt") then return end
        local elapsed = note.endedAt - note.shownAt
        local text = string.format("shown=[%s] ended=[%s] after=%d ms typed=[%s]", tostring(note.shown),
            tostring(note.ended), elapsed, note.typed)
        assert(note.shown == "Player offline" and note.ended == "nil", text)
        if how == "timer" then
            assert(elapsed >= 3000 and note.typed == "", "not the timer: " .. text)
        else
            assert(elapsed < 3000 and note.typed ~= "", "not typing: " .. text)
        end
        return "note ok: " .. text
    end)
end)

-- Wait out a span of the game's clock: `bc-waitms <ms>`.
verb("waitms", function(args)
    local target = getTimestampMs() + (tonumber(args[1]) or 1000)
    return later(function()
        if getTimestampMs() >= target then return "waited" end
    end)
end)

local geomBase = {}
verb("geom", function()
    local c = ISChat.instance
    local chip, field = widget("BCStreamChip"), widget("BCRecipientField")
    local native = c.textEntry.javaObject
    local right = c:getAbsoluteX() + c:getWidth() - (c.inset or 2)
    local row, chipBox = bounds(native), bounds(chip)
    local textBottom = c.chatText:getAbsoluteY() + c.chatText:getHeight()
    local panelBottom = c.panel:getAbsoluteY() + c.panel:getHeight()
    assert(row[3] <= right + 1, "the row runs past the right edge: " .. row[3] .. " > " .. right)
    assert(chipBox[1] >= c:getAbsoluteX(), "the row starts left of the chat")
    local detail = string.format(" [chatText y=%d h=%d panel y=%d h=%d entry y=%d h=%d window h=%d]",
        c.chatText:getAbsoluteY(), c.chatText:getHeight(), c.panel:getAbsoluteY(), c.panel:getHeight(),
        native:getAbsoluteY(), native:getHeight(), c:getHeight())
    assert(textBottom <= row[2], string.format("chat text bottom %d is below the row top %d", textBottom, row[2]) .. detail)
    assert(panelBottom <= row[2], string.format("chat panel bottom %d is below the row top %d", panelBottom, row[2]) .. detail)
    -- The stream box keeps one width for a given chat width (it is shorter in a narrow chat).
    local chipKey = "chip" .. c:getWidth()
    geomBase[chipKey] = geomBase[chipKey] or chip:getWidth()
    assert(chip:getWidth() == geomBase[chipKey], "the stream box changed width: " .. chip:getWidth() .. " vs " .. geomBase[chipKey])
    local nameW = "-"
    if field:getIsVisible() then
        local recipientBox = bounds(field)
        assert(chipBox[3] <= recipientBox[1] and recipientBox[3] <= row[1], "overlapping segments")
        geomBase[c:getWidth()] = geomBase[c:getWidth()] or field:getWidth()
        assert(field:getWidth() == geomBase[c:getWidth()], "the name box changed width: " .. field:getWidth())
        nameW = field:getWidth()
        -- Never starved: at least the start of a name shows, however narrow the chat.
        assert(nameW >= field:minWidth(), "the name box is too narrow to read: " .. nameW)
        -- and what it draws shows the start of the name, not only an ellipsis.
        local typed = field.entry:getInternalText() or ""
        if #typed >= 3 then
            local shown = field:visibleName()
            local letters = shown:gsub("%.%.%.$", "")
            assert(#letters >= 2 and typed:sub(1, #letters) == letters,
                "the name box draws [" .. shown .. "] for [" .. typed .. "]")
        end
        -- the message box ends inside the chat
        assert(row[3] <= right + 1, "the message box runs past the chat")
    end
    return string.format("geometry ok stream=%s chip=%d name=%s message=%d..%d rowTop=%d textBottom=%d gap=%d",
        BetterChat.composition().stream, chip:getWidth(), tostring(nameW), row[1], row[3], row[2], textBottom, row[2] - textBottom)
        .. detail
end)

-- Capture the screen as it is, under a name the host knows.
verb("snap", function(args)
    local scene = args[1]
    local after, signalled = frames + 4, false
    return later(function()
        if frames < after then return end
        if not signalled then
            Stagehand.event("bc-shot-ready", {scene = scene})
            signalled = true
        end
        local ack = readLines("bc-shot-" .. scene .. ".txt")
        if ack then
            assert(ack[1] == "captured", "host capture failed")
            return "captured"
        end
    end)
end)

-- Where to click for each part of the row, in screen coordinates.
local function point(which)
    local c = ISChat.instance
    local chip, field = widget("BCStreamChip"), widget("BCRecipientField")
    local entry = c.textEntry.javaObject
    if which == "stream" then
        return chip:getAbsoluteX() + 12, chip:getAbsoluteY() + math.floor(chip:getHeight() / 2)
    elseif which == "name" then
        return field:getAbsoluteX() + 12, field:getAbsoluteY() + math.floor(field:getHeight() / 2)
    elseif which == "picker" then
        return field:getAbsoluteX() + field:getWidth() - 8, field:getAbsoluteY() + math.floor(field:getHeight() / 2)
    elseif which == "nametext" then
        return field:getAbsoluteX() + 4 + 2 + 20, field:getAbsoluteY() + math.floor(field:getHeight() / 2)
    elseif which == "lock" then
        return c.lockButton:getAbsoluteX() + math.floor(c.lockButton:getWidth() / 2),
            c.lockButton:getAbsoluteY() + math.floor(c.lockButton:getHeight() / 2)
    elseif which == "close" then
        return c.closeButton:getAbsoluteX() + math.floor(c.closeButton:getWidth() / 2),
            c.closeButton:getAbsoluteY() + math.floor(c.closeButton:getHeight() / 2)
    elseif which == "clear" then
        return field:getAbsoluteX() + field:getWidth() - 18 - 7, field:getAbsoluteY() + math.floor(field:getHeight() / 2)
    elseif which == "world" then
        -- Open ground right of and below the chat, away from the hotbar and the side buttons.
        return 640, 420
    elseif which == "inventory" then
        -- The title bar of the game's inventory window, at the top of the screen.
        return 250, 8
    elseif which == "hotbar" then
        -- The first slot of the game's hotbar, at the bottom.
        return 330, 560
    end
    return entry:getAbsoluteX() + 30, entry:getAbsoluteY() + math.floor(entry:getHeight() / 2)
end

-- Which elements the game says the pointer is over right now.
local function overList()
    local c = ISChat.instance
    local chip, field = widget("BCStreamChip"), widget("BCRecipientField")
    local over = {}
    local function check(name, el)
        local ok, hit = pcall(function() return el:isMouseOver() end)
        if ok and hit then over[#over + 1] = name end
    end
    check("chip", chip)
    check("name", field)
    check("nameEntry", field.entry)
    check("messageEntry", c.textEntry.javaObject)
    check("chatText", c.chatText)
    check("panel", c.panel)
    check("window", c)
    for _, child in pairs(c.children) do
        if child.Type == "ISPanel" and child:getIsVisible() and child:getWidth() > 100
            and child:getHeight() < 60 and child:getY() > 100 then
            check("catcher?", child)
        end
    end
    return table.concat(over, ",") .. " game pointer=" .. tostring(getMouseX()) .. "," .. tostring(getMouseY())
        .. " chatfocus=" .. tostring(ISChat.focused)
end

verb("click", function(args)
    local x, y = point(args[1])
    -- Report what the pointer was over just before the click as well as after it.
    local before
    return hostInput("bc-click-ready", {x = x, y = y}, function()
        return "clicked " .. args[1] .. " at " .. x .. "," .. y .. " over " .. overList()
    end)
end)

-- Click a row of the open picker by name, as a player's mouse would.
verb("clickrow", function(args)
    local field = widget("BCRecipientField")
    local popup = field.picker.popup
    for i, row in ipairs(popup.rows) do
        if row.username == args[1]:gsub("_", " ") then
            local rh = popup:rowHeight()
            local x = popup:getAbsoluteX() + 20
            local y = popup:getAbsoluteY() + 1 + popup.headerHeight + (i - popup.scroll - 1) * rh + math.floor(rh / 2)
            return hostInput("bc-click-ready", {x = x, y = y})
        end
    end
    error("picker has no row for " .. args[1]:gsub("_", " "))
end)

-- Keys the game handed to Lua's key handlers (it does not while a text box has the keyboard),
-- and where the player stands: together they show whether the game has the keyboard back.
local KEYS_SEEN = {}
Events.OnKeyPressed.Add(function(key) KEYS_SEEN[#KEYS_SEEN + 1] = key end)
local MARK = nil

verb("keymark", function()
    KEYS_SEEN = {}
    local p = getPlayer()
    MARK = {x = p:getX(), y = p:getY()}
    return "marked at " .. string.format("%.2f,%.2f", MARK.x, MARK.y)
end)

-- Hold one key for a few seconds, long enough to walk.
verb("holdkey", function(args)
    return hostInput("bc-keys-ready", {keys = args[1], hold = tonumber(args[2]) or 3})
end)

verb("keyseen", function(args)
    local want = Keyboard["KEY_" .. args[1]]
    assert(want, "unknown key " .. tostring(args[1]))
    local seen = false
    for _, key in ipairs(KEYS_SEEN) do
        if key == want then seen = true end
    end
    local p = getPlayer()
    local moved = math.abs(p:getX() - MARK.x) + math.abs(p:getY() - MARK.y)
    local text = string.format("seen=%s moved=%.2f focused=%s chatfocus=%s", tostring(seen), moved,
        tostring(focusCount()), tostring(ISChat.instance and ISChat.focused))
    if args[2] == "no" then
        assert(not seen, "the game got " .. args[1] .. " while a box had the keyboard: " .. text)
        return "keys ok: " .. text
    end
    assert(seen, "the game never got " .. args[1] .. ": " .. text)
    assert(moved > 0.05, "the player did not move: " .. text)
    return "keys ok: " .. text
end)

-- Whether a row of the open picker lies below the chat window (a click on it is outside it).
verb("pickerbelow", function(args)
    local c = ISChat.instance
    local popup = widget("BCRecipientField").picker.popup
    assert(popup:isOpen(), "the picker is not open")
    local chatBottom = c:getAbsoluteY() + c:getHeight()
    local want = args[1]:gsub("_", " ")
    for i, row in ipairs(popup.rows) do
        if row.username == want then
            local rh = popup:rowHeight()
            local y = popup:getAbsoluteY() + 1 + popup.headerHeight + (i - popup.scroll - 1) * rh + math.floor(rh / 2)
            assert(y > chatBottom, "the row is at " .. y .. ", inside the chat ending at " .. chatBottom)
            return "below: row at " .. y .. ", chat ends at " .. chatBottom
        end
    end
    error("picker has no row for " .. want)
end)

verb("unfocus", function()
    ISChat.instance:unfocus()
    return afterFrames(6)
end)

verb("setdraft", function(args)
    -- "-" stands for an empty recipient; underscores stand for spaces.
    local recipient = (args[2] and args[2] ~= "-") and args[2]:gsub("_", " ") or ""
    draft(args[1], recipient, args[3] and args[3]:gsub("_", " ") or "")
    return afterFrames(4)
end)

-- Names leave while a suggestion or the picker shows them: the UI must follow.
verb("leave", function(args)
    local gone = args[1]:gsub("_", " ")
    local names = {}
    for name in pairs(ROSTER) do
        if name ~= gone then names[name] = true end
    end
    setRoster(names)
    local field = widget("BCRecipientField")
    return later(function()
        if args[2] == "picker" then
            for _, row in ipairs(field.picker.popup.rows) do
                if row.username == gone then return end
            end
            return "picker follows " .. gone .. " leaving"
        end
        if not field.ghost then return "suggestion follows " .. gone .. " leaving" end
    end)
end)

verb("join", function()
    setRoster(ROSTER)
    return afterFrames(2)
end)

verb("picker", function(args)
    local field = widget("BCRecipientField")
    if args[1] == "rows" then
        local seen = {}
        for _, row in ipairs(field.picker.popup.rows) do
            if row.username then seen[#seen + 1] = row.username end
        end
        return "rows " .. table.concat(seen, "|")
    end
    return "picker open=" .. tostring(field:isPickerOpen())
end)

-- The boxes follow the real chat box's opacity and its font-size choice live.
verb("follow", function()
    local c = ISChat.instance
    local chip, field = widget("BCStreamChip"), widget("BCRecipientField")
    local oldMin, oldMax = c.minOpaque, c.maxOpaque
    ISChat.onMinOpaqueChange(c, 0.25)
    ISChat.onMaxOpaqueChange(c, 0.75)
    -- The right-click menu's own handler: it sets chatFont and rebuilds the chat text.
    local oldSize = c.chatFont
    ISChat.onFontSizeChange(c, "large")
    local after = frames + 4
    return later(function()
        if frames < after then return end
        local vanilla = c.textEntry.backgroundColor.a
        local ok = math.abs(chip.bcAlpha - vanilla) < 0.001 and math.abs(field.bcAlpha - vanilla) < 0.001
        local large = chip:font() == UIFont.Large and field.entry.font == UIFont.Large
        ISChat.onFontSizeChange(c, "small")
        local small = frames >= after and chip:font() == UIFont.Small
        ISChat.onMinOpaqueChange(c, oldMin)
        ISChat.onMaxOpaqueChange(c, oldMax)
        ISChat.onFontSizeChange(c, oldSize)
        assert(ok, "box alpha " .. tostring(chip.bcAlpha) .. " vs real entry " .. tostring(vanilla))
        assert(large, "boxes do not follow the chat's font-size choice (large)")
        assert(small, "boxes do not follow the chat's font-size choice (small)")
        return string.format("follows opacity %.2f and the font size choice", vanilla)
    end)
end)

-- A name too long for its box is cut with an ellipsis while unfocused.
verb("longname", function()
    local long = "A Very Long Account Name That Cannot Possibly Fit"
    draft("whisper", long, "")
    Composer.focusBox("message")
    local field = widget("BCRecipientField")
    return later(function()
        if frames < 6 or not field.cut then return end
        return "name cut, entry hidden=" .. tostring(not field.entry:getIsVisible())
    end)
end)

verb("tabpage", function(args)
    local c = ISChat.instance
    c.panel:activateView(c.tabs[tonumber(args[1])].tabTitle)
    c:onActivateView()
    return afterFrames(4)
end)

verb("aftersend", function(args)
    local page = optionPage()
    page:getOption("afterSend"):setValue(args[1] == "keep" and 2 or 1)
    page:apply()
    return "after send " .. args[1] .. " keep=" .. tostring(BetterChat.keepOpen())
end)

verb("sent", function(args)
    local count = #BetterChat.history(args[1])
    return "sent " .. args[1] .. " count=" .. count .. " last=" .. tostring(BetterChat.lastResult)
end)

verb("layoutmid", function(args)
    layout(tonumber(args[1]))
    return afterFrames(6)
end)

-- Which elements the game says the pointer is over after a real mouse move to
-- one part of the row (no click). Shows what sits on top of what.
verb("hover", function(args)
    local x, y = point(args[1])
    return hostInput("bc-click-ready", {x = x, y = y, move_only = 1}, function()
        return "pointer at " .. x .. "," .. y .. " over " .. overList()
    end)
end)

-- Give the keyboard to a box, as the composer's own paths do.
verb("focus", function(args)
    ISChat.instance:focus()
    Composer.focusBox(args[1], args[2])
    return afterFrames(6)
end)

-- A held key with auto-repeat on, as a player holding it down would produce.
verb("hold", function(args)
    return hostInput("bc-keys-ready", {keys = args[1], repeat_on = 1, hold = tonumber(args[2]) or 1.8})
end)

verb("lockstate", function()
    local c = ISChat.instance
    return "locked=" .. tostring(c.locked) .. " focused=" .. tostring(ISChat.focused)
end)

-- Word-wise editing: `bc-wset <message|name|search> <text> <caret|start|end>` gives the keyboard
-- to that box (the search box is the open picker's) and puts the text and caret in it;
-- underscores stand for spaces. `bc-wexpect <text> <caret>` requires the box that has the
-- keyboard to hold that text with the caret there.
verb("wset", function(args)
    -- "-" stands for no text.
    local which, text, caret = args[1], args[2] ~= "-" and (args[2] or ""):gsub("_", " ") or "", args[3] or "end"
    local entry
    if which == "search" then
        entry = widget("BCRecipientField").picker.search
        assert(entry:isFocused(), "the picker's search box has no keyboard")
    else
        ISChat.instance:focus()
        Composer.focusBox(which)
        entry = focusedEntry()
    end
    typeText(entry, text)
    entry:setCursorPos(caret == "start" and 0 or caret == "end" and #text or tonumber(caret))
    return afterFrames(8)
end)

-- Real key presses held for a given number of seconds: `bc-wkeys <seconds> <keys>`. The game
-- reads a key's state at the frame that handles it, so a press shorter than a slow frame (the
-- lab's can take seconds when the machine is busy) is seen as no press at all; the word keys
-- use a long hold so a modifier and its key are both still down in that frame. The word keys
-- also need the modifier down at two looks before the key, so it leads by 3 s.
verb("wkeys", function(args)
    local hold = tonumber(args[1])
    table.remove(args, 1)
    return hostInput("bc-keys-ready", {keys = (table.concat(args, " "):gsub("_", " ")), hold = hold, lead = 3})
end)

verb("wexpect", function(args)
    local entry = assert(focusedEntry(), "no box has the keyboard")
    local text = args[1] ~= "-" and (args[1] or ""):gsub("_", " ") or ""
    local got, caret = entry:getInternalText(), entry:getCursorPos()
    assert(got == text and caret == tonumber(args[2]),
        "expected [" .. text .. "] caret " .. args[2] .. ", the box holds [" .. got .. "] caret " .. caret)
    return "words ok: [" .. got .. "] caret " .. caret
end)

-- The word keys decide from how far apart the game's looks at the keyboard are: a press that
-- could fall between two of them unseen rules the evidence out (45 ms, so below about 22 frames
-- a second Ctrl+arrows go one character). The lab's own frames take seconds, so on the game's
-- clock every word key falls back, which the first steps of the suite check. `bc-wclock frames`
-- then lends the word keys (and only them: replacing the game's clock stalls Stagehand) a clock
-- that counts 16 ms per look at the keyboard, as a 60 fps game would see it, for the rest; the
-- lab's keys are held for seconds, so no press can hide in a gap here. `bc-wclock real` takes
-- it back.
local looks, counting = 0, false
verb("wclock", function(args)
    local WordKeys = require("BetterChat/UI/WordKeys")
    if args[1] == "frames" then
        if not counting then
            counting = true
            local poll = WordKeys.poll
            WordKeys.poll = function(...)
                looks = looks + 1
                return poll(...)
            end
        end
        WordKeys.setClock(function() return looks * 16 end)
    else
        WordKeys.setClock(nil)
    end
    return "clock " .. args[1]
end)
