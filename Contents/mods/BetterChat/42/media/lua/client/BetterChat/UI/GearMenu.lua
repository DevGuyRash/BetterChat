-- BetterChat's part of the chat's gear menu, below vanilla's own items: the
-- settings a player changes most, as submenus that tick the current choice
-- the way vanilla's own submenus do. A pick changes the same ModOptions value
-- the Options page shows (Settings.set); the whole page is one click away.
local Settings = require("BetterChat/UI/Settings")

local GearMenu = {}

local function add(menu, entries)
	for _, entry in ipairs(entries) do
		if entry.children then
			local option = menu:addOption(entry.label)
			local sub = menu:getNew(menu)
			menu:addSubMenu(option, sub)
			add(sub, entry.children)
		else
			local option = menu:addOption(entry.label, entry.change, Settings.set)
			if entry.checked then
				menu:setOptionChecked(option, true)
			end
		end
	end
end

-- Open the game's Options screen at its Mods page, where BetterChat's page
-- is, the way the pause menu's own Options item opens it. The game lays every
-- mod's page out on that one page, so BetterChat's is found by scrolling.
function GearMenu.openOptions()
	local screen = MainScreen and MainScreen.instance
	local main = screen and screen.mainOptions
	if not main then
		return
	end
	-- The pause menu's toggle would only drop a build or item placement in
	-- progress, so that is left alone and the player told why.
	if getCell() and getCell():getDrag(0) then
		if getPlayer() then
			getPlayer():setHaloNote("BetterChat: finish placing first, then open the settings")
		end
		return
	end
	if ISChat.instance then
		ISChat.instance:unfocus()
	end
	local joypad = JoypadState.getMainMenuJoypad()
	if not screen:isVisible() then
		-- The steps the game's Main Menu key takes to show the pause screen
		-- (ToggleEscapeMenu). That function also checks the key and its
		-- modifiers are held, so it is not called with a key code here.
		ISUIHandler.setVisibleAllUI(false)
		screen:setVisible(true)
		getSoundManager():playUISound("UIPauseMenuEnter")
		screen:addToUIManager()
		setGameSpeed(0)
		setShowPausedMessage(false)
		JoypadState.saveAllFocus()
		if joypad then
			joypad.inMainMenu = true
			joypad.focus = screen
		end
		screen:onEnterFromGame()
	end
	-- As the pause menu's Options item shows it, with the controller's focus.
	main:toUI()
	main:setVisible(true, joypad)
	main.tabs:activateView(getText("UI_mainscreen_mods"))
	-- As the pause menu does after opening any of its screens.
	if screen.bottomPanel then
		screen.bottomPanel:setVisible(false)
	end
end

-- Add BetterChat's part to the open gear menu. `onConversations` opens the
-- whisper conversations window.
function GearMenu.extend(menu, onConversations)
	-- A grey row that cannot be picked heads the part.
	local header = menu:addOption("BetterChat")
	header.isDisabled = true
	add(menu, Settings.menu())
	menu:addOption("Whisper conversations", nil, onConversations)
	menu:addOption("All BetterChat settings...", nil, GearMenu.openOptions)
end

return GearMenu
