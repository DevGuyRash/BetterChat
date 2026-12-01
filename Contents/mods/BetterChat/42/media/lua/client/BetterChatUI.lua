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
local Mentions = require("BetterChat/UI/Mentions")

local UI = { attachedTo = nil, cursor = 0 }
BetterChatUI = UI

-- The options page must exist before the Options screen is first built.
Settings.register()

-- The engine refuses a layout change while a classic slash command is half
-- typed; the composer only follows once the engine has switched, and the
-- change is retried on the next focus.
local function applyLayout()
	local mode = Settings.layout()
	local engineMode = mode == "classic" and "classic" or "segmented"
	if BetterChat.setInputMode(engineMode) then
		Composer.setMode(mode)
		UI.pendingLayout = nil
	else
		UI.pendingLayout = mode
	end
end

local function applySettings()
	BetterChat.setMentionWords(Settings.mentionWords())
	if UI.attachedTo then
		applyLayout()
	end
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
	applySettings()
	local focus = chat.focus
	chat.focus = function(self)
		focus(self)
		if UI.pendingLayout then
			applyLayout()
		end
	end
end

Settings.onChange(applySettings)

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
		local fromOther = m.author and m.author ~= "" and m.author ~= me
		if fromOther and m.mention and m.classification ~= "whisper" and Settings.flag("toastMentions") then
			Toast.show({
				kind = "mention",
				stream = m.classification ~= "unknown" and m.classification or "general",
				title = '"' .. m.author .. '" mentioned you',
				body = m.message,
				onClick = function()
					if ISChat.instance then
						ISChat.instance:focus()
					end
				end,
			})
			if Settings.flag("mentionSound") then
				getSoundManager():playUISound("UIActivateButton")
			end
		end
		if m.classification == "whisper" and fromOther and Settings.flag("toastWhispers") then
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
Mentions.install()
attach()

return UI
