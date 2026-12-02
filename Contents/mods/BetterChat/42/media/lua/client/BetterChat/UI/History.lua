-- How many chat lines each tab keeps, and how many it paints.
--
-- Vanilla paints a tab by joining every kept line into one text and laying it
-- out again for each new message. Measured in the game's own Kahlua, that costs
-- 5.7 ms per message at the default 50 lines, 12 ms at 100, 29 ms at 200 and
-- 92 ms at 500 (docs/ui-benchmark.md), because the layout work grows faster
-- than the number of lines. So the chat paints only the newest BASE lines and
-- keeps the older messages aside: reading the latest messages costs what it
-- always did, whatever the kept size. When the player scrolls up to the top
-- of what is painted, the window grows by STEP lines (all of them for a jump to
-- the top); when they come back to the newest line it shrinks again. While the
-- player reads back through a long window, new messages are laid out only once
-- they return to the bottom, since they cannot see them.
--
-- The pure planning functions take plain numbers. The adapter below is the
-- only part that touches the chat window; it replaces no vanilla function and
-- adds one event listener, one instance-level wrapper per tab, and wrappers
-- around two vanilla menu actions that call the original first.
local ScrollNav = require("BetterChat/UI/ScrollNav")

local History = {}

-- The sizes offered in settings. 500 is the panel's own display limit
-- (the chat text panel is created with maxLines = 500).
History.SIZES = { 50, 100, 200, 500 }
History.BASE = 50
History.STEP = 100

