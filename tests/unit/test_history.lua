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
-- Of 30 evicted messages, the painted ones go: all when the oldest painted is
-- the oldest held, 21 when it is the 10th, none when it is past the 30th.
assert(H.paintedEvicted(30, 1) == 30 and H.paintedEvicted(30, 10) == 21 and H.paintedEvicted(30, 40) == 0)
-- The paginator keeps the newest `limit` pieces, and shows the message the
-- limit falls inside in part, so that message counts.
assert(H.reach({ 1, 1, 3, 1 }, 5) == 3 and H.reach({ 1, 1, 3, 1 }, 0) == 4 and H.reach({ 1, 1, 3, 1 }, 2) == 2)
assert(H.reach({ 9 }, 5) == 1)

-- The adapter, against stand-ins that behave as the game's do where it matters.
Events = { OnAddMessage = { Add = function() end } }
ISChat = { maxLine = 50 }
ISChat.updateChatPrefixSettings = function(self)
	for _, tab in ipairs(self.tabs) do
		tab.chatTextLines = {}
		for _, m in ipairs(tab.chatMessages) do
			tab.chatTextLines[#tab.chatTextLines + 1] = m.getTextWithPrefix() .. " <LINE> "
		end
		tab.text = (table.concat(tab.chatTextLines):gsub(" <LINE> $", ""))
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
	local tab = {
		tabID = id,
		maxLines = 500,
		chatMessages = {},
		chatTextLines = {},
		y = 0,
		laidOut = 0,
		height = 0,
		text = "",
		width = 500,
		marginLeft = 0,
		marginRight = 0,
		marginTop = 0,
		marginBottom = 0,
	}
	-- One 14 px line per piece of text.
	function tab:paginate()
		self.laidOut = self.laidOut + 1
		local _, breaks = string.gsub(self.text, "<LINE>", "")
		self.height = self.text == "" and 0 or (breaks + 1) * 14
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
	tab.text = (table.concat(lines):gsub(" <LINE> $", ""))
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
assert(H.hasOlder(a), "older messages can be painted")

-- At the top of what is painted: 100 older lines are added above, as they
-- were made from their messages, and lines the mod did not make are kept.
a.chatTextLines[1] = "decorated m250 <LINE> "
a.y = 0
H.tick(chat, 1000, false)
assert(#a.chatTextLines == 151 and a.chatTextLines[1] == "m150 <LINE> " and a.chatTextLines[151] == "m300 <LINE> ")
assert(a.chatTextLines[101] == "decorated m250 <LINE> ", "another mod's line is not rewritten")
-- 100 lines of 14 px went in above: the view moves down by exactly 1400 px.
assert(a.height == 2114 and a.y == -1400, "view kept in place: " .. a.y)
assert(ISChat.maxLine == 50, "vanilla's limit is left alone")

-- Reading back: new lines are kept but not laid out, and each keeps the oldest line.
H.tick(chat, 1010, false)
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
b.y = -100000
for i = 301, 310 do
	deliver(b, i)
end
assert(#b.chatTextLines == 51 and not b.bcGrown and b.laidOut > 300)

-- Growing again measures where the reader was after the held lines are laid
-- out, so the 20 new lines at the bottom do not move the view: 171 lines at
-- 14 px is 2394 px; 100 more above make 3794; the shift is 1400.
a.y = 0
H.tick(chat, 2000, false)
assert(#a.chatTextLines == 271 and a.chatTextLines[1] == "m50 <LINE> ")
assert(a.height == 3794 and a.y == -1400, "view kept in place after held lines: " .. a.y)

-- Switching tabs leaves a reader's place alone.
chat.chatText = b
H.tick(chat, 2010, false)
chat.chatText = a
H.tick(chat, 2020, false)
assert(#a.chatTextLines == 271 and a.bcHold == true and a.y == -1400)

-- Paced while the thumb is dragged: one growth, then none until 400 ms pass.
local g = newTab(5)
chat.tabs[3] = g
for i = 1, 300 do
	deliver(g, i)
end
chat.chatText = g
g.y = 0
H.tick(chat, 5000, true)
assert(#g.chatTextLines == 151)
g.y = 0
H.tick(chat, 5100, true)
assert(#g.chatTextLines == 151, "no second growth within 400 ms of a drag")
g.y = 0
H.tick(chat, 5500, true)
assert(#g.chatTextLines == 251)
chat.chatText = a
chat.tabs[3] = nil

-- Lowering the setting while 30 lines arrived unseen. The reader is 200 lines
-- (2800 px) down in the old picture, on m250. Messages m1-m150 expire and m50-m150
-- go from the lines; the reader's text survives and stays where it is: the
-- picture moves up by the 101 lines cut above (1414 px), so 14 px above the top
-- of the picture is the first line of what they were reading... worked out below.
for i = 321, 350 do
	deliver(a, i)
end
assert(#a.chatTextLines == 301 and #a.chatMessages == 350)
a.y = -2800
H.setKept(chat, 200)
assert(#a.chatMessages == 200 and a.chatMessages[1].getTextWithPrefix() == "m151")
assert(#a.chatTextLines == 200 and a.chatTextLines[1] == "m151 <LINE> " and a.chatTextLines[200] == "m350 <LINE> ")
-- m250 was the 201st line of the old picture (2800 / 14); it is the 100th now: 99 lines = 1386 px down.
assert(a.y == -1386, "reader kept on the same message: " .. a.y)

H.setKept(chat, 500)

-- A prefix toggle redraws at once with one layout, keeps the window and the
-- reader's share of the text, and holds grown tabs not on show.
local d = newTab(6)
chat.tabs[3] = d
for i = 1, 300 do
	deliver(d, i)
end
d.y = 0
chat.chatText = d
H.tick(chat, 9000, false)
assert(#d.chatTextLines == 151)
H.tick(chat, 9010, false)
assert(d.bcHold == true)
d.y = -700
chat.chatText = a
a.y = -1386
local rows = #a.chatTextLines
local before = a.laidOut
chat.updateChatPrefixSettings = ISChat.updateChatPrefixSettings
chat:updateChatPrefixSettings()
assert(#a.chatTextLines == rows, "the toggle keeps the window")
assert(a.laidOut == before + 1, "one layout for the toggle, held while vanilla rebuilt")
assert(a.y == -1386, "the same share of the text: " .. a.y)
assert(#b.chatTextLines == 51 and #b.chatMessages == 200, "cut by the lowered setting earlier")
assert(#d.chatTextLines == 151 and d.bcHold == true, "a grown tab not on show is held again")
local laidD = d.laidOut
deliver(d, 301)
deliver(d, 302)
assert(d.laidOut == laidD, "so a background tab pays no layout per message")

-- A mark added after the toggle by the mention listener is what the next
-- delivery makes good, not the plain copy.
d.chatTextLines[1] = "@ " .. d.chatTextLines[1]
H.recapture(chat)
deliver(d, 303)
assert(d.chatTextLines[1]:sub(1, 2) == "@ ", "the mark survives")

-- Resizing a held tab lays it out at once.
local laidA = a.laidOut
a.bcHold = true
a.width = 300
a:paginate()
assert(a.laidOut == laidA + 1 and not a.bcStale, "a changed width is laid out, not held")

-- A jump to the oldest line lays out held lines and lands on what is still there.
local e = newTab(7)
chat.tabs[4] = e
for i = 1, 500 do
	deliver(e, i)
end
chat.chatText = e
H.revealAll(e)
assert(#e.chatTextLines == 500 and e.chatTextLines[1] == "m1 <LINE> ")
e.y = 0
H.tick(chat, 12000, false)
assert(e.bcHold == true)
for i = 501, 530 do
	deliver(e, i)
end
assert(#e.chatMessages == 500 and e.chatTextLines[1] == "m31 <LINE> ", "expired lines go with their messages")
assert(e.text:sub(1, 3) == "m1 " or e.bcStale, "the picture still shows them")
H.revealAll(e)
assert(not e.bcStale and e.text:sub(1, 4) == "m31 " and e.y == 0, "the jump lands on the oldest message that is left")

-- Another mod's extra row among the painted ones leaves no gap behind it.
local f = newTab(8)
chat.tabs[5] = f
for i = 1, 100 do
	deliver(f, i)
end
f.chatTextLines[#f.chatTextLines + 1] = "synthetic <LINE> "
chat.chatText = f
H.revealAll(f)
assert(#f.chatTextLines == 100 and f.chatTextLines[48] == "m49 <LINE> " and f.chatTextLines[49] == "m50 <LINE> ")
assert(f.chatTextLines[100] == "synthetic <LINE> " and f.chatTextLines[1] == "m2 <LINE> ")

-- Back at the newest line the window is cut back in a single layout.
chat.chatText = a
a.bcHold = true
H.tick(chat, 13000, false)
a.y = -100000
local pre = a.laidOut
H.tick(chat, 13010, false)
assert(#a.chatTextLines == 51 and not a.bcGrown and a.bcHold == false)
assert(a.laidOut == pre + 1, "one layout on return to the bottom, not two")
assert(a.y == -(51 * 14 - 200), "at the newest line")

-- Messages with line breaks: the paginator keeps 6 pieces, so only 3 two-piece messages reach.
local c = newTab(2)
c.maxLines = 6
chat.tabs[6] = c
for i = 1, 10 do
	deliver(c, i, "m" .. i .. "\nmore")
end
H.revealAll(c)
assert(#c.chatTextLines == 10 and not c.bcGrown, "nothing older than the paginator shows is painted")
