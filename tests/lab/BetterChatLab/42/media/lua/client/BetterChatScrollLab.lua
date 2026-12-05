-- Lab verbs for the chat scroll bar, jump buttons, scroll keys and longer
-- history. Messages go through the game's own chat path (ChatManager), the
-- widgets are the ones the mod added, and keys and mouse clicks are real input
-- on the lab's private display (the host runs xdotool when a verb asks).
local readLines = Stagehand.readLines

local function verb(id, fn)
    Stagehand.register("bc-" .. id, fn)
end

local frames = 0
-- While a key verb runs: the frames the game drew and whether the key was down in each.
local sampler
Events.OnPostUIDraw.Add(function()
    frames = frames + 1
    if sampler then
        sampler.samples[#sampler.samples + 1] = {t = getTimestampMs(), down = Keyboard.isKeyDown(sampler.code)}
    end
end)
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

local function setOption(id, value)
    local page = assert(PZAPI.ModOptions:getOptions("BetterChat"), "missing BetterChat options")
    page:getOption(id):setValue(value)
    page:apply()
end

local function tab() return ISChat.instance.chatText end

local History = require("BetterChat/UI/History")

local function state()
    local t = tab()
    local y, h, area = t:getYScroll(), t:getScrollHeight(), t:getScrollAreaHeight()
    return {
        lines = #t.chatTextLines, held = #t.chatMessages, window = History.window(t),
        y = y, scrollHeight = h, area = area,
        atTop = y >= -1, atBottom = h <= area or y <= -(h - area) + 1,
        first = t.chatTextLines[1] or "", last = t.chatTextLines[#t.chatTextLines] or "",
    }
end

-- The number in the probe message shown at the top of the picture, from the lines the panel laid out
-- (its wrapped lines and where each one starts).
local function topProbe()
    local t = tab()
    local y = -t:getYScroll()
    for n, text in ipairs(t.lines or {}) do
        local number = tostring(text):match("scroll%-probe%-(%d+)")
        if number and (t.lineY[n] or 0) + (t.marginTop or 0) + 14 > y then
            return tonumber(number)
        end
    end
    return nil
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

-- Empty the tab (the gear menu has no Clear in this build, so the lines and
-- the messages behind them are emptied the way the game's own clear does, and
-- the mod's per-tab window is reset), set the kept size and the button mode by
-- their index on the options page and the scroll bar by 0 or 1, and focus.
verb("scroll-setup", function(args)
    local chat = ISChat.instance
    chat:focus()
    local shown = chat.chatText
    for _, t in ipairs(chat.tabs) do
        -- The game's own Clear, which the mod answers by forgetting what came before.
        chat.chatText = t
        chat:onContextClear()
        t:setYScroll(0)
    end
    chat.chatText = shown
    setOption("keptLines", tonumber(args[1]))
    setOption("jumpButtons", tonumber(args[2]))
    setOption("scrollBar", args[3] == "1")
    return afterFrames(3, function()
        local s = state()
        assert(s.lines == 0 and s.held == 0, "chat not empty: " .. describe(s))
        return "ready " .. describe(s)
    end)
end)

-- A chat message as the game hands one to its listeners (the ChatMessage
-- class is not constructible from Lua here), fired through the game's own
-- OnAddMessage event so vanilla's addLineInChat and the mod's listeners run.
local function message(text)
    local m = {}
    function m:getText() return text end
    function m:getTextWithPrefix() return "[00:00] " .. text end
    function m:setText(t) text = t end
    function m:getAuthor() return "labplayer1" end
    function m:getChat() return nil end
    function m:isServerAlert() return false end
    function m:isLocal() return false end
    function m:isServerAuthor() return false end
    function m:isFromDiscord() return false end
    return m
end

-- Deliver n lines to the main chat tab.
verb("scroll-fill", function(args)
    local n, first = tonumber(args[1]), tonumber(args[2] or 1)
    for i = first, first + n - 1 do
        triggerEvent("OnAddMessage", message("scroll-probe-" .. i), 0)
    end
    return afterFrames(3, function() return "filled " .. describe(state()) end)
end)

-- Deliver n lines one drawn frame apart, as a server's lines arrive after joining, without
-- touching the chat (it stays faded, as it is when a player has just joined).
verb("scroll-trickle", function(args)
    local n, first = tonumber(args[1]), tonumber(args[2] or 1)
    local i = first
    return later(function()
        if i > first + n - 1 then return "trickled " .. describe(state()) end
        triggerEvent("OnAddMessage", message("scroll-probe-" .. i), 0)
        i = i + 1
    end)
end)

-- Switch the input layout, as the player does in Options. With stream tabs, open the
-- Everything tab: the probe lines belong to no stream, so that is where they show.
verb("scroll-layout", function(args)
    setOption("layout", tonumber(args[1]))
    local picked, target = tonumber(args[1]) ~= 4, frames + 3
    return later(function()
        if frames < target then return end
        if not picked then
            require("BetterChat/UI/StreamTabs").pick("all")
            picked, target = true, frames + 3
            return
        end
        return "layout " .. args[1] .. " " .. describe(state())
    end)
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
        assert(now.held <= math.max(kept, 51), "held " .. now.held .. " beyond kept " .. kept)
        assert(now.lines <= math.max(kept, 51), "painted " .. now.lines .. " beyond kept " .. kept)
        -- Raising never removes what was shown; lowering keeps the newest.
        assert(now.lines == math.min(before.lines, math.max(kept, 51)), "lines " .. before.lines .. " -> " .. now.lines)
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

local function widget(kind, name)
    for _, child in pairs(ISChat.instance.children) do
        if child.Type == kind and (not name or child.kind == name) then return child end
    end
    error("missing " .. kind .. " " .. tostring(name))
end

local function bounds(el)
    local x, y = el:getAbsoluteX(), el:getAbsoluteY()
    return {x, y, x + el:getWidth(), y + el:getHeight()}
end

local function overlaps(a, b) return a[1] < b[3] and b[1] < a[3] and a[2] < b[4] and b[2] < a[4] end

local function box(b) return table.concat(b, ",") end

-- Press a jump button with a real mouse click on its centre.
verb("scroll-click", function(args)
    local b = widget("BCJumpButton", args[1])
    assert(b:getIsVisible(), args[1] .. " button not shown")
    assert(not b.disabled, args[1] .. " button disabled at " .. describe(state()))
    local r = bounds(b)
    local n = frames
    -- Count what reaches the button, to tell a click that never arrived from one that did nothing.
    local seen = {down = 0, up = 0}
    local down, up = b.onMouseDown, b.onMouseUp
    b.onMouseDown = function(...) seen.down = seen.down + 1 return down(...) end
    b.onMouseUp = function(...) seen.up = seen.up + 1 return up(...) end
    Stagehand.event("bc-pointer-ready", {action = "click", x = math.floor((r[1] + r[3]) / 2), y = math.floor((r[2] + r[4]) / 2), n = n})
    local settled
    return later(function()
        local ack = readLines("bc-pointer-" .. n .. ".txt")
        if not ack then return end
        assert(ack[1] == "done", "host click failed")
        settled = settled or frames + 6
        if frames < settled then return end
        b.onMouseDown, b.onMouseUp = nil, nil
        print(string.format("[bc-click] pointer=%s,%s over=%s down=%d up=%d button=%s", tostring(getMouseX()),
            tostring(getMouseY()), tostring(b:isMouseOver()), seen.down, seen.up, box(bounds(b))))
        return "clicked " .. describe(state()) .. " mouse=" .. tostring(getMouseX()) .. "," .. tostring(getMouseY())
            .. " over=" .. tostring(b:isMouseOver()) .. " down=" .. seen.down .. " up=" .. seen.up
    end)
end)

-- Drag the scroll bar's thumb with a real mouse from where it is to `share`
-- (0 to 1) of the track, or click the track below (`page`) or above (`pageup`).
verb("scroll-bar", function(args)
    local track = widget("BCScrollTrack")
    assert(track:getIsVisible(), "scroll bar not shown")
    local r = bounds(track)
    local top, h = track:thumb()
    local x = math.floor((r[1] + r[3]) / 2)
    local n = frames
    local ev = {x = x, n = n}
    if args[1] == "drag" then
        local share = tonumber(args[2])
        ev.action, ev.y = "drag", r[2] + top + math.floor(h / 2)
        ev.y2 = r[2] + math.floor(h / 2) + math.floor((track:getHeight() - h) * share)
        ev.x2 = x
    elseif args[1] == "page" then
        ev.action, ev.y = "click", r[4] - 3
    else
        ev.action, ev.y = "click", r[2] + 3
    end
    Stagehand.event("bc-pointer-ready", ev)
    local settled
    return later(function()
        local ack = readLines("bc-pointer-" .. n .. ".txt")
        if not ack then return end
        assert(ack[1] == "done", "host pointer failed")
        settled = settled or frames + 6
        if frames < settled then return end
        return "bar " .. describe(state())
    end)
end)

-- The widgets' places for a mode: where, that they stay inside the chat, clear
-- of the text and the composer row, and that the text wraps short of them.
-- `hidden` checks that nothing is shown.
verb("scroll-geometry", function(args)
    local mode, expectTrack = args[1], args[2] == "track"
    local chat = ISChat.instance
    return afterFrames(4, function()
        local up, down, track = widget("BCJumpButton", "up"), widget("BCJumpButton", "down"), widget("BCScrollTrack")
        if mode == "hidden" then
            assert(not up:getIsVisible() and not down:getIsVisible() and not track:getIsVisible(), "widgets shown while off")
            assert(tab().marginRight == (tab().bcBaseMargin or tab().marginRight), "margin not restored")
            return "hidden"
        end
        local outer = bounds(chat)
        local entry = bounds(chat.textEntry.javaObject)
        local parts = {}
        if mode ~= "bar" then
            assert(up:getIsVisible() and down:getIsVisible(), "buttons not shown")
            parts.up, parts.down = bounds(up), bounds(down)
            assert(not overlaps(parts.up, parts.down), "buttons overlap")
        else
            assert(not up:getIsVisible() and not down:getIsVisible(), "buttons shown without being asked for")
        end
        if expectTrack then
            assert(track:getIsVisible(), "scroll bar not shown")
            parts.track = bounds(track)
            for name, b in pairs(parts) do
                if name ~= "track" then assert(not overlaps(parts.track, b), "scroll bar under the " .. name .. " button") end
            end
        else
            assert(not track:getIsVisible(), "scroll bar shown without being asked for")
        end
        -- The column ends at the chat's inner right edge, where vanilla ends its message box
        -- (in the tab bar the up button sits left of the down button, which ends there).
        local inner = outer[3] - (chat.inset or 2)
        local besideTabs = mode == "tabs" and chat.panel:getIsVisible()
        for name, b in pairs(parts) do
            if not (besideTabs and name == "up") then
                assert(b[3] == inner, name .. " ends at " .. b[3] .. ", the inner right edge is " .. inner)
            end
        end
        for name, b in pairs(parts) do
            assert(b[1] >= outer[1] and b[2] >= outer[2] and b[3] <= outer[3] and b[4] <= outer[4],
                name .. " outside the chat " .. box(b) .. " in " .. box(outer))
            assert(not overlaps(b, entry), name .. " covers the composer row " .. box(b) .. " vs " .. box(entry))
        end
        local t = tab()
        local text = bounds(t)
        local inBar = mode == "tabs" and chat.panel:getIsVisible()
        for name, b in pairs(parts) do
            if inBar and name ~= "track" then
                local bar = bounds(chat.panel)
                assert(b[2] >= bar[2] and b[4] <= bar[2] + chat.panel.tabHeight, name .. " not in the tab bar")
                assert(b[1] >= bar[1] + 1 + chat.panel:getWidthOfAllTabs(), name .. " covers a tab")
                assert(not overlaps(b, text), name .. " over the text")
            else
                -- The text is wrapped short of the column the widgets use.
                assert(b[1] >= text[3] - t.marginRight, name .. " inside the wrapped text, limit " .. (text[3] - t.marginRight))
            end
        end
        local out = {}
        for name, b in pairs(parts) do out[#out + 1] = name .. "=" .. box(b) end
        table.sort(out)
        return "placed " .. table.concat(out, " ") .. " text=" .. box(text) .. " margin=" .. t.marginRight
    end)
end)

-- Hold a real key on the private display and check what it did to the scroll:
-- `up` or `down` by one page (the visible height less one line), `top` or
-- `bottom` to the oldest or newest line, `none` for no movement. It never
-- changes the message in the box, moves its caret or takes focus from it.
verb("scroll-key", function(args)
    local key, ctrl, effect = args[1], args[2] == "ctrl", args[3]
    local chat = ISChat.instance
    assert(chat.textEntry:isFocused(), "the message box is not focused")
    local before, text = state(), chat.textEntry:getInternalText()
    local probeBefore = topProbe()
    local caret = chat.textEntry:getCursorPos()
    local line = getTextManager():getFontFromEnum(tab().defaultFont):getLineHeight()
    local n = frames
    sampler = {code = (key == "Prior") and Keyboard.KEY_PRIOR or Keyboard.KEY_NEXT, samples = {}}
    Stagehand.event("bc-key-ready", {key = key, ctrl = ctrl, n = n})
    local settled
    return later(function()
        local ack = readLines("bc-key-" .. n .. ".txt")
        if not ack then return end
        assert(ack[1] == "pressed", "host key press failed")
        settled = settled or frames + 8
        if frames < settled then return end
        assert(chat.textEntry:isFocused(), "the message box lost focus")
        assert(chat.textEntry:getInternalText() == text, "the key changed the message: " .. chat.textEntry:getInternalText())
        assert(chat.textEntry:getCursorPos() == caret, "the key moved the caret " .. caret .. " -> " .. chat.textEntry:getCursorPos())
        local now = state()
        local probeAfter = topProbe()
        local down = 0
        for _, f in ipairs(sampler.samples) do
            if f.down then down = down + 1 end
        end
        -- A press no drawn frame saw is a missed press, not a pass.
        assert(down >= 1, "the key was never seen down by a drawn frame")
        local page = before.area - line
        if effect == "none" then
            assert(now.y == before.y, "the key scrolled: " .. describe(before) .. " -> " .. describe(now))
        elseif effect == "up" or effect == "down" then
            local moved = (effect == "up") and (now.y - before.y) or (before.y - now.y)
            local room = (effect == "up") and -before.y or (before.scrollHeight - before.area + before.y)
            local pages = moved / page
            local grew = now.lines > before.lines
            assert(grew or math.abs(pages - math.floor(pages + 0.5)) < 0.01 or moved >= room - 1.01,
                "not a whole number of pages: " .. before.y .. " to " .. now.y .. ", page " .. page)
            -- The spec: one page on the frame that sees the key go down; then, while it stays down,
            -- another once 400 ms have passed and at most every 90 ms after, however slow the frames.
            -- Counted from the frames this run drew (its clock may differ a little from the mod's).
            local function expected(delay, every)
                local n, due, was = 0, nil, false
                for _, f in ipairs(sampler.samples) do
                    if f.down and not was then
                        n, due = n + 1, f.t + delay
                    elseif f.down and f.t >= due then
                        n, due = n + 1, f.t + every
                    end
                    was = f.down
                end
                return n
            end
            local lo, hi = expected(430, 120), expected(370, 60)
            local got = math.floor(pages + 0.5)
            assert(hi >= 1, "the key was down but the spec gives no page")
            assert(probeBefore and probeAfter, "no probe message at the top of the picture")
            if grew then
                -- Paged to the top of what was painted, where older lines were painted and the view
                -- kept in place (not a page count): that needs enough pages to get there, and what is at the
                -- top is older than before (never a newer line: the view did not jump the wrong way).
                assert(effect == "up" and hi * page >= room - 1.01, "grew after only " .. hi .. " pages held")
                assert(probeAfter < probeBefore, "the view moved to newer text: " .. probeBefore .. " -> " .. probeAfter)
                -- Where it lands: growing keeps the view on the old top's text (the first line painted before),
                -- and only the pages held after reaching it move it further up, a page being page / line lines.
                local oldTop = tonumber(tostring(before.first):match("scroll%-probe%-(%d+)"))
                -- (the mod counts an offset of -1 as the top, as ScrollNav does)
                local need = math.max(1, math.ceil(math.max(0, room - 1) / page))
                local extra = math.ceil(math.max(0, hi - need) * page / line)
                assert(oldTop, "no probe number on the first line painted before")
                local least = math.floor(math.max(0, lo - need) * page / line)
                assert(probeAfter <= oldTop - least + 1 and probeAfter >= oldTop - extra - 1,
                    "landed on probe " .. probeAfter .. ", expected " .. (oldTop - extra - 1) .. " to " .. (oldTop - least + 1))
            elseif moved >= room - 1.01 then
                assert(hi * page >= room - 1.01, "scrolled to the end with only " .. hi .. " pages held")
            else
                assert(got >= math.max(lo, 1) and got <= hi, "held key gave " .. got .. " pages, expected " .. lo .. " to " .. hi)
            end
            if effect == "up" then
                assert(probeAfter < probeBefore, "page up did not show older text: " .. probeBefore .. " -> " .. probeAfter)
            else
                assert(probeAfter > probeBefore or moved >= room - 1.01,
                    "page down did not show newer text: " .. probeBefore .. " -> " .. probeAfter)
            end
        elseif effect == "top" then
            assert(now.atTop and endsWith(now.first, "scroll-probe-1"), "not at the oldest line: " .. describe(now))
        elseif effect == "bottom" then
            assert(now.atBottom, "not at the newest line: " .. describe(now))
        end
        sampler = nil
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
