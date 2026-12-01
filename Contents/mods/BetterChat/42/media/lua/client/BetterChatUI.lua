-- BetterChat's user interface: settings page, theme, chat skin, segmented
-- composer, toasts and the whisper conversations window, attached to the
-- vanilla chat window once it exists (or at once if it already does).
require("Chat/ISChat")
require("BetterChatClient")
local Settings = require("BetterChat/UI/Settings")
local Bind = require("BetterChat/UI/Bind")
local Composer = require("BetterChat/UI/Composer")
local ChatSkin = require("BetterChat/UI/ChatSkin")
local Toast = require("BetterChat/UI/Toast")
local Conversations = require("BetterChat/UI/Conversations")

local UI = { attachedTo = nil, cursor = 0 }
BetterChatUI = UI

-- The options page must exist before the Options screen is first built.
Settings.register()

local function applyLayout()
	local mode = Settings.layout()
	if BetterChat.setInputMode then
		BetterChat.setInputMode(mode == "classic" and "classic" or "segmented")
	end
	Composer.setMode(mode)
end

local function attach()
	local chat = ISChat.instance
	if not chat or not chat.textEntry or UI.attachedTo == chat then
		return
	end
	UI.attachedTo = chat
	Bind.install()
	Settings.load()
	ChatSkin.attach(chat)
	Composer.attach(chat, Settings.layout())
	applyLayout()
end

Settings.onChange(function()
	if UI.attachedTo then
		applyLayout()
	end
end)

-- Toasts for incoming whispers while the chat is not being read. Only
-- messages the engine classified count; an unclassified line never toasts.
local function chatIsFaded()
	local chat = ISChat.instance
	if not chat or not chat:getIsVisible() then
		return true
	end
	if ISChat.focused then
		return false
	end
	return chat.fade and chat.fade:fraction() <= 0.05
end

local function onMessage()
	local rows = BetterChat.messages(UI.cursor)
	if #rows == 0 then
		return
	end
	UI.cursor = rows[#rows].id
	if not chatIsFaded() then
		return
	end
	local me = getPlayer() and getPlayer():getUsername()
	for _, m in ipairs(rows) do
		if m.classification == "whisper" and m.author and m.author ~= me and Settings.flag("toastWhispers") then
			local author = m.author
			Toast.show({
				kind = "whisper",
				stream = "whisper",
				title = 'Whisper from "' .. author .. '"',
				body = m.message,
				onClick = function()
					BetterChat.setComposition({ stream = "whisper", recipient = author, message = "" })
					if ISChat.instance then
						ISChat.instance:focus()
					end
				end,
			})
			if Settings.flag("mentionSound") then
				getSoundManager():playUISound("UIActivateButton")
			end
		end
	end
end

-- Add a "Whispers" entry to the chat's gear menu.
local function extendGearMenu()
	local original = ISChat.onGearButtonClick
	ISChat.onGearButtonClick = function(self)
		original(self)
		-- ISContextMenu.get would clear the menu vanilla just built; take the
		-- open one as it is.
		local menu = getPlayerContextMenu(0)
		if menu and menu.addOption then
			menu:addOption("Whisper conversations", nil, Conversations.toggle)
		end
	end
end

Events.OnAddMessage.Add(onMessage)
Events.OnGameStart.Add(attach)
Events.OnChatWindowInit.Add(attach)
Events.OnDisconnect.Add(function()
	UI.attachedTo = nil
	UI.cursor = 0
	Toast.clear()
	Bind.reset()
end)
extendGearMenu()
attach()

return UI
