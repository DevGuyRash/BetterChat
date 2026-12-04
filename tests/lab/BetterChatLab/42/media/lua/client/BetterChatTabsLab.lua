-- Lab verbs for the stream-tabs layout. Lines come in two ways: fake messages
-- fired through the game's own OnAddMessage event (so vanilla's addLineInChat
-- and the mod's listeners run, with a chat type the test chooses), and real
-- lines from the second ordinary player. Clicks are real mouse clicks on the
-- lab's private display (the host runs xdotool), and keys are the existing
-- bc-keys and bc-type verbs.
local readLines = Stagehand.readLines

local function verb(id, fn)
    Stagehand.register("bc-tabs-" .. id, fn)
end

local Tabs = require("BetterChat/Tabs")
local StreamTabs = require("BetterChat/UI/StreamTabs")
local View = require("BetterChat/UI/View")
local Scroll = require("BetterChat/UI/Scroll")
local History = require("BetterChat/UI/History")

local frames = 0
Events.OnPostUIDraw.Add(function() frames = frames + 1 end)
local pending
local function later(probe)
    pending = {seq = Stagehand.current, probe = probe, untilMs = getTimestampMs() + 60000}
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
    return later(function() if frames >= target then return answer and answer() or "drawn" end end)
end

local function page() return assert(PZAPI.ModOptions:getOptions("BetterChat"), "missing BetterChat options") end

local function setOption(id, value)
    local p = page()
    p:getOption(id):setValue(value)
    p:apply()
end

local CHOICES = {"all", "say", "yell", "whisper", "faction", "safehouse", "general", "admin"}

local function setShown(ids)
    local want = {}
    for id in ids:gmatch("[^,]+") do want[id] = true end
    local p = page()
    local opt = p:getOption("tabsShown")
    for i, id in ipairs(CHOICES) do opt:setValue(i, want[id] == true) end
    p:apply()
end

local function chat() return ISChat.instance end
local function strip() return StreamTabs.state() end

local function bounds(el)
    local x, y = el:getAbsoluteX(), el:getAbsoluteY()
    return {x, y, x + el:getWidth(), y + el:getHeight()}
end

local function widget(kind)
    for _, child in pairs(chat().children) do
        if child.Type == kind then return child end
    end
    error("missing chat child " .. kind)
end

-- A message as the game hands one to its listeners, with a chat type the test chooses
-- ("radio" and "" are types no stream tab shows). Each line carries its kind between
-- tildes, so a view's rows can be checked for strays.
local function message(kind, author, text)
    local m = {}
    local body = "~" .. kind .. "~ " .. text
    function m:getText() return body end
    function m:getTextWithPrefix() return "[00:00] " .. author .. ": " .. body end
    function m:setText(t) body = t end
    function m:getAuthor() return author end
    function m:getChat()
        if kind == "" then return nil end
        return {getType = function() return kind end}
    end
    function m:isServerAlert() return false end
    function m:isLocal() return false end
    function m:isServerAuthor() return false end
    function m:isFromDiscord() return false end
    return m
end

local function shown()
    return History.shown(chat())
end

local original
local noted
-- Place the chat and remember where the vanilla panel sits with the layout off.
verb("place", function()
    local c = chat()
    c:setX(20)
    c:setY(40)
    c:setWidth(520)
    c:setHeight(360)
    return afterFrames(6, function()
        local base = c.chatText
        original = {y = base:getAbsoluteY(), h = base:getHeight()}
        return "placed y=" .. original.y .. " h=" .. original.h
    end)
end)

-- Settings for the suite (follow off or on, every tab on, the default order) with the Segmented
-- layout, sending to Say; the Stream tabs layout is turned on by its own step.
verb("setup", function(args)
    local c = chat()
    page():getOption("keptLines"):setValue(4)
    page():getOption("tabsOrder"):setValue("")
    setShown("all,say,yell,whisper,faction,safehouse,general,admin")
    setOption("tabsFollow", args[1] == "1")
    setOption("layout", 1)
    c:focus()
    assert(BetterChat.setComposition({stream = "say", recipient = "", message = ""}))
    return afterFrames(6, function() return "ready" end)
end)

