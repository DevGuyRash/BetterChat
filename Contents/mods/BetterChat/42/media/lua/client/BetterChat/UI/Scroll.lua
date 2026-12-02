-- Jump-to-oldest and jump-to-newest buttons for the chat, and the keys that
-- scroll it while it has focus. The buttons are two small widgets on the chat
-- window, placed by ScrollNav.layout; they follow the chat's fade, the theme
-- and whichever tab is showing, and the text beside them is wrapped short of
-- them so they never cover a letter or the composer row.
--
-- Page Up, Page Down and Ctrl+Home / Ctrl+End never reach Lua as key events
-- while a text box has focus (the game's text entry takes them; only Escape
-- and Tab reach onOtherKey, and Lua's isKeyDown reads false), so they are
-- polled once a frame through Keyboard.isKeyDown, which reads the real key
-- state. The game does not act on them while a text box has focus.
require("ISUI/ISPanel")
local Theme = require("BetterChat/UI/Theme")
local Draw = require("BetterChat/UI/Draw")
local ScrollNav = require("BetterChat/UI/ScrollNav")
local History = require("BetterChat/UI/History")
local Settings = require("BetterChat/UI/Settings")

local Scroll = {}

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

local state = {
	chat = nil,
	up = nil,
	down = nil,
	-- What the placed layout was computed from, so a frame with nothing
	-- changed does no layout work and allocates nothing.
	key = { mode = "", tx = 0, ty = 0, tw = 0, th = 0, bar = -1, bx = 0, by = 0, bw = 0, bh = 0 },
	keys = { pageUp = {}, pageDown = {}, home = {}, ["end"] = {} },
}

local function lineHeight(tab)
	local font = tab.font or tab.defaultFont or UIFont.Small
	return getTextManager():getFontFromEnum(font):getLineHeight()
end

-- Scroll the tab on show: "top", "bottom", "pageUp" or "pageDown".
function Scroll.act(action)
	local chat = state.chat
	local tab = chat and chat.chatText
	if not tab then
		return
	end
	if action == "top" then
		History.revealAll(tab)
	elseif action == "bottom" then
		History.settle(tab)
	end
	local to =
		ScrollNav.target(action, tab:getYScroll(), tab:getScrollHeight(), tab:getScrollAreaHeight(), lineHeight(tab))
	tab:setYScroll(to)
	if action == "pageUp" then
		-- At the top of what is painted, paint older messages now so a held
		-- key keeps going.
		History.tick(chat)
	end
end

local function placeButton(button, at, size)
	button:setX(at.x)
	button:setY(at.y)
	button:setWidth(size)
	button:setHeight(size)
end

-- The width kept clear at the right of the text, per tab. Vanilla's own
-- margin stays when it is already wider.
local function applyReserve(tab, reserve)
	tab.bcBaseMargin = tab.bcBaseMargin or tab.marginRight
	local want = math.max(tab.bcBaseMargin, reserve)
	if tab.marginRight ~= want then
		tab.marginRight = want
		tab:paginate()
	end
end

local function layoutButtons(chat, tab, mode)
	local key = state.key
	local ax, ay = chat:getAbsoluteX(), chat:getAbsoluteY()
	local tx, ty = tab:getAbsoluteX() - ax, tab:getAbsoluteY() - ay
	local tw, th = tab:getWidth(), tab:getHeight()
	local panel = chat.panel
	local hasBar = chat.tabCnt > 1 and panel and panel:getIsVisible()
	local bx, by, bw, bh, used = 0, 0, 0, 0, -1
	if hasBar then
		bx, by, bw, bh = panel:getX(), panel:getY(), panel:getWidth(), panel.tabHeight
		used = bx + 1 + panel:getWidthOfAllTabs()
	end
	if
		key.mode == mode
		and key.tx == tx
		and key.ty == ty
		and key.tw == tw
		and key.th == th
		and key.bar == used
		and key.bx == bx
		and key.by == by
		and key.bw == bw
		and key.bh == bh
	then
		return state.layout
	end
	key.mode, key.tx, key.ty, key.tw, key.th = mode, tx, ty, tw, th
	key.bar, key.bx, key.by, key.bw, key.bh = used, bx, by, bw, bh
	local bar = hasBar and { x = bx, y = by, w = bw, h = bh, used = used } or nil
	local layout = ScrollNav.layout(mode, { x = tx, y = ty, w = tw, h = th }, bar)
	state.layout = layout
	if layout then
		placeButton(state.up, layout.up, layout.size)
		placeButton(state.down, layout.down, layout.size)
	end
	for _, other in ipairs(chat.tabs or {}) do
		applyReserve(other, layout and layout.reserve or 0)
	end
	return layout
end

local function pollKeys()
	local now = getTimestampMs()
	if not ISChat.focused then
		for _, s in pairs(state.keys) do
			ScrollNav.keyStep(s, false, now)
		end
		return
	end
	local ctrl = Keyboard.isKeyDown(Keyboard.KEY_LCONTROL) or Keyboard.isKeyDown(Keyboard.KEY_RCONTROL)
	local keys = state.keys
	local function poll(name, code)
		if ScrollNav.keyStep(keys[name], Keyboard.isKeyDown(code), now) then
			local action = ScrollNav.keyAction(name, ctrl)
			if action then
				Scroll.act(action)
			end
		end
	end
	poll("pageUp", Keyboard.KEY_PRIOR)
	poll("pageDown", Keyboard.KEY_NEXT)
	poll("home", Keyboard.KEY_HOME)
	poll("end", Keyboard.KEY_END)
end

local function tick(chat)
	local tab = chat.chatText
	if not tab or not chat:getIsVisible() then
		state.up:setVisible(false)
		state.down:setVisible(false)
		return
	end
	History.tick(chat)
	pollKeys()
	local mode = Settings.jumpButtons()
	local layout = mode ~= "off" and layoutButtons(chat, tab, mode) or nil
	if mode == "off" and state.key.mode ~= "off" then
		state.key.mode = "off"
		state.layout = nil
		for _, other in ipairs(chat.tabs or {}) do
			applyReserve(other, 0)
		end
	end
	local alpha = chat:calcAlpha(ISChat.minControlOpaque, ISChat.maxGeneralOpaque, chat.fade:fraction())
	local show = layout ~= nil and alpha > 0.02
	state.up:setVisible(show)
	state.down:setVisible(show)
	if not show then
		return
	end
	-- The tab beside a new one can have a different margin before the next
	-- layout change; keep the one on show right.
	applyReserve(tab, layout.reserve)
	state.up.bcAlpha, state.down.bcAlpha = alpha, alpha
	local y, scrollH, areaH = tab:getYScroll(), tab:getScrollHeight(), tab:getScrollAreaHeight()
	state.up.disabled = ScrollNav.atTop(y) and #tab.chatTextLines >= #tab.chatMessages
	state.down.disabled = ScrollNav.atBottom(y, scrollH, areaH)
end

function Scroll.attach(chat)
	if state.chat == chat then
		return
	end
	state.chat = chat
	state.up = JumpButton:new("up")
	state.down = JumpButton:new("down")
	for _, button in ipairs({ state.up, state.down }) do
		button:initialise()
		button:instantiate()
		button:setVisible(false)
		chat:addChild(button)
	end
	local prerender = chat.prerender
	chat.prerender = function(self)
		prerender(self)
		tick(self)
	end
end

return Scroll
