-- BetterChat's page under Options > Mods. Only non-secret preferences live
-- here: the game writes these values to ModOptions.ini in plain text, which
-- every mod can read, so relay credentials never appear on this page (they
-- are entered in the companion).
local Theme = require "BetterChat/UI/Theme"

local Settings = {}

local ID = "BetterChat"
local RELEASES_URL = "https://github.com/DevGuyRash/BetterChat/releases"
local GUIDE_URL = "https://github.com/DevGuyRash/BetterChat/blob/main/docs/companion.md"

local LAYOUTS = { "segmented", "chip", "classic" }
local RELAY_STREAMS = { "whisper", "general", "say", "shout", "faction", "safehouse", "admin" }

local options = nil
local listeners = {}

local function notify()
    for i = 1, #listeners do listeners[i](Settings) end
end

function Settings.onChange(fn)
    listeners[#listeners + 1] = fn
end

local function value(id)
    local opt = options and options:getOption(id)
    if not opt then return nil end
    return opt:getValue()
end

function Settings.theme()
    local i = value("theme") or 1
    return Theme.order[i] or "vanilla"
end

function Settings.layout()
    local i = value("layout") or 1
    return LAYOUTS[i] or "segmented"
end

function Settings.flag(id)
    return value(id) == true
end

-- Extra words that count as mentions, split on commas, trimmed, lowercased.
function Settings.mentionWords()
    local raw = value("mentionWords") or ""
    local words = {}
    for part in string.gmatch(raw, "[^,]+") do
        local w = string.lower(string.gsub(string.gsub(part, "^%s+", ""), "%s+$", ""))
        if w ~= "" then words[#words + 1] = w end
    end
    return words
end

-- Streams the player asked to relay. The companion's own grant still has
-- the final say; this can only narrow it.
function Settings.relayStreams()
    local opt = options and options:getOption("relayStreams")
    local chosen = {}
    if not opt then return chosen end
    for i, stream in ipairs(RELAY_STREAMS) do
        if opt:getValue(i) then chosen[#chosen + 1] = stream end
    end
    return chosen
end

local function openUrl(url)
    if isSteamOverlayEnabled and isSteamOverlayEnabled() then
        activateSteamOverlayToWebPage(url)
    else
        openURl(url)
    end
end

function Settings.register()
    if options then return options end
    options = PZAPI.ModOptions:create(ID, "BetterChat")

    options:addTitle("Look")
    local theme = options:addComboBox("theme", "Theme", "How the chat window, menus and composer look.")
    for i, id in ipairs(Theme.order) do
        theme:addItem(Theme.themes[id].name, i == 1)
    end

    options:addTitle("Composer")
    local layout = options:addComboBox("layout", "Input layout",
        "Segmented: separate boxes for stream, whisper recipient and message.\nStream chip: a stream picker beside one message box.\nClassic: the original single line.")
    layout:addItem("Segmented", true)
    layout:addItem("Stream chip")
    layout:addItem("Classic")
    options:addTickBox("keepDrafts", "Keep unsent text when the chat closes", true,
        "Closing the chat keeps what you typed, per stream, instead of clearing it.")
    options:addTickBox("confirmGeneral", "Confirm before sending to everyone", false,
        "Asks once before a message goes to the whole server right after you were in a private stream.")

    options:addTitle("Notifications")
    options:addTickBox("toastWhispers", "Pop up whispers while the chat is faded", true)
    options:addTickBox("toastMentions", "Pop up mentions while the chat is faded", true)
    options:addTickBox("mentionSound", "Play a sound for whispers and mentions", true)
    options:addTextEntry("mentionWords", "Also mention me for", "",
        "Comma-separated words that highlight a message, besides your username and character name.")

    options:addTitle("Relay to Discord, Slack or Telegram")
    options:addDescription("The relay needs the free BetterChat companion running on this computer. It is off until you turn it on there, and your tokens stay in the companion, never in the game.")
    options:addButton("getCompanion", "Get the companion", "Opens the BetterChat release page.", function() openUrl(RELEASES_URL) end)
    options:addButton("guide", "Setup guide", "Opens the companion setup guide with links to Discord, Slack and Telegram's own instructions.", function() openUrl(GUIDE_URL) end)
    local relay = options:addMultipleTickBox("relayStreams", "Streams I allow to relay",
        "What may leave the game. The companion also asks before relaying on each server. Private streams relay other players' words; follow your server's rules.")
    relay:addTickBox("Whispers to and from me", false)
    relay:addTickBox("All (server-wide)", false)
    relay:addTickBox("Say", false)
    relay:addTickBox("Shout", false)
    relay:addTickBox("Faction", false)
    relay:addTickBox("Safehouse", false)
    relay:addTickBox("Admin", false)
    options:addTickBox("relayNotifyOnly", "Notify only, without message text", false,
        "Sends 'new whisper from X' instead of the message itself.")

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
