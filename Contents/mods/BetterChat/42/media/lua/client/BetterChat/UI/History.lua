-- How many chat lines each tab keeps, and how many it paints.
--
-- Vanilla paints a tab by joining every kept line into one text and laying it
-- out again for each new message. Measured in the game's own Kahlua, that costs
-- 5.8 ms per message at the default 50 lines, 12.5 ms at 100, 29 ms at 200 and
-- about 100 ms at 500 (docs/ui-benchmark.md), because the layout work grows
-- faster than the number of lines. So a tab paints only vanilla's own few
-- lines and keeps the older messages aside: reading the latest messages costs
-- what it always did, whatever the kept size. When the player scrolls up to the
-- top of what is painted, that tab's window grows by STEP lines (all of them
-- for a jump to the top); when they come back to the newest line it is cut back.
-- While a tab's window is grown and the player is reading back, new messages
-- are laid out only once they return to the bottom, since they cannot see them.
--
-- Each tab has its own window. ISChat.maxLine is never written: vanilla's
-- limit (or another mod's raised one) defines the base window.
--
-- Choices made here, not the game's: the largest size offered is 500 (the chat
-- text panel is created with maxLines = 500; it paints no more), and each tab's
-- held messages (tab.chatMessages, which vanilla never trims) are cut to the
-- kept size, so a timestamp, tag or font toggle redraws at most that many lines
-- instead of the whole session.
--
-- Every change to what a tab paints (growing, cutting back, lowering the setting,
-- a jump, a timestamp/tag/font toggle, a resize or a scroll bar margin) goes
-- through the same few routines below, which keep the reader on the text they
-- were reading. The panel exposes no per-message geometry, so the place is kept
-- by measuring, with the game's own layout call at the same width, what stands
-- above the reader before and after (rows added or cut above, and rows that
-- expired from the top while the tab was held, each counted only where the
-- paginator shows them: it keeps the newest 500 pieces, so a row can show in
-- part); the boundary of the painted window is found by message identity.
-- After a toggle the part below that is shared scales with the change in its
-- height, since the text itself reflows; a width change keeps the same share.
-- Once as many rows have expired as the picture had, no place can be kept and
-- the view goes to the newest line (if the reader was on it) or the oldest.
--
-- A filtered stream-tab view (UI/View.lua) is a tab of its own as far as this
-- file is concerned: a panel with its own held messages and rows. The view
-- module tells this one where to find the tabs and which one is on show
-- (History.setSource), and gets the same windowing, holding and place keeping.
--
-- The pure planning functions take plain numbers. The adapter below is the
-- only part that touches the chat window. It replaces no vanilla function: it
-- adds an event listener, an instance-level wrapper on each tab's layout call
-- and one wrapper around the prefix-toggle rebuild that calls the original.
local ScrollNav = require("BetterChat/UI/ScrollNav")

local History = {}

-- The sizes offered in settings.
History.SIZES = { 50, 100, 200, 500 }
History.STEP = 100
-- While the thumb is dragged, a tab grows at most this often.
History.GROW_EVERY_MS = 400

