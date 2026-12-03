-- The stream-tabs decisions. Every expected value is worked out by hand from
-- the rules in the brief (the owner's words: a tab per stream, Everything
-- keeps today's view, unavailable streams have no tab, the player can keep
-- just one chat) and from the game's chat type names (ChatType enum values).
local T = require("BetterChat/Tabs")

local function ids(list)
	local out = {}
	for i, tab in ipairs(list) do
		out[i] = tab.id
	end
	return table.concat(out, ",")
end

-- Which stream a line belongs to: the enum's names, "shout" being the Shout stream the game
-- sends with /yell. Anything else (radio, server, no chat, not a string) belongs to no stream.
assert(T.streamOf("say") == "say" and T.streamOf("shout") == "yell" and T.streamOf("whisper") == "whisper")
assert(T.streamOf("faction") == "faction" and T.streamOf("safehouse") == "safehouse")
assert(T.streamOf("general") == "general" and T.streamOf("admin") == "admin")
for _, raw in ipairs({ "radio", "server", "notDefined", "yell", "Say", "" }) do
	assert(T.streamOf(raw) == nil, raw)
end
assert(T.streamOf(nil) == nil and T.streamOf(42) == nil and T.streamOf({}) == nil)

-- Everything shows every line, even one with no stream; a stream tab only its own.
assert(T.shows("all", "radio") and T.shows("all", nil) and T.shows("all", "say"))
assert(T.shows("say", "say") and T.shows("yell", "shout") and not T.shows("say", "shout"))
assert(not T.shows("say", nil) and not T.shows("say", "radio"), "an unknown line is in no stream tab")

-- The strip, in the engine's order. Faction, safehouse and admin are unavailable here.
local streams = {
	{ id = "say", label = "Say", available = true },
	{ id = "yell", label = "Shout", available = true },
	{ id = "whisper", label = "Whisper", available = true },
	{ id = "faction", label = "Faction", available = false },
	{ id = "safehouse", label = "Safehouse", available = false },
	{ id = "general", label = "All", available = true },
	{ id = "admin", label = "Admin", available = false },
}
local all = T.list(streams, nil, "say")
assert(ids(all) == "all,say,yell,whisper,general", ids(all))
assert(all[1].label == "Everything" and all[3].label == "Shout")
-- The player turns tabs off: just one chat, Whisper, with Everything and the rest off.
local only = { all = false, say = false, yell = false, general = false }
assert(ids(T.list(streams, only, "whisper")) == "whisper")
-- Sending to Say, which has no tab now: Everything stays so the destination is reachable.
assert(ids(T.list(streams, only, "say")) == "all,whisper")
-- A stream that became unavailable while it was the destination: the same.
assert(ids(T.list(streams, { all = false }, "faction")) == "all,say,yell,whisper,general")
-- Never empty, even with nothing available and everything off.
local none = { { id = "say", label = "Say", available = false } }
assert(ids(T.list(none, { all = false, say = false }, "say")) == "all")
assert(ids(T.list({}, nil, nil)) == "all")

-- The active tab follows the stream. On a stream tab it always does (to Everything when the
-- new stream has no tab); on Everything only when asked to.
assert(T.after("all", "whisper", false, all) == "all")
assert(T.after("all", "whisper", true, all) == "whisper")
assert(T.after("all", "faction", true, all) == "all", "no tab to follow to")
assert(T.after("say", "whisper", false, all) == "whisper")
assert(T.after("say", "faction", false, all) == "all")
assert(T.after("whisper", "whisper", false, all) == "whisper")

-- A tab that went away gives way to the current stream's tab, else the first; one that is there stays.
local small = T.list(streams, { all = false }, "say")
assert(ids(small) == "say,yell,whisper,general")
assert(T.reconcile("all", small, "yell") == "yell")
assert(T.reconcile("all", small, "faction") == "say")
assert(T.reconcile("whisper", small, "say") == "whisper")

