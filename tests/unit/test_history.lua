-- The chat history window. Expected numbers are worked out by hand: vanilla
-- settles at maxLine + 1 = 51 lines, a piece of text is 14 px tall, the chat
-- area 200 px, the paginator shows the newest 500 pieces (maxLines), and the
-- game's setYScroll clamps to [-(scrollHeight - 200), 0] (ISUIElement.lua).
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
-- Rows of 3 pieces with a limit of 10: the newest 3 rows are 9 pieces, so the 4th shows 1 of its 3.
local first, keep = H.visibleFrom({ 3, 3, 3, 3, 3 }, 10)
assert(first == 2 and keep == 1)
first, keep = H.visibleFrom({ 3, 3, 3, 3 }, 12)
assert(first == 1 and keep == 3, "an exact fit shows the whole row")
first, keep = H.visibleFrom({ 3, 3 }, 0)
assert(first == 1 and keep == 3, "no limit shows everything")
first, keep = H.visibleFrom({ 2, 2 }, 10)
assert(first == 1 and keep == 2, "fewer pieces than the limit shows everything")

-- The adapter, against stand-ins that behave as the game's do where it matters.
Events = { OnAddMessage = { Add = function() end } }
ISChat = { maxLine = 50 }
-- A line is 14 px tall (a piece of text, above).
UIFont = { Small = 1 }
getTextManager = function()
	return {
		getFontFromEnum = function()
			return {
				getLineHeight = function()
					return 14
				end,
			}
		end,
	}
end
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

