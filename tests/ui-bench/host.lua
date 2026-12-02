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
}) do
	Events[name] = event()
end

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
function panel:derive()
	local c = {}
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
	"drawText",
	"drawTextRight",
	"setAlwaysOnTop",
	"addToUIManager",
	"removeFromUIManager",
	"setCursorPos",
	"prerender",
	"render",
	"focus",
	"unfocus",
	"onOtherKey",
}) do
	panel[name] = noop
end
panel.isMouseOver = no
panel.isFocused = no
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
CHAT.chatText.paginate = noop
Events.OnAddMessage.Add(ISChat.addLineInChat)
