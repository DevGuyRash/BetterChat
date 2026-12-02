-- Lab verbs for the chat scroll buttons, scroll keys and longer history.
-- Messages go through the game's own chat path (ChatManager), the buttons are
-- the ones the mod added, and keys are real key presses on the lab's private
-- display (the host runs xdotool when a verb asks for one).
local readLines = Stagehand.readLines

local function verb(id, fn)
    Stagehand.register("bc-" .. id, fn)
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

local function setOption(id, index)
    local page = assert(PZAPI.ModOptions:getOptions("BetterChat"), "missing BetterChat options")
    page:getOption(id):setValue(index)
    page:apply()
end

local function tab() return ISChat.instance.chatText end

local function state()
    local t = tab()
    local y, h, area = t:getYScroll(), t:getScrollHeight(), t:getScrollAreaHeight()
    return {
        lines = #t.chatTextLines, held = #t.chatMessages, window = require("BetterChat/UI/History").window(),
        y = y, scrollHeight = h, area = area,
        atTop = y >= -1, atBottom = h <= area or y <= -(h - area) + 1,
        first = t.chatTextLines[1] or "", last = t.chatTextLines[#t.chatTextLines] or "",
    }
end

-- Whether a painted line ends with the given text (ignoring the separator
-- vanilla keeps at the end of each line).
local function endsWith(line, text)
    line = line:gsub(" <LINE> $", "")
    return line:sub(-#text) == text
end

local function describe(s)
    return string.format("lines=%d held=%d window=%s y=%.0f scroll=%.0f area=%.0f", s.lines, s.held, tostring(s.window),
        s.y, s.scrollHeight, s.area)
end

-- Empty the tab through the game's own context-menu action, choose the mode
-- and the kept size (their indexes in the options page), and focus the chat.
verb("scroll-setup", function(args)
    local chat = ISChat.instance
    chat:focus()
    chat:onContextClear()
    setOption("keptLines", tonumber(args[1]))
    setOption("jumpButtons", tonumber(args[2]))
    return afterFrames(3, function()
        local s = state()
        assert(s.lines == 0 and s.held == 0, "chat not empty: " .. describe(s))
        return "ready " .. describe(s)
    end)
end)

-- Deliver n lines as the game shows a server announcement.
verb("scroll-fill", function(args)
    local n, first = tonumber(args[1]), tonumber(args[2] or 1)
    for i = first, first + n - 1 do
        ChatManager.getInstance():showServerChatMessage("scroll-probe-" .. i)
    end
    return afterFrames(3, function() return "filled " .. describe(state()) end)
end)

-- Compare observed state with expectations given as `name value` pairs.
-- first/last are the text a painted first/last line must end with.
verb("scroll-expect", function(args)
    return afterFrames(3, function()
        local s = state()
        for i = 1, #args, 2 do
            local k, v = args[i], args[i + 1]
            local got = s[k]
            if k == "first" or k == "last" then
                assert(endsWith(got, v), k .. " line " .. got .. " does not end with " .. v .. " (" .. describe(s) .. ")")
            elseif v == "true" or v == "false" then
                assert(tostring(got) == v, k .. " is " .. tostring(got) .. ", expected " .. v .. " (" .. describe(s) .. ")")
            else
                assert(got == tonumber(v), k .. " is " .. tostring(got) .. ", expected " .. v .. " (" .. describe(s) .. ")")
            end
        end
        return "matched " .. describe(s)
    end)
end)

-- Change only the kept size, as the player does in Options, and report.
verb("scroll-setkept", function(args)
    local before = state()
    setOption("keptLines", tonumber(args[1]))
    return afterFrames(3, function()
        local now = state()
        local kept = ({50, 100, 200, 500})[tonumber(args[1])]
        assert(now.held <= kept + 1, "held " .. now.held .. " beyond kept " .. kept)
        assert(now.window <= kept, "window " .. now.window .. " beyond kept " .. kept)
        assert(now.lines <= kept + 1, "painted " .. now.lines .. " beyond kept " .. kept)
        -- Raising never removes what was shown; lowering keeps the newest.
        assert(now.lines == math.min(before.lines, kept + 1), "lines " .. before.lines .. " -> " .. now.lines)
        assert(now.last == before.last, "the newest line changed")
        return "matched " .. describe(now)
    end)
end)

-- Move the scroll as the mouse wheel does (the game's own setYScroll).
verb("scroll-to", function(args)
    local t = tab()
    local where = args[1]
    if where == "top" then t:setYScroll(0)
    elseif where == "bottom" then t:setYScroll(-10000)
    else t:setYScroll(-tonumber(where)) end
    return afterFrames(3, function() return "scrolled " .. describe(state()) end)
end)

local function button(kind)
    for _, child in pairs(ISChat.instance.children) do
        if child.Type == "BCJumpButton" and child.kind == kind then return child end
    end
    error("missing jump button " .. kind)
end

local function bounds(el)
    local x, y = el:getAbsoluteX(), el:getAbsoluteY()
    return {x, y, x + el:getWidth(), y + el:getHeight()}
end

local function overlaps(a, b) return a[1] < b[3] and b[1] < a[3] and a[2] < b[4] and b[2] < a[4] end

local function box(b) return table.concat(b, ",") end

-- Press a jump button as a click on it does.
verb("scroll-click", function(args)
    local b = button(args[1])
    assert(b:getIsVisible(), args[1] .. " button not shown")
    assert(not b.disabled, args[1] .. " button disabled at " .. describe(state()))
    b:onMouseUp(1, 1)
    return afterFrames(4, function() return "clicked " .. describe(state()) end)
end)

-- The buttons' places for a mode: where, that they stay inside the chat, clear
-- of the text and the composer row, and that the text wraps short of them.
verb("scroll-geometry", function(args)
    local mode = args[1]
    local chat = ISChat.instance
    return afterFrames(4, function()
        local up, down = button("up"), button("down")
        if mode == "off" then
            assert(not up:getIsVisible() and not down:getIsVisible(), "buttons shown while off")
            assert(tab().marginRight == (tab().bcBaseMargin or tab().marginRight), "margin not restored")
            return "hidden"
        end
        assert(up:getIsVisible() and down:getIsVisible(), "buttons not shown")
        local outer, ub, db = bounds(chat), bounds(up), bounds(down)
        local entry = bounds(chat.textEntry.javaObject)
        for name, b in pairs({up = ub, down = db}) do
            assert(b[1] >= outer[1] and b[2] >= outer[2] and b[3] <= outer[3] and b[4] <= outer[4],
                name .. " outside the chat " .. box(b) .. " in " .. box(outer))
            assert(not overlaps(b, entry), name .. " covers the composer row " .. box(b) .. " vs " .. box(entry))
        end
        assert(not overlaps(ub, db), "buttons overlap")
        local t = tab()
        local text = bounds(t)
        if mode ~= "tabs" or not chat.panel:getIsVisible() then
            -- The text is wrapped short of the column the buttons use.
            local limit = text[3] - t.marginRight
            assert(ub[1] >= limit and db[1] >= limit, "buttons inside the wrapped text, limit " .. limit)
        else
            local bar = bounds(chat.panel)
            assert(ub[2] >= bar[2] and db[4] <= bar[2] + chat.panel.tabHeight, "buttons not in the tab bar")
            assert(ub[1] >= bar[1] + 1 + chat.panel:getWidthOfAllTabs(), "buttons cover a tab")
            assert(not overlaps(ub, text) and not overlaps(db, text), "tab-bar buttons over the text")
        end
        return "placed up=" .. box(ub) .. " down=" .. box(db) .. " text=" .. box(text) .. " margin=" .. t.marginRight
    end)
end)

-- Hold a real key on the private display and check what it did to the scroll:
-- `up` or `down` by one page (the visible height less one line), `top` or
-- `bottom` to the oldest or newest line, `none` for no movement. It never
-- changes the message in the box or takes focus from the chat.
verb("scroll-key", function(args)
    local key, ctrl, effect = args[1], args[2] == "ctrl", args[3]
    local chat = ISChat.instance
    assert(ISChat.focused, "chat not focused")
    local before, text = state(), chat.textEntry:getInternalText()
    local line = getTextManager():getFontFromEnum(tab().defaultFont):getLineHeight()
    local n = frames
    Stagehand.event("bc-key-ready", {key = key, ctrl = ctrl, n = n})
    local settled
    return later(function()
        local ack = readLines("bc-key-" .. n .. ".txt")
        if not ack then return end
        assert(ack[1] == "pressed", "host key press failed")
        settled = settled or frames + 8
        if frames < settled then return end
        assert(ISChat.focused, "the chat lost focus")
        assert(chat.textEntry:getInternalText() == text, "the key changed the message: " .. chat.textEntry:getInternalText())
        local now = state()
        local page = before.area - line
        if effect == "none" then
            assert(now.y == before.y, "the key scrolled: " .. describe(before) .. " -> " .. describe(now))
        elseif effect == "up" then
            assert(now.y == math.min(0, before.y + page), "page up went from " .. before.y .. " to " .. now.y .. ", page " .. page)
        elseif effect == "down" then
            assert(now.y == math.max(-(before.scrollHeight - before.area), before.y - page),
                "page down went from " .. before.y .. " to " .. now.y .. ", page " .. page)
        elseif effect == "top" then
            assert(now.atTop and endsWith(now.first, "scroll-probe-1"), "not at the oldest line: " .. describe(now))
        elseif effect == "bottom" then
            assert(now.atBottom, "not at the newest line: " .. describe(now))
        end
        return "pressed " .. describe(now)
    end)
end)

verb("scroll-shot", function(args)
    local scene = args[1]
    ISChat.instance:focus()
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

verb("scroll-place", function(args)
    local chat = ISChat.instance
    chat:setX(tonumber(args[1]))
    chat:setY(tonumber(args[2]))
    chat:setWidth(tonumber(args[3]))
    chat:setHeight(tonumber(args[4]))
    return afterFrames(3, function() return "placed" end)
end)

-- A second chat tab, as an administrator has, puts a tab bar in the chat.
verb("scroll-tabs", function(args)
    local want = tonumber(args[1])
    local chat = ISChat.instance
    return later(function()
        if getPlayer():getRole():hasCapability(Capability.AdminChat) and #chat.tabs >= want then
            chat.panel:activateView(chat.tabs[1].tabTitle)
            chat:onActivateView()
            return "tabs " .. #chat.tabs .. " bar " .. tostring(chat.panel:getIsVisible())
        end
    end)
end)
