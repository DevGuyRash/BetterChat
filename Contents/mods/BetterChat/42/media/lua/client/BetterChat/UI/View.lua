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
-- Cost. A view is built the first time its tab is shown, from the messages the
-- vanilla tab holds (their rows are made only for the newest few, as for any
-- tab), and from then on gets the lines of its stream as they arrive, one
-- table insert and one join of at most a window of rows. Only the view on show
-- is laid out; the others, and the vanilla panel while a view covers it, keep
-- their layout waiting (History.hold) and lay out when they come back. A line
-- that belongs to no stream tab (a radio or server line, or one the game gave
-- no chat) is in no view; it shows under Everything, the vanilla panel.
local Tabs = require("BetterChat/Tabs")
local History = require("BetterChat/UI/History")
local Scroll = require("BetterChat/UI/Scroll")

local View = {}

local views = {}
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

-- The messages of `stream` among a vanilla tab's, oldest first, cut to what a
-- view keeps.
local function choose(base, stream, limit)
	local out, from = {}, base.chatMessages
	for i = 1, #from do
		if View.streamOf(from[i]) == stream then
			out[#out + 1] = from[i]
		end
	end
	local drop = #out - limit
	if drop > 0 then
		local kept = {}
		for i = drop + 1, #out do
			kept[#kept + 1] = out[i]
		end
		out = kept
	end
	return out
end

local function build(view)
	view.chatMessages = choose(view.bcBase, view.bcStream, History.limit(view))
	local messages = view.chatMessages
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
	-- Widgets added to the chat before a panel sit under it; keep the scroll widgets on top.
	if Scroll.raise then
		Scroll.raise()
	end
	return view
end

local function discard(chat, view)
	if View.current == view then
		View.current = nil
	end
	if view.bcBase then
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
	base:setVisible(base == chat.chatText)
	History.hold(base, false)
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

function View.tabs(chat)
	local tabs = chat.tabs or {}
	if #views == 0 then
		return tabs
	end
	local all = {}
	for i = 1, #tabs do
		all[i] = tabs[i]
	end
	for i = 1, #views do
		all[#all + 1] = views[i]
	end
	return all
end

function View.shown(chat)
	local view = View.current
	if view and view.bcBase == chat.chatText then
		return view
	end
	return chat.chatText
end

-- The vanilla tab `base`'s rows are gone (the game's clear): its views start again.
function View.drop(chat, base)
	local keep = {}
	for i = 1, #views do
		if views[i].bcBase == base then
			discard(chat, views[i])
		else
			keep[#keep + 1] = views[i]
		end
	end
	views = keep
end

-- Forget every view (the chat window went away, or the layout was left).
function View.clear(chat)
	View.hide(chat)
	for i = 1, #views do
		discard(chat, views[i])
	end
	views = {}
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
	if not chat or #views == 0 then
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
	local view = find(base, stream)
	if not view then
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
	view.text = joined(lines)
	view:paginate()
	if view == View.current and atBottom then
		view:setYScroll(-10000)
	end
end

-- After the game rebuilt its tabs for a prefix toggle (timestamps, tags, font):
-- redo each view's rows from its messages the same way. A view never shown has
-- no picture to keep and is simply made again when it is.
local function rebuild(chat)
	local keep = {}
	for i = 1, #views do
		local view = views[i]
		if view.bcFresh then
			discard(chat, view)
		else
			local lines = {}
			for j = 1, #view.chatMessages do
				lines[j] = lineOf(view.chatMessages[j])
			end
			view.chatTextLines = lines
			view.text = joined(lines)
			keep[#keep + 1] = view
		end
	end
	views = keep
end

-- Views of a tab that left the chat go with it.
function View.prune(chat)
	local keep = {}
	for i = 1, #views do
		local present = false
		for _, tab in ipairs(chat.tabs or {}) do
			present = present or tab == views[i].bcBase
		end
		if present then
			keep[#keep + 1] = views[i]
		else
			discard(chat, views[i])
		end
	end
	views = keep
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
