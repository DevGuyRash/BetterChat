local R = require("BetterChat/Roster")
local B = require("BetterChat/Engine")

-- Word-start matching: the fragment starts the name or a word after a
-- non-alphanumeric byte; prefix matches always rank before word matches.
assert(R.startsWord("luca zat", "zat") and R.startsWord("luca zat", "luca"))
assert(not R.startsWord("luca zat", "uca") and not R.startsWord("luca zat", "at"))
assert(R.startsWord("lab [50%] friend", "50") and R.startsWord("lab [50%] friend", "friend"))
assert(not R.startsWord("anything", ""))
local loose = R.search({ nearby = { ["Luca Zat"] = 5, Zatara = 1, ["Zed Zat"] = 9, Zorro = 9 } }, "zat", "recent", nil, true)
local looseNames = {}
for i, row in ipairs(loose) do
	looseNames[i] = row.name .. (row.loose and "*" or "")
end
assert(table.concat(looseNames, ",") == "Zatara,Zed Zat*,Luca Zat*", table.concat(looseNames, ","))
assert(#R.search({ nearby = { ["Luca Zat"] = 5 } }, "zat", "recent") == 0)

-- The last whisper partner: newest accepted outgoing or classified incoming
-- line, only while confirmed online; an offline newest partner is not skipped.
local sent = {
	{ recipient = "Old", at = 10, outcome = "handed-to-game" },
	{ recipient = "Rejected", at = 99, outcome = "slow-mode" },
	{ recipient = "Mid", at = 20, outcome = "handed-to-game" },
}
local heard = {
	{ author = "Caller", at = 30, classification = "whisper" },
	{ author = "Chatty", at = 40, classification = "unknown" },
}
assert(R.lastPartner(sent, heard, { Caller = true, Mid = true }) == "Caller")
assert(R.lastPartner(sent, heard, { Mid = true, Old = true }) == nil)
assert(R.lastPartner(sent, nil, { Mid = true }) == "Mid")
assert(R.lastPartner(sent, heard, {}) == nil and R.lastPartner(nil, nil, { A = true }) == nil)

-- The engine: becoming a whisper pre-fills only an empty recipient.
B.resetSession()
local nowValue = 77
B.bindSend(
	{ { name = "say" }, { name = "whisper", command = "/w " } },
	function()
		return { limit = 100 }
	end,
	function(_, wire)
		return wire:match('^"([^"]+)"') or wire:match("^(%S+)")
	end,
	function()
		return nowValue
	end
)
B.refreshRoster = function() end
B.snapshot("nearby", { ["Lab [50%] Friend"] = 1, Zed = 1 })
assert(B.selectStream("whisper") and B.composition().recipient == "")
assert(B.setComposition({ stream = "whisper", recipient = "Lab [50%] Friend", message = "hi" }))
assert(B.send())
assert(B.setComposition({ stream = "say", recipient = "", message = "" }))
assert(B.selectStream("whisper") and B.composition().recipient == "Lab [50%] Friend")
assert(B.setComposition({ stream = "say", recipient = "Zed", message = "" }))
assert(B.selectStream("whisper") and B.composition().recipient == "Zed")
B.snapshot("nearby", { Zed = 2 })
assert(B.setComposition({ stream = "say", recipient = "", message = "" }))
assert(B.selectStream("whisper") and B.composition().recipient == "")

-- Suggestions: prefix first, then word start, then nothing; they never move Tab.
B.snapshot("scoreboard", { ["Luca Zat"] = 3, Blueberry = 3 })
local name, isLoose = B.suggest("zat")
assert(name == "Luca Zat" and isLoose == true)
name, isLoose = B.suggest("blue")
assert(name == "Blueberry" and isLoose == false)
assert(B.suggest("bluez") == nil and B.suggest("") == nil)
assert(B.cycle("blue", 0) == "Blueberry")

-- The roster version moves only when the set of names does.
local before = B.rosterVersion()
B.snapshot("scoreboard", { ["Luca Zat"] = 9, Blueberry = 9 })
assert(B.rosterVersion() == before)
B.snapshot("scoreboard", { Blueberry = 9 })
assert(B.rosterVersion() == before + 1)
assert(B.suggest("zat") == nil)

-- A partner seen only in a scoreboard reply counts as online while the reply is
-- fresh (45 s) and not after: no pre-fill from a stale roster.
B.snapshot("nearby", {})
B.snapshot("scoreboard", { ["Lab [50%] Friend"] = nowValue })
assert(B.setComposition({ stream = "say", recipient = "", message = "" }))
assert(B.selectStream("whisper") and B.composition().recipient == "Lab [50%] Friend")
nowValue = nowValue + 44000
assert(B.setComposition({ stream = "say", recipient = "", message = "" }))
assert(B.selectStream("whisper") and B.composition().recipient == "Lab [50%] Friend")
nowValue = nowValue + 2000
assert(B.setComposition({ stream = "say", recipient = "", message = "" }))
assert(B.selectStream("whisper") and B.composition().recipient == "")

-- Tab keeps its place when the roster changes elsewhere, and restarts when the
-- name it stands on is gone.
B.snapshot("nearby", { Bobby = 1, Bobbie = 1, Bobcat = 1 })
local first = B.cycle("Bob", 1)
local second = B.cycle("Bob", 1)
assert(first ~= second)
B.snapshot("nearby", { Bobby = 2, Bobbie = 2, Bobcat = 2, Zed = 2 })
local third = B.cycle("Bob", 1)
assert(third ~= first and third ~= second)
B.snapshot("nearby", { Bobby = 3, Bobbie = 3, Bobcat = 3 })
local rest = { Bobby = true, Bobbie = true, Bobcat = true }
rest[first], rest[second], rest[third] = nil, nil, nil
local left = 0
for _ in pairs(rest) do
	left = left + 1
end
assert(left == 0, "the three candidates came out in turn")
B.snapshot("nearby", { Bobby = 4 })
assert(B.cycle("Bob", 1) == "Bobby")

-- Suggesting never disturbs the Tab cycle's place.
B.snapshot("nearby", { Bobby = 5, Bobbie = 5, Bobcat = 5, Zed = 5 })
local one = B.cycle("Bob", 1)
assert(B.suggest("Z") == "Zed" and B.suggest("Bobb") ~= nil and B.suggest("qq") == nil)
local two = B.cycle("Bob", 1)
assert(one ~= two, "suggesting restarted the Tab cycle")

-- A name seen only in a scoreboard reply is online while the reply is fresh.
assert(R.confirmedOnline({ scoreboard = 1000 }, 1000 + R.SCOREBOARD_FRESH_MS))
assert(not R.confirmedOnline({ scoreboard = 1000 }, 1000 + R.SCOREBOARD_FRESH_MS + 1))
assert(R.confirmedOnline({ nearby = 1, scoreboard = 1 }, 10 ^ 9))
assert(not R.confirmedOnline({ author = 1000 }, 1000) and not R.confirmedOnline(nil, 0))

-- What Tab takes first is what the field shows. A known name's newer message
-- changes the ranking but not the set of names: the remembered suggestion must
-- follow the ranking, and a Tab on a suggestion already drawn takes that one.
B.resetSession()
B.snapshot("nearby", {})
B.observe({ author = "Bob Baker", at = 100, rawType = "say" })
B.observe({ author = "Bob Able", at = 50, rawType = "say" })
assert(B.suggest("Bob") == "Bob Baker")
B.observe({ author = "Bob Able", at = 200, rawType = "say" })
assert(B.suggest("Bob") == "Bob Able", "a remembered suggestion outlived the ranking it came from")
B.resetCycle()
assert(B.cycle("Bob", 1) == "Bob Able")
-- Drawn as Baker (before the ranking moved): the first Tab takes Baker, the next the other.
B.resetCycle()
assert(B.cycle("Bob", 1, "Bob Baker") == "Bob Baker")
assert(B.cycle("Bob", 1, "Bob Baker") == "Bob Able")
-- A seed that is not a candidate is ignored.
B.resetCycle()
assert(B.cycle("Bob", 1, "Nobody") == "Bob Able")

-- Names confirmed online change with time alone: a picker can ask how many.
B.resetSession()
B.snapshot("scoreboard", { Wil = 1000 })
assert(B.confirmedCount(1000 + R.SCOREBOARD_FRESH_MS) == 1)
assert(B.confirmedCount(1000 + R.SCOREBOARD_FRESH_MS + 1) == 0)
B.snapshot("nearby", { Wil = 1 })
assert(B.confirmedCount(10 ^ 9) == 1)

-- The picker's section for a name whose scoreboard reply has gone stale: what
-- remains of its evidence. Seen in chat stays "seen"; the scoreboard alone is "listed".
BetterChatRoster = BetterChatRoster or R
local Bind = require("BetterChat/UI/Bind")
local onlyBoard = { sources = { scoreboard = 1000 } }
local spoke = { sources = { scoreboard = 1000, author = 998 } }
assert(Bind.sourceOf(onlyBoard, 1000) == "scoreboard" and Bind.sourceOf(spoke, 1000) == "scoreboard")
assert(Bind.sourceOf(onlyBoard, 1000 + 46000) == "listed")
assert(Bind.sourceOf(spoke, 1000 + 46000) == "seen")

-- Presence of a typed name: only a scoreboard reply no older than 45 s (the whole
-- server) can say a name is gone; the nearby list alone, or a stale or missing
-- reply, leaves it unknown. Case does not matter.
local board = { nearby = { Near = 9000 }, scoreboard = { Alice = 1000, Near = 1000 } }
assert(R.presence(board, "near", 50000) == "online")
assert(R.presence(board, "ALICE", 1000 + 45000) == "online")
assert(R.presence(board, "Gone", 1000 + 45000) == "offline")
assert(R.presence(board, "Alice", 1000 + 45001) == "unknown")
assert(R.presence(board, "Gone", 1000 + 45001) == "unknown")
assert(R.presence({ nearby = { Near = 1 }, scoreboard = {} }, "Gone", 2) == "unknown")

-- A reply that cannot be the whole server says nothing about absence: one name (a
-- server with DisableScoreboard sends an ordinary player only themselves) or a reply
-- that reached the 256 names the client keeps.
assert(R.presence({ nearby = {}, scoreboard = { Me = 1000 } }, "Gone", 2000) == "unknown")
assert(R.presence({ nearby = {}, scoreboard = { Me = 1000 } }, "me", 2000) == "online")
local full = {}
for i = 1, 256 do
	full["P" .. i] = 1000
end
assert(R.presence({ nearby = {}, scoreboard = full }, "Gone", 2000) == "unknown")
assert(R.presence({ nearby = {}, scoreboard = full }, "p7", 2000) == "online")
full.P256 = nil
assert(R.presence({ nearby = {}, scoreboard = full }, "Gone", 2000) == "offline")