local function clamp(n)
	local top = History.SIZES[#History.SIZES]
	if type(n) ~= "number" or n ~= n then
		return History.BASE
	end
	if n < History.BASE then
		return History.BASE
	end
	if n > top then
		return top
	end
	return math.floor(n)
end
History.clamp = clamp

-- The window after growing one step, never past what is kept.
function History.nextWindow(window, kept)
	local to = window + History.STEP
	if to > kept then
		return kept
	end
	return to
end

-- Whether the tab should paint older messages: it can scroll, the player is
-- at the very top, and messages are held that are not painted. `lines` is how
-- many lines it paints and `held` how many messages it holds.
function History.wantsOlder(scrollable, atTop, lines, held)
	return scrollable and atTop and lines < held
end

-- Whether the window should shrink back: the player is at the newest line,
-- the window is wider than the base, and the chat scrolls.
function History.wantsShrink(scrollable, atBottom, window)
	return scrollable and atBottom and window > History.BASE
end

-- Whether new lines wait to be laid out: the window is wide and the player
-- is reading back.
function History.holds(window, atBottom)
	return window > History.BASE and not atBottom
end

-- How many of the oldest held messages to drop to keep at most `kept` + 1
-- (the one line vanilla keeps beyond its limit).
function History.excess(held, kept)
	local extra = held - (kept + 1)
	if extra < 0 then
		return 0
	end
	return extra
end

-- Adapter ------------------------------------------------------------------

local kept = History.BASE
local window = History.BASE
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

function History.window()
	return window
end

-- Lay out a tab from its held messages: the newest `count` of them, as
-- vanilla's own rebuild does (message:getTextWithPrefix()). A window of W
-- paints W + 1 lines, the number vanilla settles at for its limit W.
local function rebuild(tab, count, raw)
	local messages = tab.chatMessages
	local first = #messages - count + 1
	if first < 1 then
		first = 1
	end
	local lines, n = {}, 0
	for i = first, #messages do
		n = n + 1
		local line = messages[i]:getTextWithPrefix()
		lines[n] = (raw and line or decorate(messages[i], line)) .. " <LINE> "
	end
	tab.chatTextLines = lines
	tab.text = string.gsub(table.concat(lines), " <LINE> $", "")
	tab.bcStale = false
	tab:paginate()
end

local function trimHeld(tab)
	local messages = tab.chatMessages
	local extra = History.excess(#messages, kept)
	if extra > 0 then
		for _ = 1, extra do
			table.remove(messages, 1)
		end
	end
end

-- A tab that is reading back keeps its laid-out text as it is; vanilla's
-- layout call is skipped (the text is updated, the picture is not) and run
-- once the tab is settled.
local function installHold(tab)
	if tab.bcHoldInstalled then
		return
	end
	tab.bcHoldInstalled = true
	local layout = tab.paginate
	tab.bcLayout = layout
	tab.paginate = function(self, ...)
		if self.bcHold then
			self.bcStale = true
			return
		end
		self.bcStale = false
		return layout(self, ...)
	end
end

-- Lay out text that was waiting.
function History.settle(tab)
	tab.bcHold = false
	if tab.bcStale then
		tab:paginate()
	end
end

local function offsetOf(tab)
	return tab:getYScroll(), tab:getScrollHeight(), tab:getScrollAreaHeight()
end

-- Paint more (or fewer) lines of a tab, keeping what the player is looking at
-- in place when lines are added above it.
local function repaint(tab, count)
	local y, h = tab:getYScroll(), tab:getScrollHeight()
	tab.bcHold = false
	rebuild(tab, count)
	local grown = tab:getScrollHeight() - h
	if grown > 0 then
		tab:setYScroll(y - grown)
	end
end

local function setWindow(chat, to)
	window = to
	ISChat.maxLine = to
	-- Tabs that hold more lines than the window (after a shrink or a
	-- lowered setting) are cut to it.
	for _, tab in ipairs(chat.tabs or {}) do
		if #tab.chatTextLines > to + 1 then
			tab.bcHold = false
			rebuild(tab, to + 1)
			tab:setYScroll(-10000)
		end
	end
end

-- Paint every held message of the current tab (a jump to the oldest line).
function History.revealAll(tab)
	if #tab.chatTextLines >= #tab.chatMessages then
		return
	end
	window = kept
	ISChat.maxLine = kept
	repaint(tab, kept + 1)
end

-- Once a frame, for the tab on show.
function History.tick(chat)
	local tab = chat.chatText
	if not tab or not tab.chatMessages then
		return
	end
	installHold(tab)
	local y, scrollH, areaH = offsetOf(tab)
	local scrollable = ScrollNav.scrollable(scrollH, areaH)
	local atBottom = ScrollNav.atBottom(y, scrollH, areaH)
	if History.wantsShrink(scrollable, atBottom, window) then
		History.settle(tab)
		setWindow(chat, History.BASE)
		return
	end
	if History.wantsOlder(scrollable, ScrollNav.atTop(y), #tab.chatTextLines, #tab.chatMessages) then
		if #tab.chatTextLines >= window then
			window = History.nextWindow(window, kept)
			ISChat.maxLine = window
		end
		repaint(tab, window + 1)
		return
	end
	tab.bcHold = History.holds(window, atBottom)
	if not tab.bcHold and tab.bcStale then
		tab:paginate()
		tab:setYScroll(-10000)
	end
end

-- Apply the setting: how many lines each tab keeps.
function History.setKept(chat, n)
	kept = clamp(n)
	if window > kept then
		window = kept
	end
	ISChat.maxLine = window
	for _, tab in ipairs(chat and chat.tabs or {}) do
		trimHeld(tab)
		if #tab.chatTextLines > window + 1 then
			tab.bcHold = false
			rebuild(tab, window + 1)
			tab:setYScroll(-10000)
		end
	end
end

function History.onMessage(message, tabID)
	local chat = ISChat.instance
	if not chat then
		return
	end
	for _, tab in ipairs(chat.tabs or {}) do
		if tab.tabID == tabID and tab.chatMessages[#tab.chatMessages] == message then
			trimHeld(tab)
			return
		end
	end
end

-- Registered after vanilla's own listener (see BetterChatUI.attach), so the
-- message is already in the tab. Wrapping also covers the two vanilla menu
-- actions that rebuild or clear a tab without regard to the window.
function History.install()
	if installed then
		return
	end
	installed = true
	Events.OnAddMessage.Add(History.onMessage)
	local updatePrefixes = ISChat.updateChatPrefixSettings
	ISChat.updateChatPrefixSettings = function(self, ...)
		updatePrefixes(self, ...)
		-- Vanilla rebuilt every tab from every held message.
		for _, tab in ipairs(self.tabs or {}) do
			tab.bcHold = false
			if #tab.chatTextLines > window + 1 then
				-- Mentions marks its lines again right after this.
				rebuild(tab, window + 1, true)
				tab:setYScroll(-10000)
			end
		end
	end
	local clear = ISChat.onContextClear
	ISChat.onContextClear = function(self, ...)
		clear(self, ...)
		-- Vanilla forgets the lines but not the messages behind them, so
		-- they would come back as the player scrolled up.
		self.chatText.chatMessages = {}
		self.chatText.bcHold = false
	end
end

return History