-- ISChat:onContextClear (ISChat.lua): the rows go, the messages stay, layout is the panel's.
ISChat.onContextClear = function(self)
	self.chatText.chatTextLines = {}
	self.chatText.text = ""
	self.chatText:paginate()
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
		laidPieces = {},
	}
	-- One line per piece of text (a piece ends at a separator or a line break): 14 px, or 20 px
	-- through the rest of a row after a piece with a <BIG> tag. Only the newest `maxLines` pieces
	-- are laid out, as in the paginator, so a tag on a piece that is cut off does not count.
	function tab:paginate()
		self.laidOut = self.laidOut + 1
		local all = {}
		if self.text ~= "" then
			for row in string.gmatch(self.text:gsub("<LINE>", "\1") .. "\1", "(.-)\1") do
				local start = true
				for piece in string.gmatch(row .. "\n", "(.-)\n") do
					all[#all + 1] = { text = (piece:gsub("^%s+", ""):gsub("%s+$", "")), start = start }
					start = false
				end
			end
		end
		local shown = math.min(#all, self.maxLines or #all)
		self.laidPieces, self.laidHeights = {}, {}
		local big, total = false, 0
		for i = #all - shown + 1, #all do
			local piece = all[i]
			if piece.start then
				big = false
			end
			local text = piece.text
			if text:find("<BIG>", 1, true) then
				big = true
				text = text:gsub("<BIG>", "")
			end
			self.laidPieces[#self.laidPieces + 1] = text
			local h = big and 20 or 14
			self.laidHeights[#self.laidHeights + 1] = h
			total = total + h
		end
		self.height = total
		self.top = self.laidPieces[1]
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

-- The piece of text at the top of the picture, from what was laid out last.
local function viewTop(tab)
	local at = 0
	for i, h in ipairs(tab.laidHeights) do
		if at + h > -tab.y then
			return tab.laidPieces[i]
		end
		at = at + h
	end
	return nil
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
assert(a.bcOldest == a.chatMessages[250], "the oldest painted message is known by identity")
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
-- (2800 px) down in the old picture, on m250. The 150 oldest messages go and 101
-- lines are cut from the top; the picture moves up by the 101 lines (1414 px).
for i = 321, 350 do
	deliver(a, i)
end
assert(#a.chatTextLines == 301 and #a.chatMessages == 350)
a.y = -2800
H.setKept(chat, 200)
assert(#a.chatMessages == 200 and a.chatMessages[1].getTextWithPrefix() == "m151")
assert(#a.chatTextLines == 200 and a.chatTextLines[1] == "m151 <LINE> " and a.chatTextLines[200] == "m350 <LINE> ")
-- m250 was the 201st line of the old picture (2800 / 14); it is the 100th now: 99 lines = 1386 px down.
assert(a.y == -1386 and viewTop(a) == "decorated m250", "reader kept on the same message: " .. a.y)

H.setKept(chat, 500)

-- A prefix toggle redraws at once with one layout, keeps the window and the
-- reader's place, and holds grown tabs not on show.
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
-- Vanilla's rebuild is held (no layout of its own); the mod lays out the tab once. Measuring the
-- parts above the reader before and after takes block layouts of its own, which are not counted here.
assert(a.y == -1386 and viewTop(a) == "m250", "the same text: " .. a.y)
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
chat.tabs[3] = nil

-- A prefix toggle after 30 lines expired from the top of a held 500-line
-- window: m350 is 3 px into view before it and stays 3 px into view.
local j = newTab(9)
chat.tabs[3] = j
for i = 1, 500 do
	deliver(j, i)
end
chat.chatText = j
H.revealAll(j)
assert(#j.chatTextLines == 500)
j.y = -(349 * 14 + 3)
H.tick(chat, 20000, false)
assert(j.bcHold == true and viewTop(j) == "m350")
for i = 501, 530 do
	deliver(j, i)
end
assert(#j.bcDropped == 30 and j.bcAppended == 30)
chat.updateChatPrefixSettings = ISChat.updateChatPrefixSettings
chat:updateChatPrefixSettings()
assert(j.chatMessages[1].getTextWithPrefix() == "m31" and #j.chatTextLines == 500)
-- m350 is the 320th row now (350 - 30): 319 rows and 3 px.
assert(j.y == -(319 * 14 + 3) and viewTop(j) == "m350", "toggle after expired rows: " .. j.y)
chat.tabs[3] = nil

-- Lowering at the paginator cutoff. 300 messages of 3 pieces: the paginator shows the newest 500 pieces,
-- so after opening the history the oldest row shows 2 of its 3 pieces. The reader is at first280 with
-- 130 messages held unseen; lowering retention to 200 keeps them on first280 (the 48th piece of the
-- new picture, whose first row also shows 2 pieces).
local k = newTab(10)
chat.tabs[3] = k
local function three(i)
	return "first" .. i .. "\nmid\nlast"
end
for i = 1, 300 do
	deliver(k, i, three(i))
end
chat.chatText = k
H.revealAll(k)
-- 167 messages reach (167 x 3 = 501 pieces): m134 to m300.
assert(#k.chatTextLines == 167 and k.chatMessages[134] and k.bcOldest == k.chatMessages[134])
-- The top of m280 in the picture: m134 shows 2 pieces, then 146 messages of 3: (2 + 145 * 3) x 14 px.
k.y = -((2 + 145 * 3) * 14)
assert(viewTop(k) == "first280")
H.tick(chat, 21000, false)
assert(k.bcHold == true)
for i = 301, 430 do
	deliver(k, i, three(i))
end
H.setKept(chat, 200)
assert(#k.chatMessages == 200 and #k.chatTextLines == 200 and k.chatTextLines[1]:find("first231", 1, true))
assert(viewTop(k) == "first280" and k.y == -658, "reader kept at the cutoff: " .. k.y .. " " .. tostring(viewTop(k)))
chat.tabs[3] = nil
H.setKept(chat, 500)

-- Resizing a held tab lays out the lines it has now, including the one put back.
local r = newTab(11)
chat.tabs[3] = r
for i = 1, 300 do
	deliver(r, i)
end
chat.chatText = r
r.y = 0
H.tick(chat, 22000, false)
H.tick(chat, 22010, false)
assert(r.bcHold == true and #r.chatTextLines == 151)
deliver(r, 301)
assert(#r.chatTextLines == 152 and r.bcStale == true)
local laidR = r.laidOut
r.width = 300
r:paginate()
assert(r.laidOut == laidR + 1 and not r.bcStale, "a changed width is laid out, not held")
assert(r.top == "m150", "from the first line it has, not vanilla's older text: " .. tostring(r.top))
chat.tabs[3] = nil

-- Expired rows are not collected without end: once as many have left as the picture had, none of it
-- remains and nothing more is kept. 500 rows held while 1001 messages arrive.
local h = newTab(12)
chat.tabs[3] = h
for i = 1, 500 do
	deliver(h, i)
end
chat.chatText = h
H.revealAll(h)
h.y = 0
H.tick(chat, 23000, false)
assert(h.bcHold == true)
for i = 501, 1501 do
	deliver(h, i)
end
assert(h.bcLost == true and h.bcDropped == nil, "the list of expired rows stopped growing: " .. tostring(h.bcDropped))
assert(#h.chatMessages == 500 and h.chatMessages[1].getTextWithPrefix() == "m1002")
-- Nothing the reader saw is left: a jump shows the oldest line of what is kept.
H.revealAll(h)
assert(#h.chatTextLines == 500 and h.chatTextLines[1] == "m1002 <LINE> " and h.y == 0 and not h.bcStale)
chat.tabs[3] = nil

-- A jump to the oldest line lays out held lines and lands on what is still there.
local e = newTab(7)
chat.tabs[3] = e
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
assert(e.top == "m1", "the picture still shows them")
H.revealAll(e)
assert(not e.bcStale and e.top == "m31" and e.y == 0, "the jump lands on the oldest message that is left")
chat.tabs[3] = nil

-- Another mod's extra row among the painted ones leaves no gap behind it, and the
-- oldest message that fits (m1) is painted.
local f = newTab(8)
chat.tabs[3] = f
for i = 1, 100 do
	deliver(f, i)
end
f.chatTextLines[#f.chatTextLines + 1] = "synthetic <LINE> "
chat.chatText = f
H.revealAll(f)
assert(#f.chatTextLines == 101 and f.chatTextLines[1] == "m1 <LINE> " and f.chatTextLines[49] == "m49 <LINE> ")
assert(f.chatTextLines[50] == "m50 <LINE> " and f.chatTextLines[101] == "synthetic <LINE> ")
chat.tabs[3] = nil

-- Two messages with the same text: the boundary is found by message, not by text.
local s2 = newTab(13)
chat.tabs[3] = s2
for i = 1, 100 do
	deliver(s2, i, (i == 42 or i == 50) and "same" or nil)
end
chat.chatText = s2
H.revealAll(s2)
assert(#s2.chatTextLines == 100, "no message is skipped: " .. #s2.chatTextLines)
for i = 1, 100 do
	local want = ((i == 42 or i == 50) and "same" or ("m" .. i)) .. " <LINE> "
	assert(s2.chatTextLines[i] == want, "row " .. i .. " is " .. s2.chatTextLines[i])
end
chat.tabs[3] = nil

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
chat.tabs[3] = c
for i = 1, 10 do
	deliver(c, i, "m" .. i .. "\nmore")
end
H.revealAll(c)
assert(#c.chatTextLines == 10 and not c.bcGrown, "nothing older than the paginator shows is painted")

-- Clear means cleared, through the game's ISChat:onContextClear: the messages before the rows that are
-- left are forgotten for that tab, what is drawn is laid out at once even while held, and nothing from
-- before comes back by a jump, a toggle or a message in the same frame.
local q = newTab(14)
chat.tabs[4] = q
for i = 1, 100 do
	deliver(q, i)
end
chat.chatText = q
H.revealAll(q)
q.y = -(3 * 14)
H.tick(chat, 24000, false)
assert(q.bcHold == true and viewTop(q) == "m4", "reading back, held")
ISChat.onContextClear(chat)
assert(#q.chatMessages == 0 and #q.chatTextLines == 0, "nothing is kept")
assert(#q.laidPieces == 0 and q.y == 0 and not q.bcHold and not q.bcStale, "and nothing old is drawn")
assert(not H.hasOlder(q))
-- Jump to Newest, a toggle and a message on the same frame bring nothing back.
H.toBottom(q)
chat:updateChatPrefixSettings()
deliver(q, 101)
deliver(b, 999)
for i = 102, 110 do
	deliver(q, i)
end
H.revealAll(q)
assert(#q.chatMessages == 10 and #q.chatTextLines == 10 and q.chatTextLines[1] == "m101 <LINE> ")
assert(not H.hasOlder(q), "no line from before the clear is offered")
chat:updateChatPrefixSettings()
assert(#q.chatTextLines == 10 and q.chatTextLines[1] == "m101 <LINE> ")
chat.tabs[4] = nil

-- A Clear of a tab that was never grown, then one message on the same frame as the next.
local q2 = newTab(16)
chat.tabs[4] = q2
deliver(q2, 1)
chat.chatText = q2
ISChat.onContextClear(chat)
deliver(q2, 2)
H.revealAll(q2)
assert(#q2.chatMessages == 1 and #q2.chatTextLines == 1 and q2.chatTextLines[1] == "m2 <LINE> ")
chat.tabs[4] = nil

-- Another mod removing one row it had added is not a Clear: no message is discarded.
local q3 = newTab(17)
chat.tabs[4] = q3
for i = 1, 100 do
	deliver(q3, i)
end
q3.chatTextLines[#q3.chatTextLines + 1] = "synthetic <LINE> "
deliver(b, 998)
table.remove(q3.chatTextLines)
deliver(q3, 101)
deliver(b, 997)
assert(#q3.chatMessages == 101, "kept: " .. #q3.chatMessages)
chat.chatText = q3
H.revealAll(q3)
assert(#q3.chatTextLines == 101 and q3.chatTextLines[1] == "m1 <LINE> ")
chat.tabs[4] = nil

-- A prefix toggle with the reader 3 px into a row the paginator shows in part: 300 messages of 3 pieces;
-- the oldest row shows 2 of its pieces (its mid first), and stays 3 px into it after the toggle.
local pr = newTab(15)
chat.tabs[4] = pr
for i = 1, 300 do
	deliver(pr, i, three(i))
end
chat.chatText = pr
H.revealAll(pr)
assert(#pr.chatTextLines == 167)
pr.y = -3
-- The pieces shown start with the last two of message 134 ("mid", "last") and then first135.
assert(viewTop(pr) == "mid" and pr.laidPieces[2] == "last" and pr.laidPieces[3] == "first135")
chat.updateChatPrefixSettings = ISChat.updateChatPrefixSettings
chat:updateChatPrefixSettings()
assert(#pr.chatTextLines == 167)
assert(pr.y == -3 and viewTop(pr) == "mid" and pr.laidPieces[3] == "first135", "kept on the partly shown row: " .. pr.y)
chat.tabs[4] = nil

-- A prefix toggle after a message arrived while reading back: 300 messages of 3 pieces, the reader 3 px
-- into the second piece of message 135 (28 px for the 2 shown pieces of 134, 14 for first135, 3 into mid135).
-- One more message arrives held; the paginator's cutoff then moves into message 135 (it shows 2 of 3), and
-- after the toggle the reader is still 3 px into mid135, now the first piece shown.
local rr = newTab(18)
chat.tabs[4] = rr
for i = 1, 300 do
	deliver(rr, i, three(i))
end
chat.chatText = rr
H.revealAll(rr)
rr.y = -(28 + 14 + 3)
assert(viewTop(rr) == "mid" and rr.laidPieces[3] == "first135")
H.tick(chat, 25000, false)
assert(rr.bcHold == true)
deliver(rr, 301, three(301))
chat.updateChatPrefixSettings = ISChat.updateChatPrefixSettings
chat:updateChatPrefixSettings()
assert(rr.y == -3 and viewTop(rr) == "mid" and rr.laidPieces[3] == "first136", "kept 3 px into mid135: " .. rr.y)
chat.tabs[4] = nil

-- In a partly shown row whose surviving part changes height: 300 messages of 3 pieces, the first with a
-- <BIG> tag that makes the row's pieces 20 px. After one held message the paginator's cutoff cuts the
-- tag of message 135 off, so the part of it that stays in view (mid, last) goes from 40 px to 28 px. A
-- reader 1 px into "last" (21 px into that part, of 40) is 21/40 of the way into it afterwards:
-- 14.7 px of 28, still on "last".
local ph = newTab(19)
chat.tabs[4] = ph
for i = 1, 300 do
	deliver(ph, i, "<BIG>first" .. i .. "\nmid\nlast")
end
chat.chatText = ph
H.revealAll(ph)
-- message 134 shows mid, last at 14 px (its tag is cut off); 135 is first (20), mid (20), last (20).
ph.y = -(28 + 20 + 20 + 1)
assert(viewTop(ph) == "last" and ph.laidPieces[5] == "last" and ph.laidPieces[6] == "first136")
H.tick(chat, 26000, false)
assert(ph.bcHold == true)
deliver(ph, 301, "<BIG>first301\nmid\nlast")
chat.updateChatPrefixSettings = ISChat.updateChatPrefixSettings
chat:updateChatPrefixSettings()
assert(ph.laidPieces[1] == "mid" and ph.laidPieces[2] == "last" and ph.laidPieces[3] == "first136")
assert(math.abs(ph.y + 14.7) < 0.05 and viewTop(ph) == "last", "same share of the surviving part: " .. ph.y)
chat.tabs[4] = nil

-- The anchored row ages out: history 100, m1-m100, jump to the oldest, the reader 3 px into m1, m101 arrives
-- held (m1 leaves retention), then a prefix toggle. It must not fail, and the reader goes to the top of the
-- oldest row kept (m2).
H.setKept(chat, 100)
local ao = newTab(20)
chat.tabs[4] = ao
for i = 1, 100 do
	deliver(ao, i)
end
chat.chatText = ao
H.revealAll(ao)
assert(#ao.chatTextLines == 100 and ao.chatTextLines[1] == "m1 <LINE> ")
ao.y = -3
H.tick(chat, 27000, false)
assert(ao.bcHold == true and viewTop(ao) == "m1")
deliver(ao, 101)
assert(ao.chatMessages[1].getTextWithPrefix() == "m2" and #ao.bcDropped == 1)
chat.updateChatPrefixSettings = ISChat.updateChatPrefixSettings
chat:updateChatPrefixSettings()
assert(#ao.chatTextLines == 100 and ao.chatTextLines[1] == "m2 <LINE> ")
assert(ao.y == 0 and viewTop(ao) == "m2", "the top of the oldest row kept: " .. ao.y)
chat.tabs[4] = nil
H.setKept(chat, 500)

-- A reader at the newest line stays there when the text grows under a view that did
-- not move: the game follows a new line only when its scroll bar reads exactly the
-- bottom, and a layout a few pixels taller (seen at join: 184 of 188) stops that.
assert(H.repins(true, false, false) == true)
-- The reader scrolled (the view moved): their place is theirs.
assert(H.repins(true, true, false) == false)
-- Still at the newest line: nothing to do.
assert(H.repins(true, false, true) == false)
-- Not at the newest line before (reading back): new lines never pull the view down.
assert(H.repins(false, false, false) == false)
-- Never seen before (no pinned state yet): left as it is.
assert(H.repins(nil, false, false) == false)

-- A tab seen for the first time counts as read at its newest line within one line of
-- the bottom. Bottom = -(scrollH - area): at join 324 tall in 136 is -188, the view
-- at -184 is 4 px short, inside a 14 px line; at -170 it is 18 px short, outside.
assert(H.firstPinned(-184, 324, 136, 14) == true)
assert(H.firstPinned(-188, 324, 136, 14) == true)
assert(H.firstPinned(-170, 324, 136, 14) == false)
-- At the top of a long text it is being read back, not followed.
assert(H.firstPinned(0, 324, 136, 14) == false)
-- Text shorter than the area is always at its newest line.
assert(H.firstPinned(0, 100, 136, 14) == true)

-- Through History.tick, on a tab of its own. Lines are 14 px in a 200 px area, so the
-- newest line is at y = -(14 * lines - 200).
local p = newTab(7)
chat.tabs[#chat.tabs + 1] = p
chat.chatText = p
for i = 1, 20 do
	deliver(p, i)
end
p:setYScroll(-10000)
H.tick(chat, 9000, false)
assert(p.y == -80, "20 lines, at the newest: " .. p.y)
-- Five lines arrive and the game does not follow (its bar was not exactly at the bottom):
-- the reader, who did not move, is put back at the newest line, 25 lines: -150.
for i = 21, 25 do
	deliver(p, i)
end
assert(p.y == -80)
H.tick(chat, 9010, false)
assert(p.y == -150, "followed to the newest line: " .. p.y)
-- Five more arrive, and in the same frame the reader pages up to where the view was a
-- frame ago (-150, now 70 px above the newest line at -220): the reader moved, so the
-- view stays where they put it.
for i = 26, 30 do
	deliver(p, i)
end
p:setYScroll(-150)
p.bcUserScroll = true
H.tick(chat, 9020, false)
assert(p.y == -150, "a reader who scrolled is not pulled back: " .. p.y)
-- Reading back now: more lines never pull the view down.
for i = 31, 35 do
	deliver(p, i)
end
H.tick(chat, 9030, false)
assert(p.y == -150, "reading back stays put: " .. p.y)
