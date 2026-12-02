-- The chat history window. Expected numbers are worked out by hand: vanilla
-- settles at maxLine + 1 = 51 lines, a line is 14 px, the chat area 200 px, and
-- the game's setYScroll clamps to [-(scrollHeight - 200), 0] (ISUIElement.lua).
local H = require("BetterChat/UI/History")

assert(H.clamp(10) == 50 and H.clamp(9999) == 500 and H.clamp(200) == 200)
assert(H.clamp(nil) == 50 and H.clamp(0 / 0) == 50)
assert(H.nextWindow(51, 500) == 151 and H.nextWindow(450, 500) == 500 and H.nextWindow(51, 100) == 100)
assert(H.wantsOlder(true, true, 51, 300) and not H.wantsOlder(true, true, 51, 51))
assert(not H.wantsOlder(false, true, 51, 300) and not H.wantsOlder(true, false, 51, 300))
assert(H.wantsShrink(true, true, true) and not H.wantsShrink(false, true, true))
assert(not H.wantsShrink(true, true, false) and not H.wantsShrink(true, false, true))
assert(H.holds(true, false) and not H.holds(true, true) and not H.holds(false, false))
assert(H.excess(51, 51) == 0 and H.excess(60, 51) == 9 and H.excess(10, 51) == 0)
-- The paginator keeps the newest `limit` pieces: 1 + 1 + 3 = 5 of the newest three messages fit 5 pieces.
assert(H.reach({ 1, 1, 3, 1 }, 5) == 3 and H.reach({ 1, 1, 3, 1 }, 0) == 4 and H.reach({ 1, 1, 3, 1 }, 2) == 1)
assert(H.reach({ 9 }, 5) == 0)

