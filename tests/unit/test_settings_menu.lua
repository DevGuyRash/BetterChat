-- The gear menu's BetterChat part as plain data. The rows are the ones the
-- owner's brief lists, in its order; each submenu's choices are the Options
-- page's, in its order (Settings.register), so a choice's position is the
-- value the page stores. Expected ticks and changes are worked out by hand
-- from the values given to the fake reader below.
-- The themes name the game's fonts when they load.
UIFont = UIFont or { Small = 1, Medium = 2, Code = 3, Large = 4 }
local Settings = require("BetterChat/UI/Settings")

local values = {
	layout = 4,
	theme = 2,
	scrollBar = true,
	jumpButtons = 3,
	keptLines = 1,
	afterSend = 2,
	tabsFollow = false,
	tabsShown = { true, false, true, true, true, true, true, false },
	toastMentions = true,
	mentionSound = false,
}
local function get(id, index)
	if index then
		return values[id][index]
	end
	return values[id]
end

local menu = Settings.menu(get)

local function labels(entries)
	local out = {}
	for i, e in ipairs(entries) do
		out[i] = e.label
	end
	return table.concat(out, ";")
end

local function tickedLabels(entries)
	local out = {}
	for _, e in ipairs(entries) do
		if e.checked then
			out[#out + 1] = e.label
		end
	end
	return table.concat(out, ";")
end

local function change(e)
	local c = e.change
	return c.id .. ":" .. tostring(c.index) .. ":" .. tostring(c.value)
end

assert(labels(menu) == "Input layout;Stream tabs;Theme;Scroll;After sending;Mentions", labels(menu))

-- Input layout: Stream tabs (4) is current; picking Segmented stores 1.
local layout = menu[1].children
assert(labels(layout) == "Segmented;Stream chip;Classic;Stream tabs", labels(layout))
assert(tickedLabels(layout) == "Stream tabs")
assert(change(layout[1]) == "layout:nil:1" and change(layout[4]) == "layout:nil:4")

-- Stream tabs: the layout is Stream tabs (4), so "Use stream tabs" is ticked;
-- follow is off, so its row turns it on; the Say tab (2) and the Admin tab (8)
-- are hidden, so their rows show them, the others hide theirs.
local tabs = menu[2].children
assert(
	labels(tabs)
		== "Use stream tabs;Follow the stream;Everything tab;Say tab;Shout tab;Whisper tab;Faction tab;Safehouse tab;All tab;Admin tab",
	labels(tabs)
)
assert(
	tickedLabels(tabs) == "Use stream tabs;Everything tab;Shout tab;Whisper tab;Faction tab;Safehouse tab;All tab",
	tickedLabels(tabs)
)
assert(change(tabs[1]) == "layout:nil:4" and change(tabs[2]) == "tabsFollow:nil:true")
assert(change(tabs[3]) == "tabsShown:1:false" and change(tabs[4]) == "tabsShown:2:true")
assert(change(tabs[10]) == "tabsShown:8:true")

-- On another layout "Use stream tabs" is not ticked and still turns it on.
values.layout = 1
local useTabs = Settings.menu(get)[2].children[1]
assert(not useTabs.checked and change(useTabs) == "layout:nil:4")
values.layout = 4

-- Theme: the second theme, Midnight.
local theme = menu[3].children
assert(labels(theme) == "Vanilla;Midnight;Terminal;Campfire;High contrast", labels(theme))
assert(tickedLabels(theme) == "Midnight" and change(theme[5]) == "theme:nil:5")

-- Scroll: the bar is on (its row turns it off), jump buttons Bottom only (3),
-- 50 lines kept (1).
local scroll = menu[4].children
assert(labels(scroll) == "Show a scroll bar;Jump buttons;Lines kept", labels(scroll))
assert(scroll[1].checked and change(scroll[1]) == "scrollBar:nil:false")
local jump = scroll[2].children
assert(labels(jump) == "Off;At both ends of the scroll bar;Bottom only;Top only;Beside the chat tabs", labels(jump))
assert(tickedLabels(jump) == "Bottom only" and change(jump[2]) == "jumpButtons:nil:2")
local kept = scroll[3].children
assert(labels(kept) == "50 (game default);100;200;500", labels(kept))
assert(tickedLabels(kept) == "50 (game default)" and change(kept[4]) == "keptLines:nil:4")

-- After sending: keep the chat open (2).
local after = menu[5].children
assert(labels(after) == "Close the chat;Keep the chat open for another message", labels(after))
assert(tickedLabels(after) == "Keep the chat open for another message" and change(after[1]) == "afterSend:nil:1")

-- Mentions: pop-ups on (row turns them off), sound off (row turns it on).
local mentions = menu[6].children
assert(labels(mentions) == "Pop up mentions while the chat is faded;Play a sound for mentions", labels(mentions))
assert(change(mentions[1]) == "toastMentions:nil:false" and change(mentions[2]) == "mentionSound:nil:true")
assert(tickedLabels(mentions) == "Pop up mentions while the chat is faded")

-- Nothing for the relay options or the mention words.
local function ids(entries, out)
	for _, e in ipairs(entries) do
		if e.change then
			out[e.change.id] = true
		end
		if e.children then
			ids(e.children, out)
		end
	end
	return out
end
local seen = ids(menu, {})
assert(not seen.relayStreams2 and not seen.relayNotifyOnly and not seen.relayReply and not seen.mentionWords)

-- An option the reader does not know ticks nothing.
local unknown = Settings.menu(function()
	return nil
end)
assert(tickedLabels(unknown[1].children) == "" and not unknown[4].children[1].checked)
