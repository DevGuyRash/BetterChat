-- BetterChat's page under Options > Mods. Only non-secret preferences live
-- here: the game writes these values to ModOptions.ini in plain text, which
-- every mod can read, so relay credentials never appear on this page (they
-- are entered in the companion), and nothing here grants the relay anything.
local Theme = require("BetterChat/UI/Theme")
local ScrollNav = require("BetterChat/UI/ScrollNav")
local History = require("BetterChat/UI/History")
local Tabs = require("BetterChat/Tabs")

local Settings = {}

local ID = "BetterChat"
local RELEASES_URL = "https://github.com/DevGuyRash/BetterChat/releases"
local GUIDE_URL = "https://github.com/DevGuyRash/BetterChat/blob/main/docs/companion.md"

local LAYOUTS = { "segmented", "chip", "classic", "tabs" }

-- The names of each list's choices, shared by the Options page and the gear
-- menu so the two always offer the same thing under the same name.
local LAYOUT_NAMES = { "Segmented", "Stream chip", "Classic", "Stream tabs" }
local JUMP_NAMES = { "Off", "At both ends of the scroll bar", "Bottom only", "Top only", "Beside the chat tabs" }
local AFTER_SEND_NAMES = { "Close the chat", "Keep the chat open for another message" }

local function themeNames()
	local names = {}
	for i, id in ipairs(Theme.order) do
		names[i] = Theme.themes[id].name
	end
	return names
end

local function keptNames()
	local names = {}
	for i, n in ipairs(History.SIZES) do
		names[i] = i == 1 and (n .. " (game default)") or tostring(n)
	end
	return names
end

local function addItems(combo, names)
	for i, name in ipairs(names) do
		combo:addItem(name, i == 1)
	end
end

-- The tabs the stream-tabs layout can show, by the engine's stream ids; "all"
-- is the Everything tab. The game restores these ticks by position, so this
-- list keeps its order; the strip's order is the "tabsOrder" setting.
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

-- An option's value (one tick's, with an index, for a list of ticks).
local function value(id, index)
	local opt = options and options:getOption(id)
	if not opt then
		return nil
	end
	return opt:getValue(index)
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

-- The stream-tabs layout's order, left to right: every tab id once.
function Settings.tabsOrder()
	return Tabs.parseOrder(value("tabsOrder"))
end