-- Fake lines: kind author count text. The text gets the number after it.
verb("deliver", function(args)
    local kind, author, count, text = args[1], args[2], tonumber(args[3]), (args[4] or "line"):gsub("_", " ")
    if kind == "none" then kind = "" end
    local tab = tonumber(args[5] or 0)
    for i = 1, count do
        triggerEvent("OnAddMessage", message(kind, author, text .. (count > 1 and (" " .. i) or "")), tab)
    end
    -- The reader of the vanilla panel is at its newest line, as a player who has not scrolled is (the
    -- chat was resized after its first lines, which vanilla does not scroll for).
    local base = chat().chatText
    if base and not base.bcCovered and not base.bcHold then
        base:setYScroll(-10000)
    end
    return afterFrames(3, function() return "delivered " .. count end)
end)

local function describe()
    local s = strip()
    local ids = {}
    for _, tab in ipairs(s.list or {}) do ids[#ids + 1] = tab.id end
    local d = BetterChat.composition()
    local view = shown()
    local base = chat().chatText
    return string.format("active=%s tabs=%s stream=%s recipient=[%s] chip=%s lines=%d held=%d base[y=%d h=%d rows=%d hold=%s grown=%s]",
        tostring(StreamTabs.active()), table.concat(ids, ","), d.stream, d.recipient, tostring(widget("BCStreamChip"):getIsVisible()),
        #view.chatTextLines, #view.chatMessages, base:getYScroll(), base:getScrollHeight(), #base.chatTextLines,
        tostring(base.bcHold), tostring(base.bcGrown))
end

local function chipNames()
    local out = {}
    local s = strip()
    for _, chip in ipairs(s.chips and s.chips.placed or {}) do out[#out + 1] = chip.partner or "..." end
    return table.concat(out, ",")
end

-- key=value checks over what the strip and the view on show are doing now.
-- only=<kind>: every painted row of the view on show is of that kind and there is at least one.
-- unseen=<tab>:<n>[m]: that tab's unseen count (m: with a mention). lines=held: all held lines painted.
verb("expect", function(args)
    return afterFrames(4, function()
        local c = chat()
        local s = strip()
        local d = BetterChat.composition()
        local view = shown()
        local text = describe()
        for _, arg in ipairs(args) do
            local key, value = arg:match("^([%w]+)=(.*)$")
            assert(key, "bad check " .. arg)
            value = value:gsub("_", " ")
            if key == "active" then
                assert(tostring(StreamTabs.active()) == value, "active is " .. tostring(StreamTabs.active()) .. ": " .. text)
            elseif key == "tabs" then
                local ids = {}
                for _, tab in ipairs(s.list) do ids[#ids + 1] = tab.id end
                assert(table.concat(ids, ",") == value, "tabs are " .. table.concat(ids, ",") .. ": " .. text)
            elseif key == "stream" then
                assert(d.stream == value, "stream is " .. d.stream .. ": " .. text)
            elseif key == "recipient" then
                assert(d.recipient == value, "recipient is [" .. d.recipient .. "]: " .. text)
            elseif key == "chip" then
                assert(tostring(widget("BCStreamChip"):getIsVisible()) == value, "chip visible " .. text)
            elseif key == "name" then
                assert(tostring(widget("BCRecipientField"):getIsVisible()) == value, "name box visible " .. text)
            elseif key == "covered" then
                assert(tostring(view.bcView == true and not c.chatText:getIsVisible()) == value, "covered? " .. text)
            elseif key == "views" then
                assert(View.count() == tonumber(value), "views " .. View.count() .. ": " .. text)
            elseif key == "only" then
                -- Every held message is of that kind by the game's chat type (the real lines carry no
                -- marker of their own), and the rows that carry the lab's marker agree.
                local stream = value == "shout" and "yell" or value
                assert(#view.chatTextLines > 0, "no rows: " .. text)
                for _, m in ipairs(view.chatMessages) do
                    assert(View.streamOf(m) == stream, "a held message of another stream: " .. m:getText())
                end
                for _, row in ipairs(view.chatTextLines) do
                    local marked = row:match("~(%w*)~")
                    assert(not marked or marked == value, "a row of another kind in the " .. value .. " view: " .. row)
                end
            elseif key == "lines" then
                local want = value == "held" and #view.chatMessages or tonumber(value)
                assert(#view.chatTextLines == want, "painted rows " .. #view.chatTextLines .. ": " .. text)
            elseif key == "held" then
                local want = value == "noted" and noted or tonumber(value)
                assert(#view.chatMessages == want, "held " .. #view.chatMessages .. " vs " .. tostring(want) .. ": " .. text)
            elseif key == "message" then
                assert(d.message == value, "message is [" .. d.message .. "]: " .. text)
            elseif key == "focused" then
                assert(tostring(ISChat.focused) == value, "chat focused is " .. tostring(ISChat.focused) .. ": " .. text)
            elseif key == "unseen" then
                local tab, n, mention = value:match("^(%w+):(%d+)(m?)$")
                local got, gotMention = Tabs.unseen(s.unread, c.chatText.tabID, tab)
                assert(got == tonumber(n) and gotMention == (mention == "m"), "unseen " .. tab .. " is " .. got .. tostring(gotMention) .. ": " .. text)
            elseif key == "count" then
                -- count=<tab>:<text the tab draws>, or :none.
                local tab, want = value:match("^(%w+):(.*)$")
                local got = "none"
                for i, t in ipairs(s.list) do
                    if t.id == tab then got = s.counts[i] or "none" end
                end
                assert(got == want, "count " .. tab .. " is " .. got .. ": " .. text)
            elseif key == "chips" then
                assert(chipNames() == value, "chips are [" .. chipNames() .. "]: " .. text)
            elseif key == "chipcount" then
                assert(#(s.chips and s.chips.placed or {}) == tonumber(value), "chips " .. chipNames())
            else
                error("unknown check " .. key)
            end
        end
        return "state ok: " .. text
    end)
end)

-- Which view holds a message containing the text: the streams of the views that do.
verb("where", function(args)
    local text = args[1]:gsub("_", " ")
    local base = chat().chatText
    local kind
    for _, m in ipairs(base.chatMessages) do
        if m:getText():find(text, 1, true) then kind = View.streamOf(m) or "none" end
    end
    assert(kind, "no vanilla line holds " .. text)
    local inViews = {}
    for _, tab in ipairs(History.tabs(chat())) do
        if tab.bcView then
            for _, m in ipairs(tab.chatMessages) do
                if m:getText():find(text, 1, true) then inViews[#inViews + 1] = tab.bcStream end
            end
        end
    end
    table.sort(inViews)
    return "stream=" .. kind .. " views=" .. table.concat(inViews, ",")
end)

-- A real click at the middle of a tab (a stream id or all) or of a conversation chip (chip:<name>).
verb("click", function(args)
    -- The player has the chat open when they click, unless the step says it is faded.
    local wasFocused = ISChat.focused
    if args[2] ~= "faded" and not wasFocused then
        chat():focus()
    end
    local s = strip()
    local w = s.widget
    local target = args[1]
    local x, y
    local row = 0
    local height = w:getHeight()
    local rows = s.chips and 2 or 1
    local h = height / rows
    if target:sub(1, 5) == "chip:" then
        local name = target:sub(6):gsub("_", " ")
        for _, chip in ipairs(s.chips.placed) do
            if chip.partner == name then x = chip.x + chip.w / 2 end
        end
        assert(x, "no chip for " .. name)
        row = 1
    else
        for i, tab in ipairs(s.list) do
            if tab.id == target then x = s.place[i].x + s.place[i].w / 2 end
        end
        assert(x, "no tab " .. target)
    end
    y = w:getAbsoluteY() + row * h + h / 2
    x = math.floor(w:getAbsoluteX() + x)
    y = math.floor(y)
    local n = frames
    Stagehand.event("bc-pointer-ready", {action = "click", x = x, y = y, n = n})
    local settled
    return later(function()
        local ack = readLines("bc-pointer-" .. n .. ".txt")
        if not ack then return end
        assert(ack[1] == "done", "host click failed")
        settled = settled or frames + 6
        if frames < settled then return end
        return "clicked " .. target .. " at " .. x .. "," .. y .. " wasfocused=" .. tostring(wasFocused) .. " " .. describe()
    end)
end)

verb("stream", function(args)
    local ok, why = BetterChat.selectStream(args[1])
    assert(ok, tostring(why))
    return afterFrames(4, function() return "stream " .. describe() end)
end)

verb("follow", function(args)
    setOption("tabsFollow", args[1] == "1")
    return afterFrames(2, function() return "follow " .. args[1] end)
end)

verb("shown", function(args)
    setShown(args[1])
    return afterFrames(4, function() return "shown " .. describe() end)
end)

verb("scroll", function(args)
    Scroll.act(args[1])
    return afterFrames(4, function() return "scrolled " .. describe() end)
end)

verb("layout", function(args)
    setOption("layout", tonumber(args[1]))
    return afterFrames(6, function() return "layout " .. args[1] end)
end)

-- Where everything sits: the strip above the text, inside the chat, clear of the composer row and of
-- the vanilla tab bar; the text (or the vanilla panel) below the strip; the view where the panel is.
verb("geometry", function()
    return afterFrames(5, function()
        local c = chat()
        local s = strip()
        local w = s.widget
        assert(w:getIsVisible(), "the strip is not shown")
        local outer, strip_ = bounds(c), bounds(w)
        local entry = bounds(c.textEntry.javaObject)
        local base = c.chatText
        local text = bounds(base)
        local view = shown()
        local body = bounds(view)
        assert(strip_[1] >= outer[1] and strip_[3] <= outer[3] and strip_[2] >= outer[2] and strip_[4] <= outer[4],
            "strip outside the chat " .. table.concat(strip_, ","))
        assert(strip_[4] <= text[2], "strip overlaps the text: " .. table.concat(strip_, ",") .. " vs " .. table.concat(text, ","))
        assert(strip_[4] <= entry[2], "strip overlaps the composer row")
        assert(text[4] <= entry[2], "text runs into the composer row: " .. text[4] .. " > " .. entry[2])
        assert(body[1] == text[1] and body[2] == text[2] and body[3] == text[3] and body[4] == text[4],
            "the view is not over the panel: " .. table.concat(body, ",") .. " vs " .. table.concat(text, ","))
        local bar = ""
        if c.tabCnt > 1 then
            local panel = bounds(c.panel)
            assert(strip_[4] <= panel[2], "strip overlaps the vanilla tab bar")
            assert(text[2] >= panel[2] + c.panel.tabHeight, "the text is inside the vanilla tab bar")
            bar = " bar=" .. table.concat(panel, ",")
        end
        local last = {}
        for i, tab in ipairs(s.list) do
            local at = s.place[i]
            -- A strip too narrow for its tabs is shifted: the tab on show must be in view whole.
            if tab.id == s.active or s.place[#s.place].x + s.place[#s.place].w <= w:getWidth() + 1 then
                assert(at.x >= -1 and at.x + at.w <= w:getWidth() + 1, "tab " .. tab.id .. " outside the strip: " .. at.x .. "+" .. at.w)
            end
            last[#last + 1] = tab.id .. "@" .. at.x .. "+" .. at.w
        end
        return "placed strip=" .. table.concat(strip_, ",") .. " text=" .. table.concat(text, ",") .. " tabs=" .. table.concat(last, " ") .. bar
    end)
end)

-- After leaving the layout the vanilla panel is where it was, shown, and the strip is gone.
verb("restored", function()
    return afterFrames(6, function()
        local c = chat()
        local s = strip()
        local base = c.chatText
        assert(not s.widget:getIsVisible(), "the strip is still shown")
        assert(base:getIsVisible(), "the vanilla panel is hidden")
        assert(View.count() == 0, "views remain: " .. View.count())
        assert(base:getAbsoluteY() == original.y, "the panel moved: " .. base:getAbsoluteY() .. " vs " .. original.y)
        assert(base:getHeight() == original.h, "the panel height changed: " .. base:getHeight() .. " vs " .. original.h)
        return "restored y=" .. base:getAbsoluteY() .. " h=" .. base:getHeight()
    end)
end)

-- What the last send did, from the engine's own record.
verb("sent", function(args)
    local list = BetterChat.history(args[1])
    local last = list[#list]
    assert(last, "nothing sent in " .. args[1])
    assert(last.outcome == "handed-to-game", "outcome " .. tostring(last.outcome))
    assert(last.message == args[2]:gsub("_", " "), "message [" .. tostring(last.message) .. "]")
    if args[3] then assert(last.recipient == args[3]:gsub("_", " "), "recipient [" .. tostring(last.recipient) .. "]") end
    return "sent " .. last.message
end)

verb("shot", function(args)
    local scene = args[1]
    chat():focus()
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

-- Admin: the chat has a second vanilla tab, so the strip sits above the vanilla tab bar.
verb("vanilla", function(args)
    local c = chat()
    local want = tonumber(args[1])
    return later(function()
        if #c.tabs < 2 or not c.tabs[want] then return end
        c.panel:activateView(c.tabs[want].tabTitle)
        c:onActivateView()
        return "tab " .. want .. " of " .. #c.tabs .. " bar=" .. tostring(c.panel:getIsVisible())
    end)
end)

-- Remember how many messages the view on show holds.
verb("note", function()
    noted = #shown().chatMessages
    return "noted " .. noted
end)

-- The reviewer's sequence: a Tab and an Enter delivered in one go, before a frame is drawn. The
-- strip and the view follow the stream at once, the Enter must not send (the player has not seen
-- the new destination), and the draft stays.
verb("tab-enter", function()
    local c = chat()
    local e = c.textEntry
    c:focus()
    assert(BetterChat.setComposition({stream = "say", recipient = "", message = "replay"}))
    local before = #BetterChat.history("yell") + #BetterChat.history("say")
    -- Let the frame that shows Say go by, so the draft's destination has been seen; then
    -- the Tab and the Enter in one call; then wait for frames again.
    local phase, target = 1, frames + 4
    return later(function()
        if frames < target then return end
        if phase == 1 then
            assert(StreamTabs.active() == "say", "not on the Say tab: " .. tostring(StreamTabs.active()))
            e:onOtherKey(Keyboard.KEY_TAB)
            assert(BetterChat.composition().stream == "yell", "Tab did not move to Shout")
            assert(StreamTabs.active() == "yell", "the strip did not follow at once")
            assert(View.current and View.current.bcStream == "yell", "the view did not follow at once")
            assert(StreamTabs.destinationUnseen(), "the new destination counts as seen before a frame")
            e:onCommandEntered()
            assert(#BetterChat.history("yell") + #BetterChat.history("say") == before, "the Enter sent")
            assert(BetterChat.composition().message == "replay", "the draft was lost")
            phase, target = 2, frames + 4
            return
        end
        assert(not StreamTabs.destinationUnseen(), "still unseen after frames")
        return "swallowed, draft kept, stream " .. BetterChat.composition().stream
    end)
end)

verb("command", function(args)
    local e = chat().textEntry
    chat():focus()
    e:setText((args[1]:gsub("_", " ")))
    e:onTextChange()
    return afterFrames(4, function() return "typed " .. describe() end)
end)

-- The game's own timestamp toggle, as its menu runs it.
verb("prefix", function()
    ISChat.onToggleTimestampPrefix()
    return afterFrames(6, function() return "toggled " .. describe() end)
end)

verb("unfocus", function()
    chat():unfocus()
    return afterFrames(6, function() return "unfocused" end)
end)

verb("width", function(args)
    local c = chat()
    c:setWidth(tonumber(args[1]))
    return afterFrames(6, function() return "width " .. args[1] end)
end)

local function snapshot()
    local s = strip()
    local ids = {}
    for _, tab in ipairs(s.list or {}) do ids[#ids + 1] = tab.id end
    return string.format("active=%s strip=%s chip=%s tabs=%s",
        tostring(StreamTabs.active()), tostring(s.widget:getIsVisible()),
        tostring(widget("BCStreamChip"):getIsVisible()), table.concat(ids, ","))
end

-- Switch the layout through the game's ModOptions object, as the Options screen's Apply does, and
-- look at the row at once, in the same call, before a frame is drawn; then again after frames.
verb("switch", function(args)
    chat():focus()
    setOption("layout", tonumber(args[1]))
    local now = snapshot()
    return afterFrames(4, function() return "switched now[" .. now .. "] later[" .. snapshot() .. "]" end)
end)

-- A real right-click on a tab; answers with the menu's options (- for one that is not available).
verb("menu", function(args)
    chat():focus()
    local s = strip()
    local w = s.widget
    local x
    for i, tab in ipairs(s.list) do
        if tab.id == args[1] then x = s.place[i].x + s.place[i].w / 2 end
    end
    assert(x, "no tab " .. args[1])
    x = math.floor(w:getAbsoluteX() + x)
    local y = math.floor(w:getAbsoluteY() + w:getHeight() / (s.chips and 4 or 2))
    local n = frames
    Stagehand.event("bc-pointer-ready", {action = "rightclick", x = x, y = y, n = n})
    local settled
    return later(function()
        local ack = readLines("bc-pointer-" .. n .. ".txt")
        if not ack then return end
        assert(ack[1] == "done", "host click failed")
        settled = settled or frames + 8
        if frames < settled then return end
        local context = getPlayerContextMenu(0)
        assert(context:getIsVisible(), "no menu after the right-click")
        local names = {}
        for i = 1, context.numOptions - 1 do
            local o = context.options[i]
            names[#names + 1] = (o.notAvailable and "-" or "") .. o.name
        end
        return "menu " .. table.concat(names, "/")
    end)
end)

-- A real click on an option of the open menu, by its name (underscores for spaces).
verb("pick", function(args)
    local name = args[1]:gsub("_", " ")
    local context = getPlayerContextMenu(0)
    assert(context:getIsVisible(), "no menu open")
    local index
    for i = 1, context.numOptions - 1 do
        if context.options[i].name == name then index = i end
    end
    assert(index, "no option " .. name)
    local x = math.floor(context:getX() + context:getWidth() / 2)
    local y = math.floor(context:getItemY(index) + context.itemHgt / 2)
    local n = frames
    Stagehand.event("bc-pointer-ready", {action = "click", x = x, y = y, n = n})
    local settled
    return later(function()
        local ack = readLines("bc-pointer-" .. n .. ".txt")
        if not ack then return end
        assert(ack[1] == "done", "host click failed")
        settled = settled or frames + 6
        if frames < settled then return end
        return "picked " .. name .. " menu=" .. tostring(context:getIsVisible()) .. " " .. describe()
    end)
end)

-- What the game's ModOptions.ini in this lab client's own Lua folder says about the tabs.
verb("saved", function()
    local file = getFileReader("ModOptions.ini", false)
    assert(file, "no ModOptions.ini")
    local out = {}
    while true do
        local line = file:readLine()
        if not line then break end
        local id, v = line:match("^%w+|BetterChat|(tabs%w+)|(.*)$")
        if id == "tabsOrder" then out[#out + 1] = "order=" .. v end
        if id == "tabsShown" then out[#out + 1] = "shown=" .. v end
    end
    file:close()
    return "saved " .. table.concat(out, " ")
end)

-- Read ModOptions.ini back into the options, as the game does at start, and apply it. The order
-- held in memory is cleared first, so what comes back can only come from the file.
verb("reload", function()
    page():getOption("tabsOrder"):setValue("")
    PZAPI.ModOptions:load()
    page():apply()
    return afterFrames(4, function() return "reloaded " .. describe() end)
end)

-- The theme by its place in the Theme setting (1 Vanilla ... 4 Campfire, 5 High contrast).
verb("theme", function(args)
    setOption("theme", tonumber(args[1]))
    return afterFrames(4, function() return "theme " .. require("BetterChat/UI/Theme").id() end)
end)
