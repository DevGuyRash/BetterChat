-- Cost of one incoming chat message as the number of lines a tab keeps grows.
-- Times the game's own code: ISChat.addLineInChat (cut from ISChat.lua) and
-- ISRichTextPanel:paginate (ISRichTextPanel.lua, loaded whole), both read
-- from the installed game's Lua at run time, not copied here.
local vanillaChat = readGame("client/Chat/ISChat.lua")
local from = vanillaChat:find("ISChat.addLineInChat = function", 1, true)
local to = vanillaChat:find("ISChat.onToggleChatBox = function", 1, true)
assert(from and to, "vanilla addLineInChat not found")
local panelSource = readGame("client/ISUI/ISRichTextPanel.lua")

-- Stand-ins for the leaves the two functions reach. Text measuring is a fixed
-- 7 px per character, so the game's native font measuring is not priced.
local fontHeight = {
	getLineHeight = function()
		return 14
	end,
}
getTextManager = function()
	return {
		getFontFromEnum = function()
			return fontHeight
		end,
		MeasureStringX = function(_, _, s)
			return #s * 7
		end,
	}
end
UIFont = { Small = 1, Medium = 2, Large = 3, Code = 4 }
local base = {}
base.__index = base
function base:derive()
	local t = {}
	t.__index = t
	setmetatable(t, base)
	return t
end
function base:setScrollHeight(h)
	self.scrollHeight = h
end
function base:getScrollHeight()
	return self.scrollHeight or 0
end
function base:getHeight()
	return 200
end
function base:getScrollAreaHeight()
	return 200
end
function base:getYScroll()
	return self.yScroll or 0
end
function base:setYScroll(y)
	self.yScroll = y
end
function base:setVisible(v)
	self.bcVisible = v
end
function base:getIsVisible()
	return self.bcVisible == true
end
function base:getAbsoluteX()
	return 10
end
function base:getAbsoluteY()
	return 60
end
function base:getX()
	return self.bcX or 0
end
function base:getY()
	return self.bcY or 0
end
function base:getWidth()
	return self.width or 480
end
function base:setX(x)
	self.bcX = x
end
function base:setY(y)
	self.bcY = y
end
function base:setWidth(w)
	self.width = w
end
function base:setHeight() end
function base:setUIName() end
ISPanel = base
loadstring(panelSource, "ISRichTextPanel.lua")()
ISChat = {}
loadstring(vanillaChat:sub(from, to - 1), "ISChat.addLineInChat")()
local vanillaAdd = ISChat.addLineInChat

local function newTab()
	local tab = setmetatable({}, { __index = ISRichTextPanel })
	tab.maxLines = 500
	tab.chatTextLines, tab.chatMessages = {}, {}
	tab.width, tab.marginLeft, tab.marginRight, tab.marginTop, tab.marginBottom = 480, 0, 0, 2, 0
	tab.defaultFont, tab.autosetheight, tab.tabTitle, tab.tabID = 1, false, "General", 0
	tab.vscroll = { pos = 1 }
	return tab
end

