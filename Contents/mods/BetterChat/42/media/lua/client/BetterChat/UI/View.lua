-- Filtered views of the chat text, for the stream-tabs layout.
--
-- A stream tab shows only the lines of one stream. Vanilla's text panel cannot
-- be filtered (its rows are the game's own, and vanilla appends to them on
-- every message), so each stream tab of a vanilla chat tab gets a panel of its
-- own, made the way the game makes its tab panels, holding just that stream's
-- messages and rows. It is a tab as far as the history window is concerned
-- (History.setSource): the same windowing, layout hold, place keeping and
-- Mentions marks, with the same kept-lines limit.
--
-- History. Each vanilla tab keeps, per stream, the last messages of that
-- stream (up to the kept-lines limit), whether or not a view is open and
-- whatever layout is on: a log of message references, one insert per message.
-- A view's messages are that log, so the same traffic gives the same tab
-- history however the player opened, closed or toggled tabs. The log is
-- seeded once from the messages the vanilla tab holds when it is first needed,
-- and cleared with the vanilla tab (the game's clear) or the connection.
--
-- Cost. A view's panel is made when its tab is first shown (rows for the
-- newest few messages of its log) and from then on gets the lines of its
-- stream as they arrive, one join of at most a window of rows. Only the view
-- on show is laid out; the others, and the vanilla panel while a view covers
-- it, keep their layout waiting (History.hold) and lay out when they come
-- back. A line that belongs to no stream tab (a radio or server line, or one
-- the game gave no chat) is in no log; it shows under Everything, the vanilla
-- panel.
local Tabs = require("BetterChat/Tabs")
local History = require("BetterChat/UI/History")
local Scroll = require("BetterChat/UI/Scroll")

local View = {}

local views = {}
-- Per vanilla tab: { by = { [stream] = list of messages } }.
local logs = {}
local viewsVersion = 0
-- The cap the logs keep, as a tab's panel would (the kept-lines setting).
local LOG_TAB = { maxLines = 500 }
-- The view on show, or nil while the vanilla panel shows.
View.current = nil
local installed = false

-- The raw chat type string of a message, as the engine reads it.
local function rawOf(message)
	local channel = message:getChat()
	return channel and tostring(channel:getType())
end

-- The stream a message belongs to, or nil.
function View.streamOf(message)
	return Tabs.streamOf(rawOf(message))
end

local function lineOf(message)
	return History.decorate(message, message:getTextWithPrefix()) .. " <LINE> "
end

local function joined(lines)
	return (string.gsub(table.concat(lines), " <LINE> $", ""))
end

local function find(base, stream)
	for i = 1, #views do
		local v = views[i]
		if v.bcBase == base and v.bcStream == stream then
			return v
		end
	end
	return nil
end

