-- BetterChat's page under Options > Mods. Only non-secret preferences live
-- here: the game writes these values to ModOptions.ini in plain text, which
-- every mod can read, so relay credentials never appear on this page (they
-- are entered in the companion), and nothing here grants the relay anything.
local Theme = require("BetterChat/UI/Theme")

local Settings = {}

local ID = "BetterChat"
local RELEASES_URL = "https://github.com/DevGuyRash/BetterChat/releases"
local GUIDE_URL = "https://github.com/DevGuyRash/BetterChat/blob/main/docs/companion.md"

local LAYOUTS = { "segmented", "chip", "classic" }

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

function Settings.flag(id)
	return value(id) == true
end

-- Extra words that count as mentions, split on commas, trimmed, lowercased.
function Settings.mentionWords()
	local raw = value("mentionWords") or ""
	local words = {}
	for part in string.gmatch(raw, "[^,]+") do
		local w = string.lower((string.gsub(string.gsub(part, "^%s+", ""), "%s+$", "")))
		if w ~= "" then
			words[#words + 1] = w
		end
	end
	return words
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

	options:addTitle("Composer")
	local layout = options:addComboBox(
		"layout",
		"Input layout",
		"Segmented: separate boxes for stream, whisper recipient and message.\nStream chip: a stream picker beside one message box.\nClassic: the original single line."
	)
	layout:addItem("Segmented", true)
	layout:addItem("Stream chip")
	layout:addItem("Classic")

	options:addTitle("Notifications")
	options:addTickBox("toastWhispers", "Pop up whispers while the chat is faded", true)
	options:addTickBox("toastMentions", "Pop up mentions while the chat is faded", true)
	options:addTickBox("mentionSound", "Play a sound for whispers and mentions", true)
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
	options:addButton("getCompanion", "Get the companion", "Opens the BetterChat release page.", function()
		openLink(RELEASES_URL)
	end)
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
