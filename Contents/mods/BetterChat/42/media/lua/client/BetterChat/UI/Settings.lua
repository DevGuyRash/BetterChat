-- BetterChat's page under Options > Mods. Only non-secret preferences live
-- here: the game writes these values to ModOptions.ini in plain text, which
-- every mod can read, so relay credentials never appear on this page (they
-- are entered in the companion), and nothing here grants the relay anything.
local Theme = require("BetterChat/UI/Theme")
local ScrollNav = require("BetterChat/UI/ScrollNav")
local History = require("BetterChat/UI/History")

local Settings = {}

local ID = "BetterChat"
local RELEASES_URL = "https://github.com/DevGuyRash/BetterChat/releases"
local GUIDE_URL = "https://github.com/DevGuyRash/BetterChat/blob/main/docs/companion.md"

local LAYOUTS = { "segmented", "chip", "classic", "tabs" }

-- The tabs the stream-tabs layout can show, in the engine's stream order (the
-- order Tab cycles), by the engine's stream ids; "all" is the Everything tab.
local TAB_CHOICES = {
	{ id = "all", label = "Everything" },
	{ id = "say", label = "Say" },
	{ id = "yell", label = "Shout" },
	{ id = "whisper", label = "Whisper" },
	{ id = "faction", label = "Faction" },
	{ id = "safehouse", label = "Safehouse" },
	{ id = "general", label = "All" },
	{ id = "admin", label = "Admin" },
}

-- The bridge's own record of what this build has verified in a real game.
local BuildEvidence = require("BetterChat/Bridge/BuildEvidence")

-- Streams the player can allow to relay, in the bridge's wire names. Faction
-- and safehouse need a stable group identity the game has not been shown to
-- provide, so they are not offered here yet.
local RELAY_STREAMS = {
	{ id = "whisper", label = "Whispers to and from me" },
	{ id = "general", label = "All (server-wide)" },
	{ id = "say", label = "Say" },
	{ id = "shout", label = "Shout" },
	{ id = "admin", label = "Admin" },
}

local options = nil
local listeners = {}

local function notify()
	for i = 1, #listeners do
		listeners[i](Settings)
	end
end