local function addToLog(entry, message)
	local stream = View.streamOf(message)
	if not stream then
		return
	end
	local list = entry.by[stream]
	if not list then
		list = {}
		entry.by[stream] = list
	end
	list[#list + 1] = message
	local cap = History.limit(LOG_TAB)
	while #list > cap do
		table.remove(list, 1)
	end
end

-- The logs of a vanilla tab, seeded from what it holds the first time.
local function logsFor(base)
	local entry = logs[base]
	if not entry then
		entry = { by = {} }
		logs[base] = entry
		local from = base.chatMessages
		for i = 1, #from do
			addToLog(entry, from[i])
		end
	end
	return entry
end

local function build(view)
	local entry = logsFor(view.bcBase)
	local messages = entry.by[view.bcStream]
	if not messages then
		messages = {}
		entry.by[view.bcStream] = messages
	end
	view.chatMessages = messages
	while #messages > History.limit(view) do
		table.remove(messages, 1)
	end
	local lines = {}
	for i = math.max(1, #messages - History.base() + 1), #messages do
		lines[#lines + 1] = lineOf(messages[i])
	end
	view.chatTextLines = lines
	view.text = joined(lines)
end

local function create(chat, base, stream)
	local view = chat:createTab()
	view.bcView, view.bcBase, view.bcStream, view.bcFresh = true, base, stream, true
	view.tabTitle, view.tabID = base.tabTitle, base.tabID
	view.parent = chat
	view:setUIName("BetterChat view of '" .. tostring(base.tabTitle) .. "': " .. stream)
	build(view)
	view:setVisible(false)
	chat:addChild(view)
	History.adopt(view)
	-- Not laid out until it is shown.
	History.hold(view, true)
	view.bcStale = true
	views[#views + 1] = view
	viewsVersion = viewsVersion + 1
	-- Widgets added to the chat before a panel sit under it; keep the scroll widgets on top.
	if Scroll.raise then
		Scroll.raise()
	end
	return view
end

local function discard(chat, view)
	if View.current == view then
		View.current = nil
		view.bcBase.bcCovered = false
	end
	view:setVisible(false)
	chat:removeChild(view)
end

-- Put the view over its vanilla tab's panel: the same place and size.
function View.sync(chat, view)
	local base = view.bcBase
	local x = base:getAbsoluteX() - chat:getAbsoluteX()
	local y = base:getAbsoluteY() - chat:getAbsoluteY()
	local w, h = base:getWidth(), base:getHeight()
	if view:getX() ~= x then
		view:setX(x)
	end
	if view:getY() ~= y then
		view:setY(y)
	end
	if view:getWidth() ~= w then
		view:setWidth(w)
	end
	if view:getHeight() ~= h then
		view:setHeight(h)
	end
end

-- The vanilla panel shows again (when its tab is the one on show).
local function uncover(chat, base)
	base.bcCovered = false
	-- A tab that is not the one on show keeps waiting (a grown one as it did before).
	if base == chat.chatText then
		base:setVisible(true)
		History.hold(base, false)
	else
		base:setVisible(false)
	end
end

-- Stop covering.
function View.hide(chat)
	local view = View.current
	if not view then
		return
	end
	View.current = nil
	view:setVisible(false)
	History.hold(view, true)
	uncover(chat, view.bcBase)
end

-- Show the view of `stream` over vanilla tab `base`, making it if it is new.
-- Returns it. Called every frame while a stream tab is active.
function View.show(chat, base, stream)
	local view = find(base, stream) or create(chat, base, stream)
	if View.current ~= view then
		local old = View.current
		if old then
			-- Another view of the same vanilla tab keeps the panel covered.
			View.current = nil
			old:setVisible(false)
			History.hold(old, true)
			if old.bcBase ~= base then
				uncover(chat, old.bcBase)
			end
		end
		View.current = view
		if not base.bcCovered then
			base.bcCovered = true
			History.hold(base, true)
		end
		View.sync(chat, view)
		view:setVisible(true)
		base:setVisible(false)
		History.hold(view, false)
		if view.bcFresh then
			view.bcFresh = false
			view:setYScroll(-10000)
		end
		return view
	end
	View.sync(chat, view)
	if base:getIsVisible() then
		base:setVisible(false)
	end
	return view
end

-- The chat's tabs and the views, in one list that is only made again when a
-- tab or a view came or went (a message allocates nothing here).
local cache, cacheChat, cacheVersion = {}, nil, -1
function View.tabs(chat)
	local tabs = chat.tabs or {}
	if #views == 0 then
		return tabs
	end
	local same = cacheChat == chat and cacheVersion == viewsVersion and #cache == #tabs + #views
	if same then
		for i = 1, #tabs do
			if cache[i] ~= tabs[i] then
				same = false
				break
			end
		end
	end
	if not same then
		cache, cacheChat, cacheVersion = {}, chat, viewsVersion
		for i = 1, #tabs do
			cache[i] = tabs[i]
		end
		for i = 1, #views do
			cache[#cache + 1] = views[i]
		end
	end
	return cache
end

function View.shown(chat)
	local view = View.current
	if view and view.bcBase == chat.chatText then
		return view
	end
	return chat.chatText
end

local function forgetViews(chat, keep)
	local kept = {}
	for i = 1, #views do
		if keep(views[i]) then
			kept[#kept + 1] = views[i]
		else
			discard(chat, views[i])
		end
	end
	views = kept
	viewsVersion = viewsVersion + 1
end

-- The vanilla tab `base`'s rows are gone (the game's clear): its views and
-- logs start again.
function View.drop(chat, base)
	forgetViews(chat, function(view)
		return view.bcBase ~= base
	end)
	logs[base] = nil
end

-- Take the views down (the layout was left); the logs stay.
function View.clear(chat)
	View.hide(chat)
	forgetViews(chat, function()
		return false
	end)
end

-- The connection ended: nothing of the session is kept.
function View.reset(chat)
	View.clear(chat)
	logs = {}
end

function View.count()
	return #views
end

-- A line arrived for vanilla tab `tabID`: add it to the view of its stream,
-- when there is one. Registered after the game's own listener (so the vanilla
-- tab holds the line, unless the author is muted, and then there is nothing to
-- add) and before the history's. The append is the game's own (ISChat
-- addLineInChat): drop the oldest row past the limit, add the row, lay out,
-- stay at the newest line when that is where the reader was.
function View.onMessage(message, tabID)
	local chat = ISChat.instance
	if not chat then
		return
	end
	local stream = View.streamOf(message)
	if not stream then
		return
	end
	local base
	for _, tab in ipairs(chat.tabs or {}) do
		if tab.tabID == tabID then
			base = tab
			break
		end
	end
	if not base or base.chatMessages[#base.chatMessages] ~= message then
		return
	end
	local seeded = logs[base] ~= nil
	local entry = logsFor(base)
	local view = find(base, stream)
	if not view then
		-- (A log seeded just now already holds this message.)
		if seeded then
			addToLog(entry, message)
		end
		return
	end
	local lines = view.chatTextLines
	local atBottom = true
	if view == View.current then
		local vscroll = view.vscroll
		atBottom = view:getScrollHeight() <= view:getHeight() or (vscroll and vscroll.pos == 1)
	end
	if #lines > ISChat.maxLine then
		table.remove(lines, 1)
	end
	lines[#lines + 1] = lineOf(message)
	view.chatMessages[#view.chatMessages + 1] = message
	-- A view waiting to be laid out joins its rows when it is, not per message.
	if view.bcHold then
		view.bcTextDirty = true
	else
		view.text = joined(lines)
	end
	view:paginate()
	if view == View.current and atBottom then
		view:setYScroll(-10000)
	end
end

-- After the game rebuilt its tabs for a prefix toggle (timestamps, tags, font):
-- redo each view's rows from its messages the same way. A view never shown has
-- no picture to keep and is simply made again when it is.
local function rebuild(chat)
	forgetViews(chat, function(view)
		if view.bcFresh then
			return false
		end
		local lines = {}
		for j = 1, #view.chatMessages do
			lines[j] = lineOf(view.chatMessages[j])
		end
		view.chatTextLines = lines
		view.text = joined(lines)
		return true
	end)
end

-- Views and logs of a tab that is no longer one of the chat's go (the game
-- replaces its tabs when the chat is set up again, without saying so).
function View.prune(chat)
	local function present(base)
		for _, tab in ipairs(chat.tabs or {}) do
			if tab == base then
				return true
			end
		end
		return false
	end
	forgetViews(chat, function(view)
		return present(view.bcBase)
	end)
	for base in pairs(logs) do
		if not present(base) then
			logs[base] = nil
		end
	end
end

-- Before History.install, so a view has its line when the history looks.
function View.install()
	if installed then
		return
	end
	installed = true
	History.setSource(View.tabs, View.shown, rebuild)
	Events.OnAddMessage.Add(View.onMessage)
	Events.OnTabRemoved.Add(function()
		if ISChat.instance then
			View.prune(ISChat.instance)
		end
	end)
	local clear = ISChat.onContextClear
	if clear then
		ISChat.onContextClear = function(self, ...)
			local base = self.chatText
			clear(self, ...)
			if base then
				View.drop(self, base)
			end
		end
	end
end

return View
