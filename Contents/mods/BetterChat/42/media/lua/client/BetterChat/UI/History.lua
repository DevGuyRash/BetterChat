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
-- The pure planning functions take plain numbers. The adapter below is the
-- only part that touches the chat window. It replaces no vanilla function: it
-- adds an event listener, an instance-level wrapper on each tab's layout call
-- and one wrapper around the prefix-toggle rebuild that calls the original.
local ScrollNav = require("BetterChat/UI/ScrollNav")

local History = {}

-- The sizes offered in settings.
History.SIZES = { 50, 100, 200, 500 }
History.STEP = 100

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

-- How many of the newest messages the paginator can show. `segments[i]` is how
-- many separators-delimited pieces message i (oldest first) makes (1 plus its
-- line breaks); the paginator keeps the newest `limit` pieces (0 for no limit).
function History.reach(segments, limit)
	if limit <= 0 then
		return #segments
	end
	local used, count = 0, 0
	for i = #segments, 1, -1 do
		used = used + segments[i]
		if used > limit then
			break
		end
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
	return #tab.chatTextLines > baseLines() and tab.bcGrown == true
end

function History.window(tab)
	return tab.bcGrown and #tab.chatTextLines or baseLines()
end

local function join(lines)
	return (string.gsub(table.concat(lines), " <LINE> $", ""))
end

-- Lay out a tab with the game's own layout call, hold or not.
local function flush(tab)
	local was = tab.bcHold
	tab.bcHold = false
	tab:paginate()
	tab.bcHold = was
	tab.bcStale = false
end

-- A tab that is reading back keeps its laid-out text as it is; the layout call
-- is skipped (the text is updated, the picture is not) until it is settled.
local function installHold(tab)
	if tab.bcHoldInstalled then
		return
	end
	tab.bcHoldInstalled = true
	local layout = tab.paginate
	tab.paginate = function(self, ...)
		if self.bcHold then
			self.bcStale = true
			return
		end
		self.bcStale = false
		return layout(self, ...)
	end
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

-- Swap a tab's lines for `lines` and keep the reader looking at the same text:
-- lines added above push the picture down by their height, lines cut from above
-- pull it up, and a reader at the newest line stays there. One layout for the
-- change, plus one first for text still waiting.
local function reflow(tab, lines)
	if tab.bcStale then
		flush(tab)
	end
	local y0, h0 = tab:getYScroll(), tab:getScrollHeight()
	local area = tab:getScrollAreaHeight()
	local atBottom = ScrollNav.atBottom(y0, h0, area)
	tab.chatTextLines = lines
	tab.text = join(lines)
	flush(tab)
	if atBottom then
		tab:setYScroll(-10000)
	else
		tab:setYScroll(y0 - (tab:getScrollHeight() - h0))
	end
	remember(tab)
end

-- Cut a tab back to vanilla's lines and show the newest. One layout; whatever
-- was waiting is dropped with the old window rather than laid out first.
local function shrink(tab)
	local lines = tab.chatTextLines
	local keep = baseLines()
	local cut = {}
	for i = math.max(1, #lines - keep + 1), #lines do
		cut[#cut + 1] = lines[i]
	end
	tab.bcGrown, tab.bcHold = false, false
	tab.chatTextLines = cut
	tab.text = join(cut)
	flush(tab)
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
	local limit = tab.maxLines or 0
	local reach = History.reach(segments, limit)
	if reach > cap(tab) then
		reach = cap(tab)
	end
	tab.bcReachKey, tab.bcReachFirst, tab.bcReach = key, messages[1], reach
	return reach
end

-- Paint `count` more of the older messages above what a tab paints. The lines
-- already there are kept as they are (another mod may have changed them); only
-- the added ones are made from their messages.
local function grow(tab, target)
	local lines, messages = tab.chatTextLines, tab.chatMessages
	local have = #lines
	local want = target - have
	if want <= 0 then
		return
	end
	local older = {}
	for i = #messages - have - want + 1, #messages - have do
		if messages[i] then
			local line = messages[i]:getTextWithPrefix()
			older[#older + 1] = decorate(messages[i], line) .. " <LINE> "
		end
	end
	for i = 1, #lines do
		older[#older + 1] = lines[i]
	end
	tab.bcGrown = true
	reflow(tab, older)
end

-- Jump to the oldest line: paint everything the paginator can show.
function History.revealAll(tab)
	local reach = reachOf(tab)
	if #tab.chatTextLines < reach then
		grow(tab, reach)
	end
end

-- Return a tab to the newest line, cutting a grown window back.
function History.toBottom(tab)
	if tab.bcGrown then
		shrink(tab)
	end
end

-- Once a frame, for the tab on show.
function History.tick(chat)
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
	if scrollable and ScrollNav.atTop(y) and lines < #tab.chatMessages then
		local reach = reachOf(tab)
		if History.wantsOlder(scrollable, true, lines, reach) then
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
		local limit = cap(tab)
		local messages = tab.chatMessages
		for _ = 1, History.excess(#messages, limit) do
			table.remove(messages, 1)
		end
		local lines = tab.chatTextLines
		if #lines > limit then
			local cut = {}
			for i = #lines - limit + 1, #lines do
				cut[#cut + 1] = lines[i]
			end
			reflow(tab, cut)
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
		for _ = 1, History.excess(#messages, cap(tab)) do
			table.remove(messages, 1)
		end
		local lines = tab.chatTextLines
		if tab.bcGrown and tab.tabID == tabID then
			-- Vanilla drops the oldest line once past its limit; a grown tab
			-- keeps it, and loses lines only with the messages behind them.
			local changed = false
			-- (A muted author's line is not added at all: nothing to put back.)
			if #lines == tab.bcN and tab.bcFirst and messages[#messages] ~= tab.bcLast then
				table.insert(lines, 1, tab.bcFirst)
				changed = true
			end
			while #lines > #messages do
				table.remove(lines, 1)
				changed = true
			end
			if changed then
				tab.text = join(lines)
				if not tab.bcHold then
					tab:paginate()
				end
			end
		end
		if tab.bcGrown then
			remember(tab)
		end
	end
end

-- Vanilla's prefix toggle rebuilds every tab from every held message and lays
-- it out at once, so layout is released first; afterwards tabs that had only
-- vanilla's lines are cut back to them (a grown tab keeps what it has).
local function afterPrefixRebuild(chat)
	for _, tab in ipairs(chat.tabs or {}) do
		local lines = tab.chatTextLines
		if tab.bcGrown then
			remember(tab)
		elseif #lines > baseLines() then
			local cut = {}
			for i = #lines - baseLines() + 1, #lines do
				cut[#cut + 1] = lines[i]
			end
			reflow(tab, cut)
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
		for _, tab in ipairs(self.tabs or {}) do
			tab.bcHold = false
		end
		updatePrefixes(self, ...)
		afterPrefixRebuild(self)
	end
end

return History
