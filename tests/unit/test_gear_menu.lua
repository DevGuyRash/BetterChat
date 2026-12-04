-- "All BetterChat settings..." opens the pause screen and its Options without
-- the Main Menu key: the game's ToggleEscapeMenu only acts when that key (and
-- any modifier bound with it) is held, so calling it fails this test. Options
-- is shown with the main menu's controller, as the pause menu's own Options
-- item shows it (OptionScreens/MainScreen.lua). The stand-ins record calls.
UIFont = UIFont or { Small = 1, Medium = 2, Code = 3, Large = 4 }

local calls = {}
local function call(name)
	calls[#calls + 1] = name
end

function ToggleEscapeMenu()
	error("ToggleEscapeMenu needs the Main Menu key held")
end
function getCore()
	return {
		getKey = function()
			return 1
		end,
	}
end
KeybindId = { MAIN_MENU = "MAIN_MENU" }
function getText(key)
	return key == "UI_mainscreen_mods" and "MODS" or key
end
function getCell()
	return {
		getDrag = function()
			return nil
		end,
	}
end
function getSoundManager()
	return {
		playUISound = function(_, sound)
			call("sound " .. sound)
		end,
	}
end
function setGameSpeed(n)
	call("speed " .. n)
end
function setShowPausedMessage(b)
	call("pausedMessage " .. tostring(b))
end
ISUIHandler = {
	setVisibleAllUI = function(b)
		call("allUI " .. tostring(b))
	end,
}
local joypad = { id = "pad" }
JoypadState = {
	getMainMenuJoypad = function()
		return joypad
	end,
	saveAllFocus = function()
		call("saveFocus")
	end,
}
ISChat = {
	instance = {
		unfocus = function()
			call("unfocus")
		end,
	},
}

local shownWith
local main = {
	visible = false,
	toUI = function()
		call("toUI")
	end,
	setVisible = function(self, v, pad)
		self.visible, shownWith = v, pad
		call("options " .. tostring(v))
	end,
	tabs = {
		activateView = function(_, name)
			call("tab " .. name)
		end,
	},
}
local screen = {
	visible = false,
	mainOptions = main,
	bottomPanel = {
		setVisible = function(_, v)
			call("bottomPanel " .. tostring(v))
		end,
	},
	isVisible = function(self)
		return self.visible
	end,
	setVisible = function(self, v)
		self.visible = v
		call("screen " .. tostring(v))
	end,
	addToUIManager = function()
		call("addToUI")
	end,
	onEnterFromGame = function()
		call("enter")
	end,
}
MainScreen = { instance = screen }

local GearMenu = require("BetterChat/UI/GearMenu")
GearMenu.openOptions()

local expected = table.concat({
	"unfocus",
	"allUI false",
	"screen true",
	"sound UIPauseMenuEnter",
	"addToUI",
	"speed 0",
	"pausedMessage false",
	"saveFocus",
	"enter",
	"toUI",
	"options true",
	"tab MODS",
	"bottomPanel false",
}, ";")
assert(table.concat(calls, ";") == expected, table.concat(calls, ";"))
assert(screen.visible and main.visible)
assert(shownWith == joypad, "Options shown without the main menu's controller")
assert(joypad.inMainMenu == true and joypad.focus == screen, "the controller is not in the pause menu")

-- With the pause screen already up, only Options is shown.
calls = {}
GearMenu.openOptions()
assert(table.concat(calls, ";") == "unfocus;toUI;options true;tab MODS;bottomPanel false", table.concat(calls, ";"))
