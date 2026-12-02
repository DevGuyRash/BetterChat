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
-- Every kept size painted whole (vanilla's panel limit is 500 lines), then
-- the same sizes painting only the newest 50.
for _, kept in ipairs({ 50, 100, 200, 500 }) do
	measure(kept, 500)
end
for _, kept in ipairs({ 50, 100, 200, 500, 1000 }) do
	measure(kept, 50)
end