-- Changes made from the chat itself (the strip's right-click menu) are saved
-- at once, as the Options screen saves its own, and applied like them. The
-- game keeps the saved lines of mods that are not loaded without their line
-- endings and writes them back joined into one; they are ended first, so a
-- save from here never damages them.
local function saveAndApply()
	local other = PZAPI.ModOptions.OtherOptions or {}
	for i = 1, #other do
		if type(other[i]) == "string" and not string.find(other[i], "\n$") then
			other[i] = other[i] .. "\r\n"
		end
	end
	PZAPI.ModOptions:save()
	options:apply()
end

function Settings.setTabsOrder(order)
	local opt = options and options:getOption("tabsOrder")
	if opt then
		opt:setValue(Tabs.orderText(order))
		saveAndApply()
	end
end

-- Show or hide tabs: `shown` maps a tab id to true or false; others are kept.
function Settings.setTabsShown(shown)
	local opt = options and options:getOption("tabsShown")
	if not opt then
		return
	end
	for i, choice in ipairs(TAB_CHOICES) do
		if shown[choice.id] ~= nil then
			opt:setValue(i, shown[choice.id] == true)
		end
	end
	saveAndApply()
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
	addItems(theme, themeNames())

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
	addItems(jump, JUMP_NAMES)
	local kept = options:addComboBox(
		"keptLines",
		"Chat lines kept per tab",
		"How far back you can scroll in each chat tab. 50 is the game's own limit; 500 is the most offered (a choice: the game's chat text panel shows no more). A tab lays out only its newest lines until you scroll up to its top, so reading new messages costs what it always did; scrolling back through many lines on a busy server costs more, and a jump to the top lays out all of them at once. This also limits how many messages the chat holds for a timestamp, tag or font change to redraw: vanilla holds every message since you joined, this holds at most the size chosen here, even at 50."
	)
	addItems(kept, keptNames())

	options:addTitle("Composer")
	local layout = options:addComboBox(
		"layout",
		"Input layout",
		"Segmented: separate boxes for stream, whisper recipient and message.\nStream chip: a stream picker beside one message box.\nClassic: the original single line.\nStream tabs: a tab for Everything and one for each stream you can use, above the chat text. The tab you pick is where you send, so there is no stream box, except on Everything."
	)
	addItems(layout, LAYOUT_NAMES)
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
	options:addTextEntry(
		"tabsOrder",
		"Tab order",
		Tabs.orderText(Tabs.ORDER),
		"Stream tabs layout: the tabs from left to right, separated by commas, from these names: Everything, All, Say, Shout, Whisper, Faction, Safehouse, Admin. All is the server-wide stream; Everything is the tab with every line. It is also the order Tab and Shift+Tab move through the streams (they pass over Everything, which is not a stream). Right-click a tab in the chat to move it left or right, or to hide it. Names left out go at the end in this order; names it does not know are dropped."
	)
	local after = options:addComboBox(
		"afterSend",
		"After sending",
		"Close the chat: Enter sends and returns you to the game at once.\nKeep it open: Enter sends and leaves you typing the next message.\nHold Shift while pressing Enter to do the other one."
	)
	addItems(after, AFTER_SEND_NAMES)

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
		-- The order is kept as the list it means, so stray text (a "|" is the file's
		-- field separator) never reads back differently after a restart.
		local order = self:getOption("tabsOrder")
		local canonical = Tabs.orderText(Settings.tabsOrder())
		if order and order:getValue() ~= canonical then
			order:setValue(canonical)
		end
		Theme.select(Settings.theme())
		notify()
	end

	return options
end

-- One submenu entry per choice of a list, the current one ticked.
local function choices(label, id, names, get)
	local current = get(id)
	local items = {}
	for i, name in ipairs(names) do
		items[i] = { label = name, checked = current == i, change = { id = id, value = i } }
	end
	return { label = label, children = items }
end

-- A tick that turns an option (or one tick of a list) on or off.
local function toggle(label, id, get, index)
	local on = get(id, index) == true
	return { label = label, checked = on, change = { id = id, index = index, value = not on } }
end

-- BetterChat's part of the chat's gear menu, as plain data: each entry has a
-- label and either children (a submenu) or the change a click makes to the
-- options ({ id, index for one tick of a list, value }), and `checked` marks
-- the current choice. `get(id, index)` reads an option's value and defaults to
-- the options themselves. The relay options and mention words stay on the
-- Options page only.
function Settings.menu(get)
	get = get or value
	-- The tab rows only matter in the Stream tabs layout, so the submenu
	-- starts with the way to turn that layout on.
	local tabs = {
		{ label = "Use stream tabs", checked = get("layout") == 4, change = { id = "layout", value = 4 } },
		toggle("Follow the stream", "tabsFollow", get),
	}
	for i, choice in ipairs(TAB_CHOICES) do
		tabs[#tabs + 1] = toggle(choice.label .. " tab", "tabsShown", get, i)
	end
	return {
		choices("Input layout", "layout", LAYOUT_NAMES, get),
		{ label = "Stream tabs", children = tabs },
		choices("Theme", "theme", themeNames(), get),
		{
			label = "Scroll",
			children = {
				toggle("Show a scroll bar", "scrollBar", get),
				choices("Jump buttons", "jumpButtons", JUMP_NAMES, get),
				choices("Lines kept", "keptLines", keptNames(), get),
			},
		},
		choices("After sending", "afterSend", AFTER_SEND_NAMES, get),
		{
			label = "Mentions",
			children = {
				toggle("Pop up mentions while the chat is faded", "toastMentions", get),
				toggle("Play a sound for mentions", "mentionSound", get),
			},
		},
	}
end

-- One option's ModOptions.ini line, in the format vanilla's save writes and
-- its load reads (PZAPI/ModOptions.lua). An empty text entry, which vanilla's
-- load leaves as nil, is written empty, not as the word "nil".
function Settings.record(id, opt)
	local data = opt.type .. "|" .. ID .. "|" .. id .. "|"
	if opt.type == "multipletickbox" then
		for _, v in ipairs(opt.values) do
			data = data .. tostring(v.value) .. " "
		end
		return data
	elseif opt.type == "combobox" then
		return data .. tostring(opt.selected)
	elseif opt.type == "textentry" and opt.value == nil then
		return data
	end
	return data .. tostring(opt.value)
end

-- The file's lines with BetterChat's own records put in: a line naming one of
-- `records`' ids is replaced by that record (a later duplicate, which the
-- game's load would read last, is dropped), records the file lacks go at the
-- end, and every other line is kept exactly as it was.
function Settings.merge(lines, records)
	local byId = {}
	for _, r in ipairs(records) do
		byId[r.id] = r.line
	end
	local out, written = {}, {}
	for _, line in ipairs(lines) do
		local id = string.match(line, "^[^|]*|" .. ID .. "|([^|]*)|")
		if id and byId[id] then
			if not written[id] then
				out[#out + 1] = byId[id]
				written[id] = true
			end
		else
			out[#out + 1] = line
		end
	end
	for _, r in ipairs(records) do
		if not written[r.id] then
			out[#out + 1] = r.line
		end
	end
	return out
end

local FILE = "ModOptions.ini"

local function readLines()
	local file = getFileReader(FILE, true)
	if not file then
		return nil
	end
	local lines = {}
	while true do
		local line = file:readLine()
		if line == nil then
			break
		end
		lines[#lines + 1] = line
	end
	file:close()
	return lines
end

-- Save BetterChat's values into ModOptions.ini without touching any other
-- line: the game's own save rewrites every mod's lines from what it last
-- loaded, which can cut another mod's text at a "|" or drop a line written
-- since. Nothing is written unless the file could be read first. Returns
-- whether the values were saved.
local function save()
	local ok, lines = pcall(readLines)
	if not ok or not lines then
		return false
	end
	local records = {}
	for _, opt in ipairs(options.data) do
		if opt.id and opt.getValue and opt.type ~= "button" then
			records[#records + 1] = { id = opt.id, line = Settings.record(opt.id, opt) }
		end
	end
	local file = getFileWriter(FILE, true, false)
	if not file then
		return false
	end
	for _, line in ipairs(Settings.merge(lines, records)) do
		file:write(line .. "\r\n")
	end
	file:close()
	return true
end

-- Make one change from the gear menu to the same ModOptions value the Options
-- page shows, apply it at once the way the page does, and save it to the
-- game's ModOptions.ini so it survives a restart. If the file cannot be
-- written the change still applies, and the player is told it is for this
-- session only.
function Settings.set(change)
	local opt = options and options:getOption(change.id)
	if not opt then
		return false
	end
	if change.index then
		opt:setValue(change.index, change.value)
	else
		opt:setValue(change.value)
	end
	options:apply()
	if not save() and getPlayer() then
		getPlayer():setHaloNote("BetterChat: could not save settings; this change is for this session only")
	end
	return true
end

-- Load saved values (the game only loads them when its Options screen
-- opens) and apply them.
function Settings.load()
	Settings.register()
	PZAPI.ModOptions:load()
	options:apply()
end

return Settings
