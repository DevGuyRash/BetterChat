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
    -- draws the quotes at textY, so the two must be the same line.
    local name = recipient.entry
    assert(name:getY() + name.javaObject:getInset() == recipient.textY, "recipient quotes and name on different lines")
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
    c.textEntry:onCommandEntered()
    assert(BetterChat.lastResult == "slow-mode" and c.showSlowModeFeedback, "missing slow-mode refusal")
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
