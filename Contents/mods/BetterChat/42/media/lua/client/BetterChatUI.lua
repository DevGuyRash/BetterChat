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
local History = require("BetterChat/UI/History")
local Scroll = require("BetterChat/UI/Scroll")
local StreamTabs = require("BetterChat/UI/StreamTabs")
local Port = require("BetterChat/UI/Port")
local GearMenu = require("BetterChat/UI/GearMenu")
local Press = require("BetterChat/UI/Press")

local UI = { attachedTo = nil, cursor = 0 }
BetterChatUI = UI

-- The options page must exist before the Options screen is first built.
Settings.register()

-- The segmented and stream-tabs layouts keep the message box free of the
-- stream prefix (the tabs layout names its stream with the tab, or the chip on
-- Everything); the stream-chip layout keeps the classic single line (the chip
-- shows and picks its stream), so a whisper there is still typed as /w "Name"
-- text.
-- The engine refuses a change while a classic slash command is half typed;
-- the composer only follows once the engine has switched, the player is told
-- why, and the change is retried on the next focus.
-- The strip follows the composer's actual layout, not the requested one, so a
-- refused change (below) never leaves the two disagreeing.
local function applyTabs()
	StreamTabs.configure(Composer.layout() == "tabs", Settings.tabsFollow(), Settings.tabsShown(), Settings.tabsOrder())
end

local function applyLayout()
	local mode = Settings.layout()
	local engineMode = (mode == "segmented" or mode == "tabs") and "segmented" or "classic"
	if BetterChat.setInputMode(engineMode) then
		Composer.setMode(mode)
		UI.pendingLayout = nil
	else
		if UI.pendingLayout ~= mode and getPlayer() then
			getPlayer():setHaloNote("BetterChat: finish or clear the command to change the layout")
		end
		UI.pendingLayout = mode
	end
	applyTabs()
end

-- Whether Enter keeps the chat open after a send, asked by the send path.
BetterChat.keepOpen = function()
	return Settings.keepOpenAfterSend()
end

-- Whether the composer shows the slow-mode countdown itself, asked by the send path.
BetterChat.ownsSlowMode = function()
	return Composer.ownsSlowMode()
end

local function applySettings()
	BetterChat.setMentionWords(Settings.mentionWords())
	if UI.attachedTo then
		applyLayout()
		History.setKept(UI.attachedTo, Settings.keptLines())
		Scroll.configure(Settings.jumpButtons(), Settings.flag("scrollBar"))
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
	-- Before the composer, which sizes the text panel from where the strip leaves it.
	StreamTabs.attach(chat, {
		onPicked = function()
			Composer.focusNext()
		end,
		setChipHidden = Composer.setChipHidden,
		onMore = Conversations.toggle,
		saveOrder = Settings.setTabsOrder,
		saveShown = Settings.setTabsShown,
		isFaded = function()
			return UI.chatIsFaded()
		end,
	})
	-- Tab and Shift+Tab stay among the tabs on a stream tab, in the strip's order.
	Port.setCycleFilter(StreamTabs.cycles, StreamTabs.ring)
	BetterChat.cycles = StreamTabs.cycles
	BetterChat.cycleRing = StreamTabs.ring
	-- An Enter in the same batch of keys as a Tab waits for a frame (see StreamTabs).
	BetterChat.destinationUnseen = StreamTabs.destinationUnseen
	Conversations.source = StreamTabs.conversations
	-- Start as the engine is (classic) and let applyLayout move both together,
	-- so the widgets never claim a layout the engine refused.
	Composer.attach(chat, "classic")
	-- Registered after vanilla's own handler, so it runs after the line exists.
	-- History first: its wrappers sit inside Mentions', which re-marks lines
	-- after the history has been cut to its window.
	History.setDecorator(Mentions.decorate)
	Mentions.afterRemark = History.recapture
	History.install()
	Mentions.install()
	Scroll.attach(chat)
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

-- Mention toasts while the chat is not being read. Only messages the engine
-- classified count; an unclassified line never toasts. Whisper toasts wait
-- until the engine can classify incoming whispers.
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
-- The stream tabs count a line as unseen while the chat is faded, by the same test.
UI.chatIsFaded = chatIsFaded

-- Mention pop-ups are rate-limited: a short name or a common mention word
-- must not turn busy chat into a stream of pop-ups and sounds.
local MENTION_GAP_MS = 8000
local lastMentionAt = -MENTION_GAP_MS

-- Streams whose classification the engine has confirmed; an unclassified line
-- (which today includes whispers) never pops up, so a private line cannot
-- surface in a mention toast.
local TOAST_STREAMS = { say = true, shout = true, general = true }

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
		local now = getTimestampMs()
		if
			fromOther
			and m.mention
			and TOAST_STREAMS[m.classification]
			and Settings.flag("toastMentions")
			and now - lastMentionAt >= MENTION_GAP_MS
		then
			lastMentionAt = now
			Toast.show({
				kind = "mention",
				stream = m.classification,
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
	end
end

-- Add BetterChat's settings and the whisper conversations to the chat's gear menu.
local function extendGearMenu()
	local original = ISChat.onGearButtonClick
	ISChat.onGearButtonClick = function(self)
		original(self)
		-- ISContextMenu.get would clear the menu vanilla just built; take the
		-- open one as it is.
		local menu = getPlayerContextMenu(0)
		if menu and menu.addOption then
			GearMenu.extend(menu, Conversations.toggle)
			Press.openedMenu(menu)
		end
	end
end

Events.OnAddMessage.Add(onMessage)
Events.OnGameStart.Add(attach)
Events.OnChatWindowInit.Add(attach)
Events.OnDisconnect.Add(function()
	UI.attachedTo = nil
	UI.cursor = 0
	UI.pendingLayout = nil
	Composer.closePopups()
	StreamTabs.reset()
	Conversations.hide()
	Toast.clear()
	Bind.reset()
end)
extendGearMenu()
attach()

return UI