local function clamp(n)
	local top = History.SIZES[#History.SIZES]
	if type(n) ~= "number" or n ~= n then
		return History.SIZES[1]
	end
	if n < History.SIZES[1] then
		return History.SIZES[1]
	end
	if n > top then
		return top
	end
	return math.floor(n)
end
History.clamp = clamp

-- The lines a window of `lines` becomes after one more step, never past `cap`.
function History.nextWindow(lines, cap)
	local to = lines + History.STEP
	if to > cap then
		return cap
	end
	return to
end

-- Whether a tab should paint older messages: it can scroll, the player is at
-- the very top, and more messages can be shown than are painted. `reach` is
-- how many of the newest held messages the paginator can show.
function History.wantsOlder(scrollable, atTop, lines, reach)
	return scrollable and atTop and lines < reach
end

-- Whether a grown window should be cut back: the player is at the newest line.
function History.wantsShrink(grown, scrollable, atBottom)
	return grown and scrollable and atBottom
end

-- Whether new lines wait to be laid out: the window is grown and the player
-- is reading back.
function History.holds(grown, atBottom)
	return grown and not atBottom
end

-- Whether a reader who was at the newest line at the last frame is put back
-- there. The view did not move (the reader did not scroll), yet it is no longer
-- at the newest line: the text grew under it, through a line the game did not
-- follow (the game follows only when its own scroll bar reads exactly the
-- bottom) or a layout that changed height.
function History.repins(pinned, moved, atBottom)
	return pinned == true and not moved and not atBottom
end

-- Whether a tab seen for the first time counts as being read at its newest
-- line: within one line of the bottom. The game follows new lines down from the
-- start, so a tab nobody has scrolled is at its newest line, except that the
-- composer row, taller than the game's own box, can take a few pixels off the
-- area after the game scrolled (at join: 184 of 188).
function History.firstPinned(y, scrollH, areaH, lineH)
	return ScrollNav.atBottom(y - lineH, scrollH, areaH)
end

-- How many of the oldest held messages to drop to keep at most `cap`.
function History.excess(held, cap)
	local extra = held - cap
	if extra < 0 then
		return 0
	end
	return extra
end

-- How many painted rows go when `evicted` of the oldest held messages are
-- dropped and the oldest painted message is number `oldest` (1-based) of them.
function History.paintedEvicted(evicted, oldest)
	local n = evicted - (oldest - 1)
	if n < 0 then
		return 0
	end
	return n
end

-- How many of the newest messages the paginator can show. `segments[i]` is how
-- many pieces message i (oldest first) makes (1 plus its line breaks); the
-- paginator keeps the newest `limit` pieces (0 for no limit), so the message
-- the limit falls inside is shown in part and counts.
function History.reach(segments, limit)
	if limit <= 0 then
		return #segments
	end
	local used, count = 0, 0
	for i = #segments, 1, -1 do
		if used >= limit then
			break
		end
		used = used + segments[i]
		count = count + 1
	end
	return count
end

-- The first row the paginator shows, given how many pieces each row (oldest
-- first) makes: it keeps the newest `limit` pieces (0 for no limit), so the row
-- the limit falls inside shows in part. Returns that row's index and how many of
-- its pieces show.
function History.visibleFrom(counts, limit)
	if limit <= 0 then
		return 1, counts[1] or 0
	end
	local used = 0
	for i = #counts, 1, -1 do
		used = used + counts[i]
		if used >= limit then
			return i, counts[i] - (used - limit)
		end
	end
	return 1, counts[1] or 0
end

-- Adapter ------------------------------------------------------------------

local kept = History.SIZES[1]
local decorate = function(_, line)
	return line
end
local installed = false
-- Where the tabs are and which one shows: the chat's own by default, replaced
-- by UI/View.lua while stream tabs are in use. `rebuild` redoes the rows of
-- tabs the game does not rebuild itself (after its prefix toggle).
local source = {
	tabs = function(chat)
		return chat.tabs or {}
	end,
	shown = function(chat)
		return chat.chatText
	end,
	rebuild = function() end,
}

function History.setSource(tabs, shown, rebuild)
	source.tabs = tabs or source.tabs
	source.shown = shown or source.shown
	source.rebuild = rebuild or source.rebuild
end

-- Whether a tab other than the one on show keeps its text unlaid-out: one
-- grown for reading back, a stream view, or the chat's own tab while a view
-- covers it. They are laid out when they come back on show.
local function aside(tab, shown)
	return tab ~= shown and (tab.bcGrown == true or tab.bcView == true or tab.bcCovered == true)
end

function History.setDecorator(fn)
	decorate = fn or function(_, line)
		return line
	end
end

function History.kept()
	return kept
end

-- The chat's tabs (stream views included) and the one on show.
function History.tabs(chat)
	return source.tabs(chat)
end

function History.shown(chat)
	return source.shown(chat)
end

-- A line as the history paints it, marks included.
function History.decorate(message, line)
	return decorate(message, line)
end

-- Vanilla's own steady state for ISChat.maxLine = M is M + 1 lines.
local function baseLines()
	return (ISChat.maxLine or 50) + 1
end

-- The most messages a tab holds or paints.
local function cap(tab)
	local top = kept
	if tab.maxLines and tab.maxLines > 0 and tab.maxLines < top then
		top = tab.maxLines
	end
	if top < baseLines() then
		top = baseLines()
	end
	return top
end

function History.base()
	return baseLines()
end

function History.limit(tab)
	return cap(tab)
end

local function isGrown(tab)
	return tab.bcGrown == true and #tab.chatTextLines > baseLines()
end

function History.window(tab)
	return tab.bcGrown and #tab.chatTextLines or baseLines()
end

local function join(lines)
	return (string.gsub(table.concat(lines), " <LINE> $", ""))
end

local function indexOf(list, item)
	if item == nil then
		return nil
	end
	for i = 1, #list do
		if list[i] == item then
			return i
		end
	end
	return nil
end

local function pieces(row)
	local _, breaks = string.gsub(row, "\n", "")
	return 1 + breaks
end

local function pieceCounts(rows)
	local counts = {}
	for i = 1, #rows do
		counts[i] = pieces(rows[i])
	end
	return counts
end

-- The last `keep` pieces of a row (the part the paginator shows when its limit falls inside it).
local function trimTop(row, keep)
	if keep >= pieces(row) then
		return row
	end
	local parts = {}
	for part in string.gmatch(row .. "\n", "(.-)\n") do
		parts[#parts + 1] = part
	end
	return table.concat(parts, "\n", #parts - keep + 1)
end

-- The first `n` pieces of a row (the part above the last pieces that are kept).
local function firstPieces(row, n)
	local parts = {}
	for part in string.gmatch(row .. "\n", "(.-)\n") do
		parts[#parts + 1] = part
		if #parts == n then
			break
		end
	end
	return table.concat(parts, "\n")
end

-- Rows from..to as painted: the first cut to the `keep` pieces that show.
local function painted(rows, from, to, keep)
	local out = {}
	for i = from, to do
		out[#out + 1] = rows[i]
	end
	if out[1] and keep then
		out[1] = trimTop(out[1], keep)
	end
	return out
end

local function slice(rows, from, to)
	local out = {}
	for i = from, to do
		out[#out + 1] = rows[i]
	end
	return out
end

-- The width the panel wraps at (ISRichTextPanel:paginate).
local function wrapWidth(tab)
	return tab.maxLineWidth or (tab.width - (tab.marginRight or 0) - (tab.marginLeft or 0))
end

local function laid(tab)
	tab.bcLaidWidth, tab.bcStale = wrapWidth(tab), false
	tab.bcDropped, tab.bcLost, tab.bcAppended = nil, false, 0
	tab.bcSnapRows = #tab.chatTextLines
end

-- A tab that is reading back keeps its laid-out text as it is; the layout call
-- is skipped (the text is updated, the picture is not) until it is settled. A
-- change of wrap width (a resize, the scroll bar's margin) is not skipped: the
-- current lines lay out again at once and the reader keeps their share of the
-- text.
local function installHold(tab)
	if tab.bcHoldInstalled then
		return
	end
	tab.bcHoldInstalled = true
	-- The mouse wheel is the reader moving: never pulled back (History.tick).
	local wheel = tab.onMouseWheel
	tab.onMouseWheel = function(self, ...)
		self.bcUserScroll = true
		return wheel(self, ...)
	end
	-- What is laid out now is the picture later changes are measured against.
	tab.bcLaidWidth, tab.bcSnapRows = wrapWidth(tab), #tab.chatTextLines
	local layoutCall = tab.paginate
	tab.paginate = function(self, ...)
		if self.bcHold then
			local width = wrapWidth(self)
			if self.bcLaidWidth == nil or width == self.bcLaidWidth then
				self.bcStale = true
				return
			end
			local y0, h0 = self:getYScroll(), self:getScrollHeight()
			-- Vanilla's text can be older than the lines (it is made before the
			-- mod puts back the row it dropped): lay out the lines.
			self.text = join(self.chatTextLines)
			laid(self)
			layoutCall(self, ...)
			local h1 = self:getScrollHeight()
			if h0 > 0 then
				self:setYScroll(y0 * h1 / h0)
			end
			return
		end
		laid(self)
		return layoutCall(self, ...)
	end
end

-- Run the game's layout over `text`, hold or not.
local function layout(tab, text)
	tab.text = text
	local was = tab.bcHold
	tab.bcHold = false
	tab:paginate()
	tab.bcHold = was
	tab.bcTextDirty = false
end

-- Lay out what is waiting (text is joined only now, not for every message).
local function flush(tab)
	layout(tab, tab.bcTextDirty and join(tab.chatTextLines) or tab.text)
end

-- The height `rows` take at the tab's width (alone, so the same as their share
-- of any text they are part of: every row starts on a new line). The caller
-- lays the real text out afterwards; what the tab remembers about its snapshot
-- is put back.
local function heightOf(tab, rows)
	if not rows or #rows == 0 then
		return 0
	end
	local saved = {
		tab.bcStale,
		tab.bcDropped,
		tab.bcLost,
		tab.bcAppended,
		tab.bcLaidWidth,
		tab.bcSnapRows,
		tab.text,
		tab.bcTextDirty,
	}
	local lines = tab.chatTextLines
	tab.chatTextLines = rows
	layout(tab, join(rows))
	tab.chatTextLines = lines
	local height = tab:getScrollHeight() - (tab.marginTop or 0) - (tab.marginBottom or 0)
	tab.bcStale, tab.bcDropped, tab.bcLost, tab.bcAppended = saved[1], saved[2], saved[3], saved[4]
	tab.bcLaidWidth, tab.bcSnapRows, tab.text, tab.bcTextDirty = saved[5], saved[6], saved[7], saved[8]
	return height
end

-- Make sure a tab knows its oldest painted message (by identity). A tab is
-- vanilla's own newest lines until it has been told otherwise.
local function ensureOldest(tab)
	local messages = tab.chatMessages
	if #tab.chatTextLines == 0 then
		tab.bcOldest = nil
		return
	end
	if tab.bcOldest and indexOf(messages, tab.bcOldest) then
		return
	end
	tab.bcOldest = messages[math.max(1, #messages - #tab.chatTextLines + 1)]
end

-- How many held messages the tab paints (counted by identity, so rows another
-- mod added are not messages).
local function paintedCount(tab)
	ensureOldest(tab)
	local idx = indexOf(tab.chatMessages, tab.bcOldest)
	if not idx then
		return 0
	end
	return #tab.chatMessages - idx + 1
end

-- What vanilla's next addLineInChat will find, to tell what it did.
local function remember(tab)
	tab.bcN = #tab.chatTextLines
	tab.bcFirst = tab.chatTextLines[1]
	tab.bcLast = tab.chatMessages[#tab.chatMessages]
	if tab.bcN <= baseLines() then
		tab.bcGrown = false
	end
end

-- Clear means cleared: after ISChat:onContextClear (the game never calls it;
-- a mod that clears a tab goes through it) forget what came before the rows that
-- are left in that tab. The held messages before them go too (so a toggle or a
-- jump cannot bring them back), the oldest painted message is the first of those
-- that remain, and what is drawn is laid out now, held or not, so no old text
-- stays on screen.
local function forget(tab)
	local messages = tab.chatMessages
	local drop = #messages - #tab.chatTextLines
	if drop > 0 then
		local total = #messages
		for i = 1, total - drop do
			messages[i] = messages[i + drop]
		end
		for i = total, total - drop + 1, -1 do
			messages[i] = nil
		end
	end
	tab.bcGrown, tab.bcHold, tab.bcStale = false, false, false
	tab.bcDropped, tab.bcLost, tab.bcAppended = nil, false, 0
	tab.bcOldest = messages[1]
	tab.bcReachKey = nil
	layout(tab, join(tab.chatTextLines))
	tab:setYScroll(0)
	remember(tab)
end

-- Where the reader is, in the coordinates of what is laid out now (which can
-- be a snapshot older than the rows), and whether it is the newest line.
local function reader(tab)
	local y0 = tab:getYScroll()
	return y0, ScrollNav.atBottom(y0, tab:getScrollHeight(), tab:getScrollAreaHeight())
end

-- The rows the tab laid out last (its snapshot): the rows that have expired
-- from the top since, then the rows still there that were in it. Nil when the
-- tab is not behind or so much expired that no part of it is left.
local function snapshot(tab)
	local cur = tab.chatTextLines
	if not tab.bcStale then
		return slice(cur, 1, #cur), 0
	end
	if tab.bcLost then
		return nil, 0
	end
	local dropped = tab.bcDropped or {}
	local sN = #cur - (tab.bcAppended or 0)
	local rows = {}
	for i = 1, #dropped do
		rows[i] = dropped[i]
	end
	for i = 1, sN do
		rows[#rows + 1] = cur[i]
	end
	return rows, #dropped
end

-- Replace what a tab paints with `older` rows above the rows it has from
-- `keepFrom` on, keeping the reader on the same text. The rows before
-- `keepFrom` and the ones that expired from the top while held leave; the rows
-- the paginator shows (its limit is on pieces, so a row can show in part)
-- before and after are compared from the first row both show, and the picture
-- moves by the difference in what stands above it.
local function repaint(tab, older, keepFrom)
	installHold(tab)
	local limit = tab.maxLines or 0
	local cur = tab.chatTextLines
	local y0, bottom0 = reader(tab)
	local oldRows, nDropped = snapshot(tab)
	local appended = tab.bcStale and (tab.bcAppended or 0) or 0
	local sN = #cur - appended
	local newRows = {}
	for i = 1, #older do
		newRows[i] = older[i]
	end
	for i = keepFrom, #cur do
		newRows[#newRows + 1] = cur[i]
	end
	local shift = nil
	local h0 = tab:getScrollHeight()
	local simple, appendedHeight = false, 0
	if oldRows and keepFrom <= sN then
		local a, ka = History.visibleFrom(pieceCounts(oldRows), limit)
		local b, kb = History.visibleFrom(pieceCounts(newRows), limit)
		local partialOld = ka < pieces(oldRows[a])
		local partialNew = kb < pieces(newRows[b])
		-- The first surviving row (an index into `cur`) fully shown both before and after.
		local common = math.max(
			keepFrom,
			a + (partialOld and 1 or 0) - nDropped,
			keepFrom + (b + (partialNew and 1 or 0)) - #older - 1
		)
		if common <= sN then
			if nDropped == 0 and keepFrom == 1 and a == 1 and b == 1 and not partialOld and not partialNew then
				-- Rows only added above, everything shown before and after: the picture
				-- moves by the growth in height less the rows added below (which the old
				-- picture lacks), so the added rows need no layout of their own.
				simple = true
				appendedHeight = heightOf(tab, painted(cur, sN + 1, #cur))
			else
				local oldAbove = painted(oldRows, a, nDropped + common - 1, ka)
				local newAbove = painted(newRows, b, #older + common - keepFrom, kb)
				shift = heightOf(tab, newAbove) - heightOf(tab, oldAbove)
			end
		end
	end
	tab.chatTextLines = newRows
	layout(tab, join(newRows))
	if simple then
		shift = tab:getScrollHeight() - h0 - appendedHeight
	end
	if bottom0 then
		tab:setYScroll(-10000)
	elseif shift == nil then
		-- Nothing the reader was looking at is left: show the oldest line.
		tab:setYScroll(0)
	else
		tab:setYScroll(y0 - shift)
	end
	remember(tab)
end

-- Cut a tab back to vanilla's lines and show the newest. One layout; whatever
-- was waiting is dropped with the old window rather than laid out first.
local function shrink(tab)
	local lines = tab.chatTextLines
	local messages = tab.chatMessages
	local rows = slice(lines, math.max(1, #lines - baseLines() + 1), #lines)
	tab.bcGrown, tab.bcHold = false, false
	tab.bcOldest = messages[math.max(1, #messages - baseLines() + 1)]
	tab.chatTextLines = rows
	layout(tab, join(rows))
	tab:setYScroll(-10000)
	remember(tab)
end

-- How many of the newest held messages the paginator can show for this tab.
local function reachOf(tab)
	local messages = tab.chatMessages
	local key = #messages
	if tab.bcReachKey == key and tab.bcReachFirst == messages[1] then
		return tab.bcReach
	end
	local segments = {}
	for i = 1, #messages do
		local _, breaks = string.gsub(messages[i]:getTextWithPrefix(), "\n", "")
		segments[i] = 1 + breaks
	end
	local reach = History.reach(segments, tab.maxLines or 0)
	if reach > cap(tab) then
		reach = cap(tab)
	end
	tab.bcReachKey, tab.bcReachFirst, tab.bcReach = key, messages[1], reach
	return reach
end

-- Whether a tab has older messages to paint.
function History.hasOlder(tab)
	return paintedCount(tab) < math.min(#tab.chatMessages, reachOf(tab))
end

-- Paint older messages above what a tab paints, up to `target` messages. The
-- rows already there are kept as they are (another mod may have changed them);
-- only the added ones are made from their messages. The boundary is the oldest
-- painted message, by identity.
local function grow(tab, target)
	local messages = tab.chatMessages
	ensureOldest(tab)
	local idx = indexOf(messages, tab.bcOldest)
	if not idx then
		return
	end
	local want = target - (#messages - idx + 1)
	if want <= 0 then
		return
	end
	local first = math.max(1, idx - want)
	local older = {}
	for i = first, idx - 1 do
		older[#older + 1] = decorate(messages[i], messages[i]:getTextWithPrefix()) .. " <LINE> "
	end
	if #older == 0 then
		return
	end
	tab.bcGrown, tab.bcOldest = true, messages[first]
	repaint(tab, older, 1)
end

-- Jump to the oldest line: paint everything the paginator can show, and lay
-- out anything still waiting so the view is the real one.
function History.revealAll(tab)
	local reach = math.min(#tab.chatMessages, reachOf(tab))
	if paintedCount(tab) < reach then
		grow(tab, reach)
	elseif tab.bcStale then
		repaint(tab, {}, 1)
	end
end

-- Return a tab to the newest line, cutting a grown window back.
function History.toBottom(tab)
	if tab.bcGrown then
		shrink(tab)
	end
end

-- A panel made for a stream view becomes a tab of this module: it learns its
-- oldest painted message and what it holds, and gets the layout hold.
function History.adopt(tab)
	installHold(tab)
	ensureOldest(tab)
	remember(tab)
end

-- Keep a tab's layout waiting (on) or lay out what waited (off). A tab that
-- was at its newest line when it was put aside is at its newest line again;
-- one that was being read goes through the same repaint as a grown window, so
-- the reader stays on the text they were reading even when rows expired above
-- it while the tab waited. A panel never laid out has no picture to keep.
function History.hold(tab, on)
	installHold(tab)
	if on then
		if not tab.bcHold then
			local _, bottom = reader(tab)
			tab.bcBottomAtHold = bottom
		end
		tab.bcHold = true
		return
	end
	tab.bcHold = false
	if tab.bcStale then
		if tab.bcFresh or tab.bcBottomAtHold then
			flush(tab)
			if tab.bcBottomAtHold then
				tab:setYScroll(-10000)
			end
		else
			repaint(tab, {}, 1)
		end
	end
	tab.bcBottomAtHold = nil
end

-- Once a frame, for the tab on show. `now` is the time in ms and `dragging`
-- whether the scroll bar's thumb is held (growth is then paced).
local tickShown

function History.tick(chat, now, dragging)
	local tab = source.shown(chat)
	if not tab or not tab.chatMessages then
		return
	end
	installHold(tab)
	local y = tab:getYScroll()
	if tab.bcPinned == nil then
		local font = tab.font or tab.defaultFont or UIFont.Small
		local lineH = getTextManager():getFontFromEnum(font):getLineHeight()
		tab.bcPinned = History.firstPinned(y, tab:getScrollHeight(), tab:getScrollAreaHeight(), lineH)
		tab.bcPinnedY = y
	end
	if
		History.repins(
			tab.bcPinned,
			y ~= tab.bcPinnedY or tab.bcUserScroll == true,
			ScrollNav.atBottom(y, tab:getScrollHeight(), tab:getScrollAreaHeight())
		)
	then
		tab:setYScroll(-10000)
	end
	tickShown(tab, now, dragging)
	y = tab:getYScroll()
	tab.bcPinned = ScrollNav.atBottom(y, tab:getScrollHeight(), tab:getScrollAreaHeight())
	tab.bcPinnedY = y
	tab.bcUserScroll = false
end

tickShown = function(tab, now, dragging)
	local y, scrollH, area = tab:getYScroll(), tab:getScrollHeight(), tab:getScrollAreaHeight()
	local scrollable = ScrollNav.scrollable(scrollH, area)
	local atBottom = ScrollNav.atBottom(y, scrollH, area)
	local grown = isGrown(tab)
	if History.wantsShrink(grown, scrollable, atBottom) then
		shrink(tab)
		return
	end
	local paced = dragging and now and tab.bcGrowAt and now - tab.bcGrowAt < History.GROW_EVERY_MS
	if scrollable and ScrollNav.atTop(y) and not paced and #tab.chatMessages > baseLines() then
		local count = paintedCount(tab)
		local reach = math.min(#tab.chatMessages, reachOf(tab))
		if History.wantsOlder(scrollable, true, count, reach) then
			tab.bcGrowAt = now
			grow(tab, math.min(reach, History.nextWindow(count, cap(tab))))
			return
		end
	end
	tab.bcHold = History.holds(grown, atBottom)
	if not tab.bcHold and tab.bcStale then
		flush(tab)
	end
end

-- Apply the setting: how many lines each tab keeps. Held messages are cut to
-- it; a tab painting more lines is cut to it too, keeping the reader's place
-- where the text they were reading survives.
function History.setKept(chat, n)
	kept = clamp(n)
	for _, tab in ipairs(chat and source.tabs(chat) or {}) do
		installHold(tab)
		ensureOldest(tab)
		local limit = cap(tab)
		local messages = tab.chatMessages
		local evict = History.excess(#messages, limit)
		if evict > 0 then
			local idx = indexOf(messages, tab.bcOldest)
			if idx and idx <= evict then
				tab.bcOldest = messages[evict + 1]
			end
			for _ = 1, evict do
				table.remove(messages, 1)
			end
		end
		local lines = tab.chatTextLines
		if #lines > limit then
			repaint(tab, {}, #lines - limit + 1)
			tab.bcOldest = messages[math.max(1, #messages - #tab.chatTextLines + 1)]
		end
		tab.bcReachKey = nil
	end
end

-- Note a row that left the top of a tab that is still showing an older picture,
-- so the picture's place can be kept; once as many have left as the picture
-- had, none of it remains and nothing more is kept.
local function expired(tab, row)
	if not (tab.bcHold or tab.bcStale) or tab.bcLost then
		return
	end
	local list = tab.bcDropped or {}
	if #list + 1 >= (tab.bcSnapRows or 0) then
		tab.bcLost, tab.bcDropped = true, nil
		return
	end
	list[#list + 1] = row
	tab.bcDropped = list
end

-- Registered after vanilla's own listener (see BetterChatUI.attach), so the
-- message is already in the tab.
function History.onMessage(_, tabID)
	local chat = ISChat.instance
	if not chat then
		return
	end
	for _, tab in ipairs(source.tabs(chat)) do
		local messages = tab.chatMessages
		local lines = tab.chatTextLines
		local changed = false
		if tab.bcLast == nil then
			-- First sight of this tab: take it as it is.
			installHold(tab)
			ensureOldest(tab)
		elseif messages[#messages] ~= tab.bcLast and tab.tabID == tabID then
			-- A line was added. (A muted author's line is not: nothing to do.)
			if #lines <= tab.bcN then
				-- Vanilla dropped its oldest line, being past its limit.
				if tab.bcGrown and tab.bcFirst then
					-- A grown tab keeps it.
					table.insert(lines, 1, tab.bcFirst)
					changed = true
				else
					local idx = indexOf(messages, tab.bcOldest)
					tab.bcOldest = idx and messages[idx + 1] or tab.bcOldest
					-- A tab waiting to be laid out remembers the row that left its top.
					if tab.bcFirst then
						expired(tab, tab.bcFirst)
					end
				end
			end
			if tab.bcHold then
				tab.bcAppended = (tab.bcAppended or 0) + 1
			end
		end
		local evict = History.excess(#messages, cap(tab))
		if evict > 0 then
			local rows = 0
			if tab.bcGrown then
				local oldest = indexOf(messages, tab.bcOldest) or 1
				rows = History.paintedEvicted(evict, oldest)
				if oldest <= evict then
					tab.bcOldest = messages[evict + 1]
				end
			end
			for _ = 1, evict do
				table.remove(messages, 1)
			end
			-- Lines go with the messages behind them.
			for _ = 1, rows do
				expired(tab, table.remove(lines, 1))
				changed = true
			end
		end
		if changed then
			if tab.bcHold then
				tab.bcTextDirty = true
			else
				tab.text = join(lines)
				tab:paginate()
			end
		end
		remember(tab)
	end
end

-- Take the rows as they now are (after another listener, such as the mention
-- marks, changed them) as the ones vanilla's drop is made good from.
function History.recapture(chat)
	for _, tab in ipairs(source.tabs(chat)) do
		if tab.bcGrown then
			remember(tab)
		end
	end
end

-- Vanilla's prefix toggle rebuilds every tab from every held message. It runs
-- with layout held (so the rebuild costs a join, not a layout of every tab);
-- then each tab is cut back to the rows it had, laid out once, and the reader
-- kept on the text they were reading: what stood above them before the toggle
-- (measured before it, with the old prefixes) and after it (measured after) is
-- accounted for apart from the rest, and the part below scales with the change
-- in its height. Grown tabs not on show are held again.
local function prefixToggle(chat, rebuild, ...)
	local before = {}
	for _, tab in ipairs(source.tabs(chat)) do
		installHold(tab)
		local limit = tab.maxLines or 0
		local cur = tab.chatTextLines
		local y0, bottom0 = reader(tab)
		local content = tab:getScrollHeight() - (tab.marginTop or 0) - (tab.marginBottom or 0)
		local info = { y = y0, bottom = bottom0, rows = #cur, hold = tab.bcHold }
		local oldRows, nDropped = snapshot(tab)
		local appended = tab.bcStale and (tab.bcAppended or 0) or 0
		local sN = #cur - appended
		if oldRows and sN > 0 then
			local a, ka = History.visibleFrom(pieceCounts(oldRows), limit)
			local b, kb = History.visibleFrom(pieceCounts(cur), limit)
			local partialOld, partialNew = ka < pieces(oldRows[a]), kb < pieces(cur[b])
			local common = math.max(a + (partialOld and 1 or 0) - nDropped, b + (partialNew and 1 or 0), 1)
			if common <= sN then
				info.common, info.sN, info.b, info.kb = common, sN, b, kb
				info.oldAbove = heightOf(tab, painted(oldRows, a, nDropped + common - 1, ka))
				info.oldCommon = content - info.oldAbove
				-- A reader inside the rows above: which row, and how far into it. (Measured now, with the old prefixes.)
				local pos = math.max(0, -y0 - (tab.marginTop or 0))
				if pos < info.oldAbove then
					local acc = 0
					for i = a, nDropped + common - 1 do
						local row = i == a and trimTop(oldRows[i], ka) or oldRows[i]
						local h = heightOf(tab, { row })
						if pos < acc + h or i == nDropped + common - 1 then
							info.rowS = i - nDropped
							-- A row that has since aged out of retention (rowS < 1) has no row after;
							-- the reader then goes to the top of the oldest row that is kept.
							if info.rowS >= 1 and cur[info.rowS] then
								local shownOld = i == a and ka or pieces(oldRows[i])
								local shownNew = info.rowS == b and kb or pieces(cur[info.rowS])
								-- The part of the row that shows before and after is its last `stays` pieces.
								local stays = math.min(shownOld, shownNew)
								local hidden = shownOld > stays
										and heightOf(tab, { firstPieces(row, shownOld - stays) })
									or 0
								info.portion = h - hidden
								info.portionAt = math.max(0, pos - acc - hidden)
								info.stays = stays
							end
							break
						end
						acc = acc + h
					end
				end
			end
		end
		before[tab] = info
		tab.bcHold = true
	end
	rebuild(chat, ...)
	source.rebuild(chat)
	for _, tab in ipairs(source.tabs(chat)) do
		local info = before[tab]
		if info then
			local lines = tab.chatTextLines
			local rows = slice(lines, math.max(1, #lines - info.rows + 1), #lines)
			tab.chatTextLines = rows
			tab.bcHold = false
			local y
			if info.common and info.oldCommon > 0 then
				local top = tab.marginTop or 0
				local newAbove = heightOf(tab, painted(rows, info.b, info.common - 1, info.kb))
				local newCommon = heightOf(tab, slice(rows, info.common, info.sN))
				local pos = math.max(0, -info.y - top)
				if info.rowS then
					-- In a row above the first fully shown shared one: the same row, and the same share of
					-- the part of it that shows both before and after (its last pieces), whatever height
					-- that part has now. A row that is gone goes to the top of the oldest one kept.
					if info.rowS < info.b or info.rowS < 1 or not rows[info.rowS] or not info.stays then
						-- The row is gone or no longer shown: the top of the oldest row that is.
						y = 0
					else
						local acc = 0
						for i = info.b, info.rowS - 1 do
							acc = acc + heightOf(tab, { i == info.b and trimTop(rows[i], info.kb) or rows[i] })
						end
						local shownNew = info.rowS == info.b and info.kb or pieces(rows[info.rowS])
						local row = info.rowS == info.b and trimTop(rows[info.rowS], info.kb) or rows[info.rowS]
						local h = heightOf(tab, { row })
						local hidden = shownNew > info.stays
								and heightOf(tab, { firstPieces(row, shownNew - info.stays) })
							or 0
						-- The same share of the part that stayed in view, whatever its height is now.
						local into = hidden + (info.portion > 0 and info.portionAt / info.portion * (h - hidden) or 0)
						y = -(top + acc + into)
					end
				elseif pos < info.oldAbove then
					y = -(top + pos * newAbove / info.oldAbove)
				else
					y = -(top + newAbove + (pos - info.oldAbove) * newCommon / info.oldCommon)
				end
			end
			layout(tab, join(rows))
			if info.bottom then
				tab:setYScroll(-10000)
			else
				tab:setYScroll(y or 0)
			end
			remember(tab)
			tab.bcHold = aside(tab, source.shown(chat))
		end
	end
end

function History.install()
	if installed then
		return
	end
	installed = true
	Events.OnAddMessage.Add(History.onMessage)
	local updatePrefixes = ISChat.updateChatPrefixSettings
	ISChat.updateChatPrefixSettings = function(self, ...)
		prefixToggle(self, updatePrefixes, ...)
	end
	local clear = ISChat.onContextClear
	if clear then
		ISChat.onContextClear = function(self, ...)
			clear(self, ...)
			local tab = self.chatText
			if tab and tab.chatMessages then
				installHold(tab)
				forget(tab)
			end
		end
	end
end

return History