-- A message as the game's chat line: a colour tag, a prefix and a body of
-- 20 to 140 characters, so some wrap in a 480 px window and some do not.
local words = { "alpha", "bravo", "zombies", "near", "the", "gas", "station", "anyone", "loot", "help", "base", "north" }
local function message(i)
	local body, want, len, k = {}, 20 + (i * 37) % 120, 0, i
	while len < want do
		k = (k * 7 + 3) % 9973
		local w = words[k % #words + 1]
		body[#body + 1] = w
		len = len + #w + 1
	end
	local line =
		string.format("<RGB:1.00,1.00,1.00> [12:%02d] [Player %d]: %s", i % 60, i % 40, table.concat(body, " "))
	return {
		getTextWithPrefix = function()
			return line
		end,
		getText = function()
			return line
		end,
		getAuthor = function()
			return "a"
		end,
		-- Even numbers are Say lines, odd ones are Shout lines (for the filtered views).
		getChat = function()
			return {
				getType = function()
					return i % 2 == 0 and "say" or "shout"
				end,
			}
		end,
	}
end

local chat = { mutedUsers = {}, panel = { blinkTabs = {} } }
ISChat.instance = chat

local function measure(kept, window)
	ISChat.maxLine = kept
	local tab = newTab()
	tab.maxLines = window
	chat.tabs, chat.chatText = { tab }, tab
	for i = 1, kept + 20 do
		vanillaAdd(message(i), 0)
	end
	assert(#tab.chatTextLines == kept + 1, "vanilla keeps maxLine + 1 lines: " .. #tab.chatTextLines)
	local n = kept <= 100 and 400 or 100
	local start, i = cpu(), 1000
	repeat
		vanillaAdd(message(i), 0)
		i = i + 1
	until cpu() - start >= 150000000
	local t, w, b = cpu(), wall(), bytes()
	for j = 1, n do
		vanillaAdd(message(i + j), 0)
	end
	local spent, elapsed, allocated = cpu() - t, wall() - w, bytes() - b
	print(
		string.format(
			"RESULT history kept=%d window=%d lines=%d wrapped=%d %d %.3f %.3f %.0f",
			kept,
			window,
			#tab.chatTextLines,
			#tab.lines,
			n,
			spent / n / 1000,
			elapsed / n / 1000,
			allocated / n
		)
	)
end
local function result(label, kept, window, n, spent, elapsed, allocated)
	print(
		string.format(
			"RESULT %s kept=%d window=%d %d %.3f %.3f %.0f",
			label,
			kept,
			window,
			n,
			spent / n / 1000,
			elapsed / n / 1000,
			allocated / n
		)
	)
end

-- Time `n` calls of `operation` after a warm-up of at least 150 ms of CPU.
local function time(n, operation)
	local start, i = cpu(), 0
	repeat
		operation(i)
		i = i + 1
	until cpu() - start >= 150000000
	local t, w, b = cpu(), wall(), bytes()
	for j = 1, n do
		operation(i + j)
	end
	return cpu() - t, wall() - w, bytes() - b
end

-- The mod's own history code on the same vanilla functions.
local History = require("BetterChat/UI/History")
ISChat.maxLine = 50
local BOTTOM = -1e9

local function fresh(kept, tabCount)
	ISChat.maxLine = 50
	chat.tabs = {}
	for id = 0, tabCount - 1 do
		local tab = newTab()
		tab.tabID = id
		tab.yScroll = BOTTOM
		chat.tabs[#chat.tabs + 1] = tab
	end
	chat.chatText = chat.tabs[1]
	History.setKept(chat, kept)
	return chat.tabs
end

local serial = 0
-- One incoming message as the game and the mod handle it.
local function deliver(tab)
	serial = serial + 1
	local m = message(serial)
	vanillaAdd(m, tab.tabID)
	History.onMessage(m, tab.tabID)
end

local function fill(tab, count)
	for _ = 1, count do
		deliver(tab)
	end
end

-- At the newest line with the window at its base: the cost the player sees
-- whatever the kept size (the held messages only sit in a table), and the
-- once-a-frame check.
for _, kept in ipairs({ 50, 100, 200, 500 }) do
	local tabs = fresh(kept, 1)
	fill(tabs[1], kept + 20)
	local spent, elapsed, allocated = time(100, function()
		deliver(tabs[1])
	end)
	result("bottom", kept, 51, 100, spent, elapsed, allocated)
	spent, elapsed, allocated = time(1000, function()
		History.tick(chat)
	end)
	result("tick", kept, 51, 1000, spent, elapsed, allocated)
end

-- Reading back through a wide window: layout waits. `reveal` is the one-time
-- cost of painting everything (a jump to the oldest line), `held` the cost of a
-- message while it waits, and `return` the cost of getting back to the newest
-- line (one layout of the short window).
for _, kept in ipairs({ 100, 200, 500 }) do
	local tabs = fresh(kept, 1)
	local tab = tabs[1]
	fill(tab, kept + 20)
	local spent, elapsed, allocated
	History.revealAll(tab)
	local t0, w0, b0 = cpu(), wall(), bytes()
	History.toBottom(tab)
	result("return", kept, 51, 1, cpu() - t0, wall() - w0, bytes() - b0)
	tab.yScroll = BOTTOM
	t0, w0, b0 = cpu(), wall(), bytes()
	History.revealAll(tab)
	result("reveal", kept, #tab.chatTextLines, 1, cpu() - t0, wall() - w0, bytes() - b0)
	tab.yScroll = 0
	History.tick(chat)
	assert(tab.bcHold == true, "layout is held while reading back")
	spent, elapsed, allocated = time(100, function()
		deliver(tab)
	end)
	result("held", kept, #tab.chatTextLines, 100, spent, elapsed, allocated)
end

-- Two tabs, one of them read back through a wide window: the other tab keeps
-- vanilla's cost.
do
	local tabs = fresh(500, 2)
	fill(tabs[1], 520)
	fill(tabs[2], 520)
	History.revealAll(tabs[1])
	tabs[1].yScroll = 0
	History.tick(chat)
	assert(tabs[1].bcHold == true, "the first tab is held")
	local spent, elapsed, allocated = time(100, function()
		deliver(tabs[2])
	end)
	result("other-tab", 500, #tabs[2].chatTextLines, 100, spent, elapsed, allocated)
	assert(#tabs[2].chatTextLines == 51, "the other tab stays at vanilla's lines")
end

-- Every kept size painted whole (vanilla's panel limit is 500 lines), then
-- the same sizes painting only the newest 50.
for _, kept in ipairs({ 50, 100, 200, 500 }) do
	measure(kept, 500)
end
for _, kept in ipairs({ 50, 100, 200, 500, 1000 }) do
	measure(kept, 50)
end

-- A filtered stream tab (UI/View.lua) on show: the vanilla tab is covered and its layout waits, the
-- view gets the lines of its stream. Half the lines are Say. `in` is a Say line while the Say view
-- shows (the vanilla tab appends and holds, the view appends and lays out its 51 rows), `out` a Shout
-- line (vanilla appends and holds, the view is untouched), `show` the first time a stream tab is picked
-- (the view is built from the held messages and laid out once), `back` the return to Everything (the
-- vanilla panel lays out what waited, once).
Events = { OnAddMessage = { Add = function() end }, OnTabRemoved = { Add = function() end } }
local View = require("BetterChat/UI/View")
View.install()
chat.createTab = function()
	local tab = newTab()
	tab.tabTitle = "General"
	return tab
end
chat.addChild = function() end
chat.removeChild = function() end
chat.getAbsoluteX = function()
	return 0
end
chat.getAbsoluteY = function()
	return 40
end
for _, kept in ipairs({ 50, 200, 500 }) do
	local tabs = fresh(kept, 1)
	local base = tabs[1]
	base.tabTitle = "General"
	base.bcVisible = true
	-- An even number of lines, so the counts below are exact.
	serial = 0
	fill(base, kept + 20)
	local function deliverKind(say)
		serial = serial + 1
		if (serial % 2 == 0) ~= say then
			serial = serial + 1
		end
		local m = message(serial)
		vanillaAdd(m, base.tabID)
		View.onMessage(m, base.tabID)
		History.onMessage(m, base.tabID)
	end
	local t0, w0, b0 = cpu(), wall(), bytes()
	local view = View.show(chat, base, "say")
	result("view-show", kept, #view.chatTextLines, 1, cpu() - t0, wall() - w0, bytes() - b0)
	assert(#view.chatTextLines <= 51, "the view paints at most vanilla's 51 rows")
	local spent, elapsed, allocated = time(100, function()
		deliverKind(true)
	end)
	result("view-in", kept, #view.chatTextLines, 100, spent, elapsed, allocated)
	spent, elapsed, allocated = time(100, function()
		deliverKind(false)
	end)
	result("view-out", kept, #view.chatTextLines, 100, spent, elapsed, allocated)
	spent, elapsed, allocated = time(1000, function()
		History.tick(chat)
	end)
	result("view-tick", kept, #view.chatTextLines, 1000, spent, elapsed, allocated)
	t0, w0, b0 = cpu(), wall(), bytes()
	View.hide(chat)
	result("view-back", kept, #base.chatTextLines, 1, cpu() - t0, wall() - w0, bytes() - b0)
	assert(base.bcStale == false and base.bcVisible, "the vanilla panel is laid out and shown again")
	if kept == 500 then
		-- A view painted whole (a jump to its oldest line) and then put aside: each Say line still joins its rows.
		local grown = View.show(chat, base, "say")
		History.revealAll(grown)
		View.show(chat, base, "yell")
		assert(#grown.chatTextLines > 51 and grown.bcHold, "the grown view waits")
		spent, elapsed, allocated = time(100, function()
			deliverKind(true)
		end)
		result("view-held-grown", kept, #grown.chatTextLines, 100, spent, elapsed, allocated)
	end
	View.clear(chat)
end