-- Unseen lines. A line the shown view shows is seen: Everything shows every line, a stream tab its own.
local u = T.unread()
T.note(u, 0, "say", false, "all")
T.note(u, 0, "say", true, "say")
local n = T.unseen(u, 0, "all")
assert(n == 0 and T.unseen(u, 0, "say") == 0)
-- While Shout is shown: a Say line is unseen in Say and Everything, a whisper that mentions you likewise.
T.note(u, 0, "say", false, "yell")
T.note(u, 0, "whisper", true, "yell")
local allN, allMention = T.unseen(u, 0, "all")
local sayN, sayMention = T.unseen(u, 0, "say")
local whN, whMention = T.unseen(u, 0, "whisper")
assert(allN == 2 and allMention == true, "Everything counts both and has the mention")
assert(sayN == 1 and not sayMention and whN == 1 and whMention)
-- A line in no stream is unseen only in Everything.
T.note(u, 0, nil, false, "yell")
assert(T.unseen(u, 0, "all") == 3 and T.unseen(u, 0, "yell") == 0)
-- Another vanilla tab is counted apart; a hidden chat (nil) sees nothing.
T.note(u, 1, "admin", false, nil)
assert(T.unseen(u, 1, "admin") == 1 and T.unseen(u, 1, "all") == 1 and T.unseen(u, 0, "admin") == 0)
-- Opening Say takes its one line off Everything's three; Everything still has the mention until it is empty.
T.seen(u, 0, "say")
assert(T.unseen(u, 0, "say") == 0 and T.unseen(u, 0, "all") == 2)
assert(select(2, T.unseen(u, 0, "all")) == true)
T.seen(u, 0, "whisper")
assert(T.unseen(u, 0, "all") == 1 and select(2, T.unseen(u, 0, "all")) == false, "no mention left")
-- Opening Everything clears the tab; the other vanilla tab keeps its count.
T.seen(u, 0, "all")
assert(T.unseen(u, 0, "all") == 0 and T.unseen(u, 1, "all") == 1)
-- A count stops at 99.
for _ = 1, 120 do
	T.note(u, 0, "say", false, "yell")
end
assert(T.unseen(u, 0, "say") == 99 and T.unseen(u, 0, "all") == 99)
-- Slots are bounded: the 65th (tab, stream) pair is not tracked rather than growing without limit.
local many = T.unread()
for tab = 1, 70 do
	T.note(many, tab, "say", false, nil)
