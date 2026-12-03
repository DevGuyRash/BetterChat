-- Only the game-facing leaves reached by this workload. Missing methods fail.
local function noop() end
local function yes()
	return true
end
local function no()
	return false
end
local function event()
	local callbacks = {}
	return {
		Add = function(f)
			callbacks[#callbacks + 1] = f
		end,
		Remove = function(f)
			for i, fn in ipairs(callbacks) do
				if fn == f then
					table.remove(callbacks, i)
					return
				end
			end
		end,
		fire = function(...)
			for _, f in ipairs(callbacks) do
				f(...)
			end
		end,
	}
end
Events = {}
for _, name in ipairs({
	"OnGameStart",
	"OnDisconnect",
	"OnScoreboardUpdate",
	"OnAddMessage",
	"SwitchChatStream",
	"OnChatWindowInit",
	"OnTabAdded",
	"OnTabRemoved",
	"OnTick",
	"OnTickEvenPaused",
}) do
	Events[name] = event()
end

Keyboard = { KEY_LEFT = 203, KEY_RIGHT = 205, KEY_LSHIFT = 42, KEY_RSHIFT = 54, KEY_TAB = 15, KEY_ESCAPE = 1, KEY_RETURN = 28, KEY_NUMPADENTER = 156 }
Keyboard.KEY_A = 30
isMouseButtonDown = no
Keyboard.isKeyDown = no

NOW = 100000
getTimestampMs = function()
	return NOW
end
local tm = {
	getFontHeight = function()
		return 14
	end,
	MeasureStringX = function(_, _, s)
		return #s * 7
	end,
}
getTextManager = function()
	return tm
end
UIFont = { Small = 1, Medium = 2, Code = 3 }
local options = { addTitle = noop, addTickBox = noop, addTextEntry = noop, addDescription = noop, addButton = noop }
function options:addComboBox()
	return { addItem = noop }
end
function options:addMultipleTickBox()
	return { addTickBox = noop }
end
function options:getOption()
	return nil
end
PZAPI = { ModOptions = {
	create = function()
		return options
	end,
	load = noop,
} }

local panel = {}
function panel:derive(name)
	local c = {}
	c.Type = name
	c.__index = c
	return setmetatable(c, { __index = self })
end
function panel:new(x, y, w, h)
	return setmetatable({ x = x, y = y, width = w, height = h, visible = true, children = {} }, self)
end
function panel:instantiate()
	if self.createChildren then
		self:createChildren()
	end
end
function panel:addChild(child)
	self.children[#self.children + 1] = child
end
function panel:removeChild(child)
	for i, c in ipairs(self.children) do
		if c == child then
			table.remove(self.children, i)
			return
		end
	end
end
for _, property in ipairs({ "X", "Y", "Width", "Height", "Visible" }) do
	local key = property:lower()
	panel["get" .. property] = function(self)
		return self[key]
	end
	panel["set" .. property] = function(self, v)
		self[key] = v
	end
end
panel.getIsVisible = panel.getVisible
for _, name in ipairs({
	"initialise",
	"setHasFrame",
	"setAnchorTop",
	"setAnchorBottom",
	"bringToTop",
	"setPlaceholderText",
	"setUIName",
	"setTextRGBA",
	"drawRect",
	"drawRectBorder",
	"setStencilRect",
	"clearStencilRect",
	"drawText",
	"drawTextRight",
	"setAlwaysOnTop",
	"addToUIManager",
	"removeFromUIManager",
	"setCursorPos",
	"prerender",
	"render",
	"onOtherKey",
}) do
	panel[name] = noop
end
panel.isMouseOver = no
panel.getMouseX = function()
	return 0
end
panel.getMouseY = panel.getMouseX
-- A box reports focus when it was focused (or the workload set focusedFlag on it).
panel.focus = function(self)
	self.focusedFlag = true
end
panel.unfocus = function(self)
	self.focusedFlag = false
end
panel.isFocused = function(self)
	return self.focusedFlag == true
end
ISPanel = panel:derive()
ISCollapsableWindow = panel:derive()
ISTextEntryBox = panel:derive()
function ISTextEntryBox:new(text, x, y, w, h)
	local box = panel.new(self, x, y, w, h)
	box.text = text
	return box
end
function ISTextEntryBox:getInternalText()
	return self.text
end
function ISTextEntryBox:getCursorPos()
	return #self.text
end
function ISTextEntryBox:setText(text)
	self.text = text
end

local streams = {}
for i, s in ipairs({
	{ "say", "s" },
	{ "yell", "y" },
	{ "whisper", "w" },
	{ "faction", "f" },
	{ "safehouse", "sh" },
	{ "general" },
	{ "admin", "a" },
}) do
	streams[i] = {
		name = s[1],
		command = "/" .. (s[1] == "general" and "all" or s[1]) .. " ",
		shortCommand = s[2] and "/" .. s[2] .. " ",
		tabID = i == 7 and 2 or 1,
	}
end
local player = {
	getUsername = function()
		return "Local_Account"
	end,
	getFullName = function()
		return "Alice Brown"
	end,
	isDead = no,
}
getPlayer = function()
	return player
end
local serverOptions = {
	getInteger = function()
		return 200
	end,
}
getServerOptions = function()
	return serverOptions
end
isClient, checkPlayerCanUseChat = yes, yes
processSayMessage, processShoutMessage, proceedPM, proceedFactionMessage, processSafehouseMessage, processGeneralMessage, processAdminChatMessage =
	noop, noop, noop, noop, noop, noop, noop
scoreboardUpdate = noop
local nearby = {
	size = function(self)
		return #self
	end,
	get = function(self, i)
		return self[i + 1]
	end,
}
getOnlinePlayers = function()
	return nearby
end
ISChat = {
	allChatStreams = streams,
	defaultTabStream = { streams[1], streams[7] },
	onSwitchStream = noop,
	focused = true,
	onGearButtonClick = noop,
}
CHAT = ISPanel:new(10, 300, 480, 240)
CHAT.textEntry = ISTextEntryBox:new("", 2, 212, 476, 24)
-- The chat's own entry has the keyboard (the scroll keys are polled only while it or the name box does).
CHAT.textEntry.focusedFlag = true
-- The vanilla buttons: Close hides the window and leaves the entry focused (ISChat:close),
-- the lock flips ISChat.focused without unfocusing (ISChat:pin). They hold the functions.
CHAT.closeButton = ISPanel:new(0, 0, 20, 20)
CHAT.closeButton.onclick = function(target)
	target.visible = false
end
CHAT.lockButton = ISPanel:new(0, 0, 20, 20)
CHAT.lockButton.onclick = function()
	ISChat.focused = false
end
CHAT.backgroundColor = {}
CHAT.currentTabID = 1
CHAT.isMuted = no
CHAT.fade = {
	fraction = function()
		return 1
	end,
}
CHAT.calcAlpha = function()
	return 1
end
CHAT.chatText = { tabID = 0 }
CHAT.tabs = { CHAT.chatText }
ISChat.instance = CHAT
-- Represent the rows vanilla just delivered, omitting its own rendering cost.
ISChat.addLineInChat = function(message)
	local tab = CHAT.chatText
	tab.chatMessages[1] = message
	tab.chatTextLines[#tab.chatTextLines] = message:getText() .. " <LINE> "
end
CHAT.chatText.chatMessages = {}
CHAT.chatText.chatTextLines = {}
CHAT.chatText.getScrollHeight = function()
	return 600
end
CHAT.chatText.getHeight = function()
	return 200
end
-- The composer keeps a lone text panel above the row (reads its top, sets its height).
CHAT.chatText.getY = function()
	return 30
end
CHAT.chatText.setHeight = noop
CHAT.chatText.setY = noop
CHAT.titleBarHeight = function()
	return 16
end
CHAT.inset, CHAT.minimumHeight = 2, 90
-- What the chat's scroll code reads from a text panel: the game's own margins
-- (ISRichTextPanel:new), geometry and scroll state, the reader at the newest line.
CHAT.chatText.marginLeft, CHAT.chatText.marginRight = 20, 10
CHAT.chatText.marginTop, CHAT.chatText.marginBottom = 2, 0
CHAT.chatText.width, CHAT.chatText.maxLines = 476, 500
CHAT.chatText.getWidth = function()
	return 476
end
CHAT.chatText.getScrollAreaHeight = function()
	return 200
end
CHAT.chatText.getYScroll = function()
	return -400
end
CHAT.chatText.setYScroll = noop
CHAT.chatText.getAbsoluteX = function()
	return 12
end
CHAT.chatText.getAbsoluteY = function()
	return 60
end
CHAT.getAbsoluteX = function()
	return 10
end
CHAT.getAbsoluteY = function()
	return 300
end
CHAT.tabCnt = 1
ISChat.minControlOpaque, ISChat.maxGeneralOpaque = 0.5, 1
Keyboard.KEY_PRIOR, Keyboard.KEY_NEXT, Keyboard.KEY_LCONTROL, Keyboard.KEY_RCONTROL = 201, 209, 29, 157
CHAT.chatText.paginate = noop
Events.OnAddMessage.Add(ISChat.addLineInChat)