-- The adapter, against stand-ins that behave as the game's do where it matters.
Events = { OnAddMessage = { Add = function() end } }
ISChat = { maxLine = 50 }
ISChat.updateChatPrefixSettings = function(self)
	for _, tab in ipairs(self.tabs) do
		tab.chatTextLines = {}
		for _, m in ipairs(tab.chatMessages) do
			tab.chatTextLines[#tab.chatTextLines + 1] = m.getTextWithPrefix() .. " <LINE> "
		end
		tab.text = table.concat(tab.chatTextLines)
		tab:paginate()
	end
end

local function message(i, text)
	return {
		getTextWithPrefix = function()
			return text or ("m" .. i)
		end,
	}
end

local function newTab(id)
	local tab = { tabID = id, maxLines = 500, chatMessages = {}, chatTextLines = {}, y = 0, laidOut = 0, height = 0 }
	function tab:paginate()
		self.laidOut = self.laidOut + 1
		self.height = #self.chatTextLines * 14
	end
	function tab:getScrollHeight()
		return self.height
	end
	function tab:getScrollAreaHeight()
		return 200
	end
	function tab:getYScroll()
		return self.y
	end
	function tab:setYScroll(y)
		self.y = math.max(-math.max(0, self.height - 200), math.min(0, y))
	end
	return tab
end

-- What ISChat.addLineInChat does (ISChat.lua), then the mod's listener.
local function deliver(tab, i, text)
	local m = message(i, text)
	local lines = tab.chatTextLines
	if #lines > ISChat.maxLine then
		table.remove(lines, 1)
	end
	lines[#lines + 1] = (text or ("m" .. i)) .. " <LINE> "
	tab.text = table.concat(lines)
	tab.chatMessages[#tab.chatMessages + 1] = m
	tab:paginate()
	H.onMessage(m, tab.tabID)
end

local a, b = newTab(0), newTab(1)
local chat = { tabs = { a, b }, chatText = a }
ISChat.instance = chat
H.install()
H.setKept(chat, 500)
for i = 1, 300 do
	deliver(a, i)
	deliver(b, i)
end
assert(#a.chatTextLines == 51 and #a.chatMessages == 300 and ISChat.maxLine == 50)

-- At the top of what is painted: 100 older lines are added above, as they
-- were made from their messages, and lines the mod did not make are kept.
a.chatTextLines[1] = "decorated m250 <LINE> "
a.y = 0
H.tick(chat)
assert(#a.chatTextLines == 151 and a.chatTextLines[1] == "m150 <LINE> " and a.chatTextLines[151] == "m300 <LINE> ")
assert(a.chatTextLines[101] == "decorated m250 <LINE> ", "another mod's line is not rewritten")
-- 100 lines of 14 px went in above: the view moves down by exactly 1400 px.
assert(a.height == 2114 and a.y == -1400, "view kept in place: " .. a.y)
assert(ISChat.maxLine == 50, "vanilla's limit is left alone")

-- Reading back: new lines are kept but not laid out, and each keeps the oldest line.
H.tick(chat)
assert(a.bcHold == true)
local laid = a.laidOut
for i = 301, 320 do
	deliver(a, i)
end
assert(a.laidOut == laid and a.bcStale == true, "a held tab does not lay out")
assert(#a.chatTextLines == 171 and #a.chatMessages == 320, "the grown window keeps growing with the messages")

-- A muted author's line is never added: nothing to put back.
H.onMessage(message(0), 0)
assert(#a.chatTextLines == 171)

-- Another tab is not held back or grown while this one reads back (vanilla's
-- own cost, 51 lines, whatever the kept size).
for i = 301, 310 do
	deliver(b, i)
end
assert(#b.chatTextLines == 51 and not b.bcGrown and b.laidOut > 300)

-- Growing again measures where the reader was after the held lines are laid
-- out, so the 20 new lines at the bottom do not move the view: 171 lines at
-- 14 px is 2394 px; 100 more above make 3794; the shift is 1400.
a.y = 0
H.tick(chat)
assert(#a.chatTextLines == 271 and a.chatTextLines[1] == "m50 <LINE> ")
assert(a.height == 3794 and a.y == -1400, "view kept in place after held lines: " .. a.y)

-- Switching tabs leaves a reader's place alone.
chat.chatText = b
b.y = -100000
H.tick(chat)
chat.chatText = a
H.tick(chat)
assert(#a.chatTextLines == 271 and a.bcHold == true and a.y == -1400)

-- A prefix toggle redraws a held tab at once; a grown tab keeps its lines.
a.bcHold = true
local before = a.laidOut
chat.updateChatPrefixSettings = ISChat.updateChatPrefixSettings
chat:updateChatPrefixSettings()
assert(a.laidOut > before, "the toggle is laid out at once, not held")
assert(#b.chatTextLines == 51 and #b.chatMessages == 310 and b.chatTextLines[51] == "m310 <LINE> ")
a.y = -1400
a.bcHold = true

-- Lowering the setting cuts held messages and painted lines. A reader whose
-- lines were cut goes to the top of what is left, not to the newest line.
H.tick(chat)
H.setKept(chat, 100)
assert(#a.chatMessages == 100 and #a.chatTextLines == 100)
assert(a.y == 0, "reader of cut lines is at the top, not snapped to the bottom: " .. a.y)
assert(#b.chatMessages == 100 and #b.chatTextLines == 51)

-- Back at the newest line the window is cut back in a single layout.
H.setKept(chat, 500)
a.y = 0
H.tick(chat)
assert(#a.chatTextLines > 51)
a.y = -100000
local pre = a.laidOut
H.tick(chat)
assert(#a.chatTextLines == 51 and not a.bcGrown and a.bcHold == false)
assert(a.laidOut == pre + 1, "one layout on return to the bottom, not two")
assert(a.y == -(51 * 14 - 200), "at the newest line")

-- Jump to the oldest line paints everything the paginator can show.
H.revealAll(a)
assert(#a.chatTextLines == #a.chatMessages and #a.chatMessages <= 500)

-- Messages with line breaks: the paginator keeps 6 pieces, so only 3 two-piece messages reach.
local c = newTab(2)
c.maxLines = 6
chat.tabs[3] = c
for i = 1, 10 do
	deliver(c, i, "m" .. i .. "\nmore")
end
H.revealAll(c)
assert(#c.chatTextLines == 10 and not c.bcGrown, "nothing older than the paginator shows is painted")
