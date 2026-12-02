-- The chat history window. Expected numbers are worked out by hand: a window
-- of W paints W + 1 lines (what vanilla settles at for ISChat.maxLine = W),
-- a line is 14 px, the chat area 200 px, and the game's setYScroll clamps to
-- [-(scrollHeight - 200), 0] (ISUIElement.lua).
local H = require("BetterChat/UI/History")

assert(H.clamp(10) == 50 and H.clamp(9999) == 500 and H.clamp(200) == 200)
assert(H.clamp(nil) == 50 and H.clamp(0 / 0) == 50)
assert(H.nextWindow(50, 500) == 150 and H.nextWindow(450, 500) == 500 and H.nextWindow(50, 100) == 100)
assert(H.wantsOlder(true, true, 51, 300) and not H.wantsOlder(true, true, 51, 51))
assert(not H.wantsOlder(false, true, 51, 300) and not H.wantsOlder(true, false, 51, 300))
assert(H.wantsShrink(true, true, 150) and not H.wantsShrink(true, true, 50))
assert(not H.wantsShrink(true, false, 150) and not H.wantsShrink(false, true, 150))
assert(H.holds(150, false) and not H.holds(150, true) and not H.holds(50, false))
assert(H.excess(51, 50) == 0 and H.excess(60, 50) == 9 and H.excess(10, 50) == 0 and H.excess(501, 500) == 0)

-- The adapter, against a stand-in for a chat tab that behaves as the game's
-- does where it matters here.
local added
Events = {
	OnAddMessage = {
		Add = function(f)
			added = f
		end,
	},
}
ISChat = { maxLine = 50 }
ISChat.updateChatPrefixSettings = function(self)
	for _, tab in ipairs(self.tabs) do
		tab.chatTextLines = {}
		for _, m in ipairs(tab.chatMessages) do
			tab.chatTextLines[#tab.chatTextLines + 1] = m:getTextWithPrefix() .. " <LINE> "
		end
	end
end
ISChat.onContextClear = function(self)
	self.chatText.chatTextLines = {}
end

local function message(i)
	return {
		getTextWithPrefix = function()
			return "m" .. i
		end,
	}
end

local function newTab(count)
	local tab = { tabID = 0, chatMessages = {}, chatTextLines = {}, y = 0, laidOut = 0 }
	for i = 1, count do
		tab.chatMessages[i] = message(i)
	end
	-- Vanilla paints what has been appended: the newest `window + 1` lines.
	for i = math.max(1, count - 50), count do
		tab.chatTextLines[#tab.chatTextLines + 1] = "m" .. i .. " <LINE> "
	end
	function tab:paginate()
		self.laidOut = self.laidOut + 1
		self.height = #self.chatTextLines * 14
	end
	function tab:getScrollHeight()
		return self.height or #self.chatTextLines * 14
	end
	function tab:getScrollAreaHeight()
		return 200
	end
	function tab:getYScroll()
		return self.y
	end
	function tab:setYScroll(y)
		local low = -(self:getScrollHeight() - 200)
		self.y = math.max(low, math.min(0, y))
	end
	return tab
end

local function chatOf(tab)
	return { tabs = { tab }, chatText = tab }
end

-- Keep 500, hold 300 messages, show the newest 51, sit at the top.
local tab = newTab(300)
local chat = chatOf(tab)
H.install()
H.setKept(chat, 500)
assert(H.kept() == 500 and H.window() == 50 and #tab.chatMessages == 300)
tab.y = 0
H.tick(chat)
assert(H.window() == 150 and ISChat.maxLine == 150, "scrolling to the top widens the window by one step")
assert(#tab.chatTextLines == 151 and tab.chatTextLines[1] == "m150 <LINE> " and tab.chatTextLines[151] == "m300 <LINE> ")
-- 100 lines were added above: the view stays on the same lines (51 * 14 = 714 px before, 2114 after).
assert(tab:getScrollHeight() == 2114 and tab.y == -1400, "the view is kept in place: " .. tab.y)
assert(not tab.bcHold, "the first frame after the repaint has settled")

-- Reading back through a wide window: a new line is not laid out yet.
H.tick(chat)
assert(tab.bcHold == true, "reading back holds layout")
local laid = tab.laidOut
tab.chatMessages[#tab.chatMessages + 1] = message(301)
tab.chatTextLines[#tab.chatTextLines + 1] = "m301 <LINE> "
tab:paginate()
assert(tab.laidOut == laid and tab.bcStale == true, "a held tab does not lay out")
tab:setYScroll(-100000)
H.tick(chat)
assert(H.window() == 50 and ISChat.maxLine == 50, "back at the newest line the window shrinks")
assert(#tab.chatTextLines == 51 and tab.chatTextLines[51] == "m301 <LINE> ", "and shows the held line")
assert(tab.y == -(tab:getScrollHeight() - 200) and not tab.bcStale)

-- A jump to the top paints every held message at once.
H.revealAll(tab)
assert(H.window() == 500 and #tab.chatTextLines == 301 and tab.chatTextLines[1] == "m1 <LINE> ")

-- Lowering the setting cuts held messages and painted lines; raising it loses nothing.
H.setKept(chat, 100)
assert(H.kept() == 100 and H.window() == 100 and ISChat.maxLine == 100)
assert(#tab.chatMessages == 101 and tab.chatMessages[1].getTextWithPrefix() == "m201", "held messages cut to 101")
assert(#tab.chatTextLines == 101 and tab.chatTextLines[1] == "m201 <LINE> ")
H.setKept(chat, 500)
assert(#tab.chatTextLines == 101 and #tab.chatMessages == 101, "raising the setting loses nothing")
H.setKept(chat, 50)
assert(H.window() == 50 and #tab.chatTextLines == 51 and #tab.chatMessages == 51)

-- A vanilla rebuild paints every held message; the window cuts it back, and
-- clearing the chat clears what is held so it cannot come back.
H.setKept(chat, 500)
for i = 52, 200 do
	tab.chatMessages[#tab.chatMessages + 1] = message(i)
end
chat.updateChatPrefixSettings = ISChat.updateChatPrefixSettings
chat:updateChatPrefixSettings()
assert(#tab.chatTextLines == 51 and tab.chatTextLines[51] == "m200 <LINE> ", "rebuild cut to the window")
chat.chatText = tab
ISChat.onContextClear(chat)
assert(#tab.chatMessages == 0 and #tab.chatTextLines == 0)

-- A message that arrives past the kept size drops the oldest held one.
H.setKept(chat, 50)
local full = newTab(51)
local fullChat = chatOf(full)
ISChat.instance = fullChat
full.chatMessages[52] = message(52)
added(full.chatMessages[52], 0)
assert(#full.chatMessages == 51 and full.chatMessages[1].getTextWithPrefix() == "m2")
