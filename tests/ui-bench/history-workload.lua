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

-- The mod's own history code on the same vanilla functions. `held` is the
-- kept size; the window is what the chat paints.
local History = require("BetterChat/UI/History")
local function mod(kept)
	ISChat.maxLine = History.BASE
	local tab = newTab()
	tab.tabID = 0
	chat.tabs, chat.chatText = { tab }, tab
	History.setKept(chat, kept)
	tab.yScroll = -1e9
	return tab
end

-- A message at the bottom with the window at its base: the cost the player
-- sees whatever the kept size (the held messages only sit in a table).
for _, kept in ipairs({ 50, 100, 200, 500 }) do
	local tab = mod(kept)
	-- Vanilla never trims what it holds; the mod's listener does after each message.
	local function deliver(i)
		local m = message(i)
		vanillaAdd(m, 0)
		History.onMessage(m, 0)
	end
	for i = 1, kept + 20 do
		deliver(i)
	end
	local spent, elapsed, allocated = time(100, function(i)
		deliver(5000 + i)
	end)
	result("bottom", kept, History.window(), 100, spent, elapsed, allocated)
	local frame = function()
		History.tick(chat)
	end
	spent, elapsed, allocated = time(1000, frame)
	result("tick", kept, History.window(), 1000, spent, elapsed, allocated)
end

-- Reading back: the window is as wide as what is kept; layout waits.
for _, kept in ipairs({ 100, 200, 500 }) do
	local tab = mod(kept)
	for i = 1, kept + 20 do
		local m = message(i)
		vanillaAdd(m, 0)
		History.onMessage(m, 0)
	end
	History.revealAll(tab)
	-- Reading at the top of a wide window: the next frame holds layout.
	tab.yScroll = 0
	History.tick(chat)
	assert(tab.bcHold == true, "layout is held while reading back")
	local spent, elapsed, allocated = time(100, function(i)
		local m = message(9000 + i)
		vanillaAdd(m, 0)
		History.onMessage(m, 0)
	end)
	result("held", kept, History.window(), 100, spent, elapsed, allocated)
	-- The one-time cost of painting the whole window.
	tab.bcHold = false
	spent, elapsed, allocated = time(5, function()
		History.revealAll(tab)
		tab.chatTextLines = {}
	end)
	result("reveal", kept, History.window(), 5, spent, elapsed, allocated)
end

-- Every kept size painted whole (vanilla's panel limit is 500 lines), then
-- the same sizes painting only the newest 50.
for _, kept in ipairs({ 50, 100, 200, 500 }) do
	measure(kept, 500)
end
for _, kept in ipairs({ 50, 100, 200, 500, 1000 }) do
	measure(kept, 50)
end
