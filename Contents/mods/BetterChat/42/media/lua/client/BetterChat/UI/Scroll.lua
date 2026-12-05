-- The chat's scroll bar and jump-to-oldest / jump-to-newest buttons, and the
-- keys that scroll it while a chat text box has focus. Vanilla hides the
-- chat's own scroll bar, so this draws a themed one (track and draggable
-- thumb), and the two arrow buttons at the ends of its column, or stacked at
-- one end, or in the tab bar, as ScrollNav.layout places them; the bar and the
-- buttons are shown independently. The widgets follow the chat's
-- fade, the theme and whichever tab is showing, and the text is wrapped short
-- of them so they never cover a letter or the composer row.
--
-- Page Up and Page Down (Ctrl for the oldest and newest line) never reach Lua
-- as key events while a text box has focus (the game's text entry takes them;
-- only Escape and Tab reach onOtherKey, and Lua's isKeyDown reads false), so
-- they are polled once a frame through Keyboard.isKeyDown, which reads the real
-- key state. The game moves the text caret for Home and End even with Ctrl held,
-- so those keys are not used. The game does not act on the polled keys while a
-- text box has focus, and they are ignored unless one does.
require("ISUI/ISPanel")
local Theme = require("BetterChat/UI/Theme")
local Draw = require("BetterChat/UI/Draw")
local ScrollNav = require("BetterChat/UI/ScrollNav")
local History = require("BetterChat/UI/History")

local Scroll = {}

local state = {
	chat = nil,
	up = nil,
	down = nil,
	track = nil,
	mode = "off",
	bar = false,
	shownButtons = false,
	shownTrack = false,
	layout = nil,
	-- What the placed layout was computed from, so a frame with nothing
	-- changed does no layout work and allocates nothing.
	key = {
		mode = "",
		bar = false,
		tx = 0,
		ty = 0,
		tw = 0,
		th = 0,
		used = -1,
		bx = 0,
		by = 0,
		bw = 0,
		bh = 0,
		clip = 0,
	},
	pageUp = {},
	pageDown = {},
	dragging = false,
}

local function lineHeight(tab)
	local font = tab.font or tab.defaultFont or UIFont.Small
	return getTextManager():getFontFromEnum(font):getLineHeight()
end

-- Whether a chat text box (the message box, the recipient box or the stream box,
-- which holds the keyboard through a hidden entry) has focus.
local function entryFocused(chat)
	if chat.textEntry and chat.textEntry:isFocused() then
		return true
	end
	for _, child in pairs(chat.children) do
		if child.Type == "BCRecipientField" then
			if child.entry and child.entry:isFocused() then
				return true
			end
			local picker = child.picker
			if picker and picker.search and picker.search:isFocused() then
				return true
			end
		end
		if child.Type == "BCStreamChip" and child.sink and child.sink:isFocused() then
			return true
		end
	end
	return false
end

-- Scroll the tab on show: "top", "bottom", "pageUp" or "pageDown".
function Scroll.act(action)
	local chat = state.chat
	local tab = chat and History.shown(chat)
	if not tab then
		return
	end
	-- The reader moving: never pulled back to the newest line (History.tick).
	tab.bcUserScroll = true
	if action == "top" then
		History.revealAll(tab)
	elseif action == "bottom" then
		History.toBottom(tab)
	end
	tab:setYScroll(
		ScrollNav.target(action, tab:getYScroll(), tab:getScrollHeight(), tab:getScrollAreaHeight(), lineHeight(tab))
	)
	if action == "pageUp" then
		-- At the top of what is painted, paint older messages now so a held
		-- key keeps going.
		History.tick(chat, getTimestampMs(), false)
	end
end

-- The buttons ---------------------------------------------------------------

local JumpButton = ISPanel:derive("BCJumpButton")

function JumpButton:new(kind)
	local o = ISPanel.new(self, 0, 0, ScrollNav.SIZE, ScrollNav.SIZE)
	o.kind = kind
	o.background = false
	o.disabled = false
	return o
end

function JumpButton:prerender()
	local t = Theme.get()
	local hot = not self.disabled and self:isMouseOver()
	Draw.fill(self, 0, 0, self.width, self.height, t.input)
	if hot then
		Draw.fill(self, 0, 0, self.width, self.height, t.hover)
	end
	Draw.frame(self, 0, 0, self.width, self.height, hot and t.inputFocus or t.inputBorder)
	local size = 4
	Draw.caret(
		self,
		math.floor(self.width / 2),
		math.floor((self.height - size) / 2),
		size,
		self.disabled and t.faint or t.text,
		self.kind == "up"
	)
end

function JumpButton:onMouseDown(_x, _y)
	return true
end

function JumpButton:onMouseUp(_x, _y)
	if not self.disabled then
		Scroll.act(self.kind == "up" and "top" or "bottom")
	end
	return true
end

-- The scroll bar --------------------------------------------------------------

local Track = ISPanel:derive("BCScrollTrack")

function Track:new()
	local o = ISPanel.new(self, 0, 0, ScrollNav.TRACK_WIDTH, 40)
	o.background = false
	o.dragging = false
	return o
end

-- The thumb's top and height for the tab on show.
function Track:thumb()
	local tab = History.shown(state.chat)
	return ScrollNav.thumb(self.height, tab:getScrollHeight(), tab:getScrollAreaHeight(), tab:getYScroll())
end

function Track:prerender()
	local t = Theme.get()
	Draw.fill(self, 0, 0, self.width, self.height, t.input)
	Draw.frame(self, 0, 0, self.width, self.height, t.inputBorder)
	local tab = History.shown(state.chat)
	if not tab or not ScrollNav.scrollable(tab:getScrollHeight(), tab:getScrollAreaHeight()) then
		return
	end
	if self.dragging then
		-- Keep the thumb under the pointer when the text under it grew.
		self:drag()
	end
	local top, h = self:thumb()
	local c = t.dim
	if self.dragging then
		c = t.accent
	elseif self:isMouseOver() then
		c = t.text
	end
	Draw.fill(self, 3, top + 2, self.width - 6, h - 4, c, 0.55)
end

function Track:onMouseDown(_x, y)
	local tab = History.shown(state.chat)
	if not tab or not ScrollNav.scrollable(tab:getScrollHeight(), tab:getScrollAreaHeight()) then
		return true
	end
	local top, h = self:thumb()
	if y >= top and y < top + h then
		self.dragging, self.grab = true, y - top
		state.dragging = true
		self:setCapture(true)
	elseif y < top then
		Scroll.act("pageUp")
	else
		Scroll.act("pageDown")
	end
	return true
end

function Track:drag()
	local tab = History.shown(state.chat)
	tab.bcUserScroll = true
	local _, h = self:thumb()
	local to = ScrollNav.offsetFromThumb(
		self:getMouseY() - self.grab,
		self.height,
		h,
		tab:getScrollHeight(),
		tab:getScrollAreaHeight()
	)
	tab:setYScroll(to)
end

function Track:onMouseMove(_dx, _dy)
	if self.dragging then
		self:drag()
	end
end

function Track:onMouseMoveOutside(dx, dy)
	self:onMouseMove(dx, dy)
end

function Track:onMouseUp(_x, _y)
	self.dragging = false
	state.dragging = false
	self:setCapture(false)
	return true
end

function Track:onMouseUpOutside(x, y)
	self:onMouseUp(x, y)
end

-- Layout -------------------------------------------------------------------

local function place(widget, x, y, w, h)
	widget:setX(x)
	widget:setY(y)
	widget:setWidth(w)
	widget:setHeight(h)
end

-- The width kept clear at the right of the text, per tab. Vanilla's own
-- margin stays when it is already wider.
local function applyReserve(tab, reserve)
	tab.bcBaseMargin = tab.bcBaseMargin or tab.marginRight or 0
	local want = math.max(tab.bcBaseMargin, reserve)
	if tab.marginRight ~= want then
		tab.marginRight = want
		tab:paginate()
	end
end

local function layoutWidgets(chat, tab)
	local key = state.key
	local ax, ay = chat:getAbsoluteX(), chat:getAbsoluteY()
	local tx, ty = tab:getAbsoluteX() - ax, tab:getAbsoluteY() - ay
	local tw, th = tab:getWidth(), tab:getHeight()
	-- The column ends at the chat's inner right edge, where vanilla ends its
	-- message box; a lone tab's text panel runs the chat's full width, past it.
	local inner = chat:getWidth() - (chat.inset or 2) - tx
	if tw > inner then
		tw = inner
	end
	-- The text wraps from the panel's own right edge, so the part of it past
	-- the column is kept clear too.
	local clip = tab:getWidth() - tw
	-- The message box can sit a little over the foot of the text area; the
	-- widgets stop at its top so they never cover it.
	local entry = chat.textEntry
	if entry then
		local room = entry:getY() - ty
		if room > 0 and room < th then
			th = room
		end
	end
	local panel = chat.panel
	local hasBar = chat.tabCnt > 1 and panel and panel:getIsVisible()
	local bx, by, bw, bh, used = 0, 0, 0, 0, -1
	if hasBar then
		bx, by, bw, bh = panel:getX(), panel:getY(), panel:getWidth(), panel.tabHeight
		used = bx + 1 + panel:getWidthOfAllTabs()
	end
	if
		key.mode == state.mode
		and key.bar == state.bar
		and key.tx == tx
		and key.ty == ty
		and key.tw == tw
		and key.th == th
		and key.used == used
		and key.bx == bx
		and key.by == by
		and key.bw == bw
		and key.bh == bh
		and key.clip == clip
	then
		return state.layout
	end
	if state.raise then
		state.raise()
	end
	key.mode, key.bar, key.tx, key.ty, key.tw, key.th = state.mode, state.bar, tx, ty, tw, th
	key.used, key.bx, key.by, key.bw, key.bh, key.clip = used, bx, by, bw, bh, clip
	local tabBar = hasBar and { x = bx, y = by, w = bw, h = bh, used = used } or nil
	local layout = ScrollNav.layout(state.mode, state.bar, { x = tx, y = ty, w = tw, h = th }, tabBar)
	if layout and layout.reserve > 0 then
		layout.reserve = layout.reserve + clip
	end
	state.layout = layout
	if layout then
		if layout.up then
			place(state.up, layout.up.x, layout.up.y, layout.size, layout.size)
			place(state.down, layout.down.x, layout.down.y, layout.size, layout.size)
		end
		if layout.track then
			local t = layout.track
			place(state.track, t.x, t.y, t.w, t.h)
		end
	end
	for _, other in ipairs(History.tabs(chat)) do
		applyReserve(other, layout and layout.reserve or 0)
	end
	return layout
end

-- Let go of the thumb (the release can be missed when the chat or the bar is
-- hidden while the button is down).
local function releaseDrag()
	if state.dragging then
		state.dragging = false
		state.track.dragging = false
		state.track:setCapture(false)
	end
end

local function show(up, track)
	if not track then
		releaseDrag()
	end
	if state.shownButtons ~= up then
		state.up:setVisible(up)
		state.down:setVisible(up)
		state.shownButtons = up
	end
	if state.shownTrack ~= track then
		state.track:setVisible(track)
		state.shownTrack = track
	end
end

-- Keys ---------------------------------------------------------------------

local function poll(chat, keyState, name, code, ctrl, now)
	-- A page repeats while held; a jump (Ctrl) acts once per press.
	if ScrollNav.keyStep(keyState, Keyboard.isKeyDown(code), now, not ctrl) and entryFocused(chat) then
		Scroll.act(ScrollNav.keyAction(name, ctrl))
	end
end

local function pollKeys(chat)
	local now = getTimestampMs()
	local ctrl = Keyboard.isKeyDown(Keyboard.KEY_LCONTROL) or Keyboard.isKeyDown(Keyboard.KEY_RCONTROL)
	poll(chat, state.pageUp, "pageUp", Keyboard.KEY_PRIOR, ctrl, now)
	poll(chat, state.pageDown, "pageDown", Keyboard.KEY_NEXT, ctrl, now)
end

local function tick(chat)
	local tab = History.shown(chat)
	if not tab or not chat:getIsVisible() then
		releaseDrag()
		show(false, false)
		return
	end
	if state.dragging and not isMouseButtonDown(0) then
		releaseDrag()
	end
	History.tick(chat, getTimestampMs(), state.dragging)
	pollKeys(chat)
	if state.mode == "off" and not state.bar then
		show(false, false)
		return
	end
	local layout = layoutWidgets(chat, tab)
	local alpha = layout and chat:calcAlpha(ISChat.minControlOpaque, ISChat.maxGeneralOpaque, chat.fade:fraction()) or 0
	if not layout or alpha <= 0.02 then
		show(false, false)
		return
	end
	if layout.reserve and tab.marginRight ~= math.max(tab.bcBaseMargin or 0, layout.reserve) then
		applyReserve(tab, layout.reserve)
	end
	local hasButtons, hasTrack = layout.up ~= nil, layout.track ~= nil
	show(hasButtons, hasTrack)
	local y, scrollH, area = tab:getYScroll(), tab:getScrollHeight(), tab:getScrollAreaHeight()
	if hasButtons then
		state.up.bcAlpha, state.down.bcAlpha = alpha, alpha
		state.up.disabled = ScrollNav.atTop(y) and not History.hasOlder(tab)
		state.down.disabled = ScrollNav.atBottom(y, scrollH, area)
	end
	if hasTrack then
		state.track.bcAlpha = alpha
	end
end

-- Apply the settings: where the buttons go and whether the bar shows. The two
-- are independent: buttons at the bar's ends never turn the bar on.
function Scroll.configure(mode, bar)
	state.mode = mode
	state.bar = bar == true
	local chat = state.chat
	if chat then
		-- Wrap or unwrap the text now rather than at the next layout change.
		state.key.mode = ""
		if chat.chatText and mode == "off" and not state.bar then
			for _, tab in ipairs(History.tabs(chat)) do
				applyReserve(tab, 0)
			end
		end
	end
end

function Scroll.attach(chat)
	if state.chat == chat then
		return
	end
	state.chat = chat
	state.up = JumpButton:new("up")
	state.down = JumpButton:new("down")
	state.track = Track:new()
	for _, widget in ipairs({ state.up, state.down, state.track }) do
		widget:initialise()
		widget:instantiate()
		widget:setVisible(false)
		chat:addChild(widget)
	end
	-- Widgets added to the chat before a tab's text panel sit under it, and the
	-- panel then takes the mouse; keep ours on top as tabs are added.
	-- (Re-adding puts them last among the chat's children, which is the order the
	-- game draws and picks in; bringToTop would make them top-level windows.)
	local function raise()
		for _, widget in ipairs({ state.up, state.down, state.track }) do
			chat:removeChild(widget)
			chat:addChild(widget)
		end
		state.shownButtons, state.shownTrack = nil, nil
	end
	raise()
	-- A second window must not leave the first one's hook behind.
	if state.raiseHook then
		Events.OnTabAdded.Remove(state.raiseHook)
	end
	state.raiseHook = raise
	Events.OnTabAdded.Add(raise)
	state.raise = raise
	Scroll.raise = raise
	-- A hidden chat draws nothing, so nothing here runs to notice: let go when it is hidden.
	local setVisible = chat.setVisible
	chat.setVisible = function(self, visible, ...)
		if not visible then
			releaseDrag()
		end
		return setVisible(self, visible, ...)
	end
	local prerender = chat.prerender
	chat.prerender = function(self)
		prerender(self)
		tick(self)
	end
end

return Scroll