function Settings.onChange(fn)
	listeners[#listeners + 1] = fn
end

local function value(id)
	local opt = options and options:getOption(id)
	if not opt then
		return nil
	end
	return opt:getValue()
end

function Settings.theme()
	return Theme.order[value("theme") or 1] or "vanilla"
end

function Settings.layout()
	return LAYOUTS[value("layout") or 1] or "segmented"
end

-- Where the jump-to-oldest and jump-to-newest buttons go (ScrollNav.MODES).
function Settings.jumpButtons()
	return ScrollNav.MODES[value("jumpButtons") or 1] or "off"
end

-- How many chat lines each tab keeps (History.SIZES).
function Settings.keptLines()
	return History.SIZES[value("keptLines") or 1] or History.SIZES[1]
end

-- Whether Enter keeps the chat open for another message (Shift+Enter does
-- the other one of the two).
function Settings.keepOpenAfterSend()
	return value("afterSend") == 2
end

-- Whether changing the stream on the Everything tab also moves to that
-- stream's tab (stream tabs layout).
function Settings.tabsFollow()
	return value("tabsFollow") == true
end

-- Which tabs the stream-tabs layout shows: stream id (or "all") to true or false.
function Settings.tabsShown()
	local opt = options and options:getOption("tabsShown")
	local shown = {}
	for i, choice in ipairs(TAB_CHOICES) do
		shown[choice.id] = not opt or opt:getValue(i) ~= false
	end
	return shown
end

function Settings.flag(id)
	return value(id) == true
end

-- ModOptions.ini is plain text any mod can write, so the work done on it is
-- bounded: at most this many characters are read and this many words kept.
local MENTION_TEXT_MAX = 512
local MENTION_WORDS_MAX = 32

-- Extra words that count as mentions, split on commas, trimmed, lowercased.
function Settings.mentionWords()
	local raw = value("mentionWords")
	if type(raw) ~= "string" then
		return {}
	end
	raw = string.sub(raw, 1, MENTION_TEXT_MAX)
	local words = {}
	for part in string.gmatch(raw, "[^,]+") do
		local w = string.lower((string.gsub(string.gsub(part, "^%s+", ""), "%s+$", "")))
		if w ~= "" then
			words[#words + 1] = w
			if #words >= MENTION_WORDS_MAX then
				break
			end
		end
	end
	return words
end

-- The player's side of the relay permission, as the bridge's selection
-- records. The companion's own grant still has the final say: the effective
-- permission is the intersection, so this can only narrow what it allows.
function Settings.relaySelections()
	local opt = options and options:getOption("relayStreams2")
	local selections = {}
	if not opt then
		return selections
	end
	local mode = Settings.flag("relayNotifyOnly") and "notice" or "body"
	local speak = Settings.flag("relayReply")
	for i, stream in ipairs(RELAY_STREAMS) do
		if opt:getValue(i) then
			selections[#selections + 1] = { "select", stream.id, "", mode, speak }
		end
	end
	return selections
end

-- Opens a page in the Steam overlay when it is available, otherwise in the
-- system browser. Named so it cannot shadow the game's own openUrl global.
local function openLink(url)
	if isSteamOverlayEnabled and isSteamOverlayEnabled() then
		activateSteamOverlayToWebPage(url)
	else
		openUrl(url)
	end
end

function Settings.register()
	if options then
		return options
	end
	options = PZAPI.ModOptions:create(ID, "BetterChat")

	options:addTitle("Look")
	local theme = options:addComboBox("theme", "Theme", "How the chat window, menus and composer look.")
	for i, id in ipairs(Theme.order) do
		theme:addItem(Theme.themes[id].name, i == 1)
	end

	options:addTitle("Chat window")
	options:addTickBox(
		"scrollBar",
		"Show a scroll bar",
		false,
		"A themed scroll bar at the right of the chat text: drag the thumb or click the track to page. Vanilla hides it. The jump button placements below that sit at the bar's ends show it too."
	)
	local jump = options:addComboBox(
		"jumpButtons",
		"Jump to top/bottom buttons",
		"Two small arrow buttons that scroll the chat to its oldest or newest line. At both ends of the scroll bar, Bottom only and Top only put them in the bar's column and show the bar. Beside the chat tabs puts them in the tab bar; with a single tab there is no tab bar, so they go to the top of the text, and if the tabs fill the bar they are not shown.\nPage Up and Page Down scroll a page, and with Ctrl jump to the oldest or newest line, while you are typing in the chat, with or without the buttons."
	)
	jump:addItem("Off", true)
	jump:addItem("At both ends of the scroll bar")
	jump:addItem("Bottom only")
	jump:addItem("Top only")
	jump:addItem("Beside the chat tabs")
	local kept = options:addComboBox(
		"keptLines",
		"Chat lines kept per tab",
		"How far back you can scroll in each chat tab. 50 is the game's own limit; 500 is the most offered (a choice: the game's chat text panel shows no more). A tab lays out only its newest lines until you scroll up to its top, so reading new messages costs what it always did; scrolling back through many lines on a busy server costs more, and a jump to the top lays out all of them at once. This also limits how many messages the chat holds for a timestamp, tag or font change to redraw: vanilla holds every message since you joined, this holds at most the size chosen here, even at 50."
	)
	for i, n in ipairs(History.SIZES) do
		kept:addItem(n == History.SIZES[1] and (n .. " (game default)") or tostring(n), i == 1)
	end

	options:addTitle("Composer")
	local layout = options:addComboBox(
		"layout",
		"Input layout",
		"Segmented: separate boxes for stream, whisper recipient and message.\nStream chip: a stream picker beside one message box.\nClassic: the original single line.\nStream tabs: a tab for Everything and one for each stream you can use, above the chat text. The tab you pick is where you send, so there is no stream box, except on Everything."
	)
	layout:addItem("Segmented", true)
	layout:addItem("Stream chip")
	layout:addItem("Classic")
	layout:addItem("Stream tabs")
	options:addTickBox(
		"tabsFollow",
		"Stream tabs follow the stream",
		true,
		"Stream tabs layout: when you change the stream while on the Everything tab, also go to that stream's tab, so switching the stream also switches the tab. Off, Everything stays put (on a stream tab, the tab always follows the stream)."
	)
	-- A new id and position-based ticks, like the relay streams below.
	local tabs = options:addMultipleTickBox(
		"tabsShown",
		"Tabs to show",
		"Stream tabs layout: which tabs get a place in the strip. Untick all but one for a single chat. A stream you cannot use has no tab. Everything also shows while the stream you are sending to has no tab, so a destination is never swapped for another one."
	)
	for _, choice in ipairs(TAB_CHOICES) do
		tabs:addTickBox(choice.label, true)
	end
	local after = options:addComboBox(
		"afterSend",
		"After sending",
		"Close the chat: Enter sends and returns you to the game at once.\nKeep it open: Enter sends and leaves you typing the next message.\nHold Shift while pressing Enter to do the other one."
	)
	after:addItem("Close the chat", true)
	after:addItem("Keep the chat open for another message")

	options:addTitle("Notifications")
	options:addTickBox("toastMentions", "Pop up mentions while the chat is faded", true)
	options:addTickBox("mentionSound", "Play a sound for mentions", true)
	options:addTextEntry(
		"mentionWords",
		"Also mention me for",
		"",
		"Comma-separated words that highlight a message, besides your username and character name."
	)

	options:addTitle("Relay to Discord, Slack or Telegram")
	options:addDescription(
		"The relay needs the free BetterChat companion running on this computer. It is off until you turn it on there, it asks before relaying anything on each server, and your tokens stay in the companion, never in the game."
	)
	if not BuildEvidence.connectionIdentity then
		options:addDescription(
			"This version keeps relaying from the game switched off until it has been verified in a real game. You can set up the companion and send test messages; chat will start relaying in a later update."
		)
	end
	options:addButton("getCompanion", "Get the companion", "Opens the BetterChat release page.", function()
		openLink(RELEASES_URL)
	end)
	-- A new id: the game restores these ticks by position, and an older build
	-- listed different streams, so old saved ticks must not land on new rows.
	local relay = options:addMultipleTickBox(
		"relayStreams2",
		"Streams I allow to relay",
		"What may leave the game. The companion must also allow it, and it asks before relaying on each server. Whispers relay other players' words; follow your server's rules."
	)
	for _, stream in ipairs(RELAY_STREAMS) do
		relay:addTickBox(stream.label, false)
	end
	options:addTickBox(
		"relayNotifyOnly",
		"Notify only, without message text",
		false,
		"Sends 'new whisper from X' instead of the message itself."
	)
	options:addTickBox(
		"relayReply",
		"Let me reply from my phone",
		false,
		"Replies you send in Discord, Slack or Telegram go back as chat in these streams."
	)
	options:addButton(
		"guide",
		"Setup guide",
		"Opens the companion setup guide with links to Discord, Slack and Telegram's own instructions.",
		function()
			openLink(GUIDE_URL)
		end
	)

	function options:apply()
		Theme.select(Settings.theme())
		notify()
	end

	return options
end

-- Load saved values (the game only loads them when its Options screen
-- opens) and apply them.
function Settings.load()
	Settings.register()
	PZAPI.ModOptions:load()
	options:apply()
end

return Settings
