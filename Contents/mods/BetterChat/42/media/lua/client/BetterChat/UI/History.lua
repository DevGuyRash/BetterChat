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
-- by measuring what was added above or removed from the top (laid out with the
-- game's own layout call, at the same width) rather than by a message id; the
-- boundary of the painted window is found by message identity. A width change
-- keeps the same share of the text, as the text itself reflows.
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

-- Adapter ------------------------------------------------------------------

local kept = History.SIZES[1]
local decorate = function(_, line)
	return line
end
local installed = false

function History.setDecorator(fn)
	decorate = fn or function(_, line)
		return line
	end
end

function History.kept()
	return kept
end

-- Vanilla's own steady state for ISChat.maxLine = M is M + 1 lines.
local function baseLines()
	return (ISChat.maxLine or 50) + 1
end

-- The most lines a tab holds or paints.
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
	for i = 1, #list do
		if list[i] == item then
			return i
		end
	end
	return nil
end

-- The width the panel wraps at (ISRichTextPanel:paginate).
local function wrapWidth(tab)
	return tab.maxLineWidth or (tab.width - (tab.marginRight or 0) - (tab.marginLeft or 0))
end

-- A tab that is reading back keeps its laid-out text as it is; the layout call
-- is skipped (the text is updated, the picture is not) until it is settled. A
-- change of wrap width (a resize, the scroll bar's margin) is not skipped: the
-- text lays out again at once and the reader keeps their share of it.
local function installHold(tab)
	if tab.bcHoldInstalled then
		return
	end
	tab.bcHoldInstalled = true
	local layout = tab.paginate
	tab.paginate = function(self, ...)
		if self.bcHold then
			local width = wrapWidth(self)
			if self.bcLaidWidth == nil or width == self.bcLaidWidth then
				self.bcStale = true
				return
			end
			local y0, h0 = self:getYScroll(), self:getScrollHeight()
			self.bcLaidWidth, self.bcStale, self.bcDropped = width, false, nil
			layout(self, ...)
			local h1 = self:getScrollHeight()
			if h0 > 0 then
				self:setYScroll(y0 * h1 / h0)
			end
			return
		end
		self.bcLaidWidth, self.bcStale, self.bcDropped = wrapWidth(self), false, nil
		return layout(self, ...)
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
	local stale, dropped, width = tab.bcStale, tab.bcDropped, tab.bcLaidWidth
	local text, dirty = tab.text, tab.bcTextDirty
	layout(tab, join(rows))
	local height = tab:getScrollHeight() - (tab.marginTop or 0) - (tab.marginBottom or 0)
	tab.bcStale, tab.bcDropped, tab.bcLaidWidth = stale, dropped, width
	tab.text, tab.bcTextDirty = text, dirty
	return height
end

-- What vanilla's next addLineInChat will find, to tell what it did.
local function remember(tab)
	tab.bcN = #tab.chatTextLines
	tab.bcFirst = tab.chatTextLines[1]
	tab.bcLast = tab.chatMessages[#tab.chatMessages]
	if tab.bcN <= baseLines() then
		tab.bcGrown, tab.bcOldest = false, nil
	end
end

-- Where the reader is, in the coordinates of what is laid out now (which can
-- be a snapshot older than the rows), and whether it is the newest line.
local function reader(tab)
	local y0 = tab:getYScroll()
	return y0, ScrollNav.atBottom(y0, tab:getScrollHeight(), tab:getScrollAreaHeight())
end

local function restore(tab, y, atBottom)
	if atBottom then
		tab:setYScroll(-10000)
	else
		tab:setYScroll(y)
	end
end

-- Rows added above what is painted. The reader stays on the same text: the
-- picture moves down by the height added. Rows still in the old snapshot that
-- have since expired from the top (held while reading) count too.
local function prepend(tab, older)
	local y0, bottom0 = reader(tab)
	local expired = heightOf(tab, tab.bcDropped)
	if tab.bcStale then
		flush(tab)
	end
	local h0 = tab:getScrollHeight()
	local rows = {}
	for i = 1, #older do
		rows[i] = older[i]
	end
	for i = 1, #tab.chatTextLines do
		rows[#rows + 1] = tab.chatTextLines[i]
	end
	tab.chatTextLines = rows
	layout(tab, join(rows))
	restore(tab, y0 + expired - (tab:getScrollHeight() - h0), bottom0)
	remember(tab)
end

-- Rows cut from the top: the picture moves up by their height.
local function cut(tab, keep, removed)
	local y0, bottom0 = reader(tab)
	local expired = heightOf(tab, tab.bcDropped)
	local gone = heightOf(tab, removed)
	tab.chatTextLines = keep
	layout(tab, join(keep))
	restore(tab, y0 + expired + gone, bottom0)
	remember(tab)
end

local function slice(rows, from, to)
	local out = {}
	for i = from, to do
		out[#out + 1] = rows[i]
	end
	return out
end

-- Cut a tab back to vanilla's lines and show the newest. One layout; whatever
-- was waiting is dropped with the old window rather than laid out first.
local function shrink(tab)
	local lines = tab.chatTextLines
	local rows = slice(lines, math.max(1, #lines - baseLines() + 1), #lines)
	tab.bcGrown, tab.bcHold, tab.bcOldest = false, false, nil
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
	local lines = #tab.chatTextLines
	return lines < #tab.chatMessages and lines < reachOf(tab)
end

-- The number of the oldest painted message among those held. A tab that has
-- not grown is vanilla's own lines, the newest ones; the first row is matched
-- to the message it shows (another mod's rows may sit among them).
local function oldestPainted(tab)
	local messages = tab.chatMessages
	if tab.bcOldest then
		local idx = indexOf(messages, tab.bcOldest)
		if idx then
			return idx
		end
	end
	local guess = #messages - #tab.chatTextLines + 1
	local first = tab.chatTextLines[1]
	if first then
		for j = math.max(1, guess - 8), math.min(#messages, guess + 8) do
			if string.find(first, messages[j]:getTextWithPrefix(), 1, true) then
				return j
			end
		end
	end
	return math.max(1, guess)
end

-- Paint older messages above what a tab paints, up to `target` rows. The rows
-- already there are kept as they are (another mod may have changed them); only
-- the added ones are made from their messages.
local function grow(tab, target)
	local messages = tab.chatMessages
	local want = target - #tab.chatTextLines
	if want <= 0 then
		return
	end
	local start = oldestPainted(tab)
	local first = math.max(1, start - want)
	local older = {}
	for i = first, start - 1 do
		older[#older + 1] = decorate(messages[i], messages[i]:getTextWithPrefix()) .. " <LINE> "
	end
	if #older == 0 then
		return
	end
	tab.bcGrown, tab.bcOldest = true, messages[first]
	prepend(tab, older)
end

-- Jump to the oldest line: paint everything the paginator can show, and lay
-- out anything still waiting so the view is the real one.
function History.revealAll(tab)
	local reach = reachOf(tab)
	if #tab.chatTextLines < reach then
		grow(tab, reach)
	elseif tab.bcStale then
		prepend(tab, {})
	end
end

-- Return a tab to the newest line, cutting a grown window back.
function History.toBottom(tab)
	if tab.bcGrown then
		shrink(tab)
	end
end

-- Once a frame, for the tab on show. `now` is the time in ms and `dragging`
-- whether the scroll bar's thumb is held (growth is then paced).
function History.tick(chat, now, dragging)
	local tab = chat.chatText
	if not tab or not tab.chatMessages then
		return
	end
	installHold(tab)
	local y, scrollH, area = tab:getYScroll(), tab:getScrollHeight(), tab:getScrollAreaHeight()
	local scrollable = ScrollNav.scrollable(scrollH, area)
	local atBottom = ScrollNav.atBottom(y, scrollH, area)
	local grown = isGrown(tab)
	if History.wantsShrink(grown, scrollable, atBottom) then
		shrink(tab)
		return
	end
	local lines = #tab.chatTextLines
	local paced = dragging and now and tab.bcGrowAt and now - tab.bcGrowAt < History.GROW_EVERY_MS
	if scrollable and ScrollNav.atTop(y) and lines < #tab.chatMessages and not paced then
		local reach = reachOf(tab)
		if History.wantsOlder(scrollable, true, lines, reach) then
			tab.bcGrowAt = now
			grow(tab, math.min(reach, History.nextWindow(lines, cap(tab))))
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
	for _, tab in ipairs(chat and chat.tabs or {}) do
		installHold(tab)
		local limit = cap(tab)
		local messages = tab.chatMessages
		local evict = History.excess(#messages, limit)
		if evict > 0 then
			if tab.bcOldest then
				local idx = indexOf(messages, tab.bcOldest)
				if idx and idx <= evict then
					tab.bcOldest = messages[evict + 1]
				end
			end
			for _ = 1, evict do
				table.remove(messages, 1)
			end
		end
		local lines = tab.chatTextLines
		if #lines > limit then
			cut(tab, slice(lines, #lines - limit + 1, #lines), slice(lines, 1, #lines - limit))
		end
		tab.bcReachKey = nil
	end
end

-- Registered after vanilla's own listener (see BetterChatUI.attach), so the
-- message is already in the tab.
function History.onMessage(_, tabID)
	local chat = ISChat.instance
	if not chat then
		return
	end
	for _, tab in ipairs(chat.tabs or {}) do
		local messages = tab.chatMessages
		local lines = tab.chatTextLines
		local changed = false
		if tab.bcGrown and tab.tabID == tabID then
			-- Vanilla drops the oldest line once past its limit; a grown tab
			-- keeps it. (A muted author's line is not added at all: nothing to
			-- put back.)
			if #lines == tab.bcN and tab.bcFirst and messages[#messages] ~= tab.bcLast then
				table.insert(lines, 1, tab.bcFirst)
				changed = true
			end
		end
		local evict = History.excess(#messages, cap(tab))
		if evict > 0 then
			local painted = 0
			if tab.bcGrown then
				local oldest = tab.bcOldest and indexOf(messages, tab.bcOldest) or 1
				painted = History.paintedEvicted(evict, oldest)
				if oldest <= evict then
					tab.bcOldest = messages[evict + 1]
				end
			end
			for _ = 1, evict do
				table.remove(messages, 1)
			end
			-- Lines go with the messages behind them; a snapshot that is
			-- still on show remembers how tall they were.
			for _ = 1, painted do
				local row = table.remove(lines, 1)
				if (tab.bcHold or tab.bcStale) and row then
					tab.bcDropped = tab.bcDropped or {}
					tab.bcDropped[#tab.bcDropped + 1] = row
				end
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
		if tab.bcGrown then
			remember(tab)
		end
	end
end

-- Take the rows as they now are (after another listener, such as the mention
-- marks, changed them) as the ones vanilla's drop is made good from.
function History.recapture(chat)
	for _, tab in ipairs(chat.tabs or {}) do
		if tab.bcGrown then
			remember(tab)
		end
	end
end

-- Vanilla's prefix toggle rebuilds every tab from every held message. It runs
-- with layout held (so the rebuild costs a join, not a layout of every tab),
-- then each tab is cut back to the rows it painted, laid out once, and kept at
-- the same share of its text. Grown tabs not on show are held again.
local function prefixToggle(chat, rebuild, ...)
	local before = {}
	for _, tab in ipairs(chat.tabs or {}) do
		installHold(tab)
		local y0, bottom0 = reader(tab)
		before[tab] =
			{ y = y0, h = tab:getScrollHeight(), bottom = bottom0, rows = #tab.chatTextLines, hold = tab.bcHold }
		tab.bcHold = true
	end
	rebuild(chat, ...)
	for _, tab in ipairs(chat.tabs or {}) do
		local b = before[tab]
		if b then
			local lines = tab.chatTextLines
			local rows = slice(lines, math.max(1, #lines - b.rows + 1), #lines)
			tab.chatTextLines = rows
			tab.bcHold = false
			layout(tab, join(rows))
			if b.bottom then
				tab:setYScroll(-10000)
			elseif b.h > 0 then
				tab:setYScroll(b.y * tab:getScrollHeight() / b.h)
			end
			remember(tab)
			tab.bcHold = tab.bcGrown and tab ~= chat.chatText or false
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
end

return History