end
assert(many.count == 64, many.count)
-- Everything is the sum of the streams: one whisper with a mention and 120 Say lines (Say's count stops at 99)
-- keep Everything's count and mention after Say is opened.
local sum = T.unread()
T.note(sum, 0, "whisper", true, "yell")
for _ = 1, 120 do
	T.note(sum, 0, "say", false, "yell")
end
assert(T.unseen(sum, 0, "all") == 99, "shown as at most 99")
T.seen(sum, 0, "say")
local left, leftMention = T.unseen(sum, 0, "all")
assert(left == 1 and leftMention == true, "the whisper's dot and mention survive opening Say")
T.seen(sum, 0, "whisper")
assert(T.unseen(sum, 0, "all") == 0)

-- The strip's places, hand-worked. Three tabs 60, 40 and 50 wide with 2 between: they fit in 200.
local place, shifted = T.place({ 60, 40, 50 }, 200, 2, 1)
assert(not shifted and place[1].x == 0 and place[2].x == 62 and place[3].x == 104 and place[3].w == 50)
-- In 110 px the widest shrink to a common width: 3 * 35 + 2 * 2 = 109 (36 would need 112).
place, shifted = T.place({ 60, 40, 50 }, 110, 2, 1)
assert(not shifted and place[1].w == 35 and place[2].w == 35 and place[3].w == 35)
assert(place[1].x == 0 and place[2].x == 37 and place[3].x == 74)
-- A tab already narrower than the common width keeps its own: 2 * 43 + 20 + 4 = 110.
place = T.place({ 60, 20, 60 }, 110, 2, 1)
assert(place[2].w == 20 and place[1].w == 43 and place[3].w == 43 and place[3].x == 67)
-- Where even 34 px each do not fit (3 * 34 + 4 = 106 in 80): the strip shifts to show the active tab.
place, shifted = T.place({ 60, 60, 60 }, 80, 2, 3)
assert(shifted and place[3].w == 34 and place[1].x == -26 and place[3].x == 46 and place[3].x + place[3].w == 80)
place = T.place({ 60, 60, 60 }, 80, 2, 1)
assert(place[1].x == 0 and place[2].x == 36)
assert(#T.place({}, 80, 2, 1) == 0)

-- Whisper partners: people who whispered you, newest last, at most 16.
local p = T.partners()
T.heardFrom(p, "Bob", 100, false)
T.heardFrom(p, "Carol", 90, false)
T.heardFrom(p, "Bob", 120, true)
assert(#p.list == 2 and p.list[2].name == "Bob" and p.list[2].at == 120 and p.list[2].unseen == false)
assert(p.list[1].name == "Carol" and p.list[1].unseen == true)
T.heardAll(p, "Carol")
assert(p.list[1].unseen == false)
for i = 1, 20 do
	T.heardFrom(p, "P" .. i, 200 + i, false)
end
assert(#p.list == 16 and p.list[1].name == "P5" and p.list[16].name == "P20")

-- One list of the people to offer: you whispered Alice (50) and Bob (80, a reply waiting), Bob
-- whispered you at 100, Carol at 90 (seen). Newest first; a name is one row.
local q = T.partners()
T.heardFrom(q, "Bob", 100, false)
T.heardFrom(q, "Carol", 90, true)
local rows = T.conversations({
	{ partner = "Alice", at = 50, unread = 0 },
	{ partner = "Bob", at = 80, unread = 0 },
}, q)
assert(#rows == 3)
assert(rows[1].unread == 1 and rows[2].unread == 0, "an unseen reply counts as one")
assert(rows[1].partner == "Bob" and rows[1].at == 100 and rows[1].unseen == true)
assert(rows[2].partner == "Carol" and rows[2].unseen == false and rows[3].partner == "Alice")
-- A name with the same time as another sorts by name, so the order never flickers.
local tie = T.conversations({ { partner = "Zed", at = 5 }, { partner = "Amy", at = 5 } }, T.partners())
assert(tie[1].partner == "Amy" and tie[2].partner == "Zed")

-- Chips in 200 px: five names, 50 px each, 2 apart, a 20 px "more" chip. Three fit with the more chip
-- (3 * 50 + 2 * 2 = 154; a fourth would need 228).
local five = {}
for i = 1, 5 do
	five[i] = { partner = "N" .. i }
end
local widths = { 50, 50, 50, 50, 50 }
local placed, more = T.chips(five, widths, 200, 2, 20, nil)
assert(#placed == 3 and placed[1] == 1 and placed[3] == 3 and more)
-- The current recipient is always shown: N5 takes the last place, the third chip makes way
-- (N5 + more + two chips = 50 + 2 + 20 + 2 * 52 = 176; with three it would be 228).
placed, more = T.chips(five, widths, 200, 2, 20, "N5")
assert(#placed == 3 and placed[1] == 1 and placed[2] == 2 and placed[3] == 5 and more)
-- A recipient that is already shown changes nothing.
placed = T.chips(five, widths, 200, 2, 20, "N2")
assert(#placed == 3 and placed[3] == 3)
-- Everything fits: no "more".
placed, more = T.chips({ five[1], five[2] }, { 50, 50 }, 200, 2, 20, nil)
assert(#placed == 2 and not more)
assert(#T.chips({}, {}, 200, 2, 20, nil) == 0)
