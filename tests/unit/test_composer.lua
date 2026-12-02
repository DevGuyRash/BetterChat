local C = require("BetterChat/Composer")
local policy = { limit = 32 }
local function payload(name, body)
	return C.payload({ stream = "whisper", recipient = name, message = body }, policy)
end
assert(payload("Bob", "hi") == "Bob hi")
assert(payload("Bo B", "hi") == '"Bo B" hi')
assert(not payload('Jo"e', "hi"))
assert(not payload("", "hi"))
assert(not payload("Bob", string.rep("a", 29)))
assert(payload("Bob", string.rep("a", 28)))
local d = C.parse('/w "Bo B" hello', { { name = "whisper", command = "/w " } }, "say")
assert(d.recipient == "Bo B" and d.message == "hello")
local R = require("BetterChat/Roster")
local rows = R.search({ nearby = { ["A%"] = 10 }, scoreboard = { ["A%"] = 20, ["BA%"] = 22 } }, "a%")
assert(#rows == 1 and rows[1].sources.nearby == 10 and rows[1].lastSeen == 20)
local B = require("BetterChat/Engine")
for i = 1, 201 do
	B.observe({ author = "author" .. i, at = i, message = "body" .. i, classification = "unknown" })
end
assert(#B.messages() == 200 and B.messages()[1].message == "body2")
assert(#B.messages(199) == 2 and #B.messages(201) == 0)
B.refreshRoster = function() end
local recent = B.roster("", "recent")
assert(#recent == 128 and recent[1].name == "author201")
-- A server announcement, a server-authored line and a Discord-bridged author
-- are messages, not players: they are kept as messages but never offered.
B.observe({ author = "Server", at = 202, message = "restart soon", serverAlert = true })
B.observe({ author = "Admin Bot", at = 203, message = "hi", serverAuthor = true })
B.observe({ author = "discord_user", at = 204, message = "hey", fromDiscord = true })
assert(B.messages()[#B.messages()].message == "hey")
for _, row in ipairs(B.roster("", "recent")) do
	assert(row.name ~= "Server" and row.name ~= "Admin Bot" and row.name ~= "discord_user", row.name)
end

assert(B.cycle("Fresh") == nil)
B.snapshot("scoreboard", { FreshlyJoined = 205 })
assert(B.cycle("Fresh") == "FreshlyJoined")
B.snapshot("nearby", { Bobby = 300 })
assert(B.cycle("Bob", 0) == "Bobby")
B.snapshot("scoreboard", { Bob = 1 })
local late, exact = B.cycle("Bob", 1)
assert(late == "Bob" and exact)
for _, pair in ipairs({
	{ "say", "say" },
	{ "shout", "shout" },
	{ "general", "general" },
	{ "notDefined", "unknown" },
	{ "newType", "unknown" },
}) do
	B.observe({ rawType = pair[1], at = 205, message = "" })
	local rows = B.messages()
	assert(rows[#rows].classification == pair[2])
end

B.resetCycle()
B.snapshot("nearby", { ["Px"] = 11, ["Pz"] = 12, ["Py"] = 9 })
local names = B.candidates("P")
assert(table.concat(names, ",") == "Pz,Px,Py")
assert(B.cycle("P", 0) == "Pz" and B.cycle("P", 1) == "Pz")
assert(B.cycle("P", 0) == "Px" and B.cycle("P", 1) == "Px" and B.cycle("P", -1) == "Pz")
B.resetCycle()
assert(B.cycle("P", -1) == "Py")

B.setMentionWords({ "A%[", "base" })
for _, case in ipairs({
	{ "hey, ALICE!", true },
	{ "the Alice2 account", false },
	{ "meet Bo Smith.", true },
	{ "Bo Smithson", false },
	{ "mid_base", false },
	{ "A%[?", true },
	{ "bases, then BASE.", true },
}) do
	B.observe({ message = case[1] }, "Alice", "Bo Smith")
	local rows = B.messages()
	assert(rows[#rows].mention == case[2], case[1])
end

local online = R.search({ nearby = { Bob = 1, ["Bob Smith"] = 1 } }, "Bob")
local whisper = { { name = "whisper", command = "/w " } }
local partial = C.parse("/w Bob Sm", whisper, "say")
C.resolveUnquoted(partial, "Bob Sm", online)
assert(partial.editing and partial.recipient == "Bob Sm" and partial.message == "")
local function resolve(raw, accounts)
	local parsed = C.parse("/w " .. raw, whisper, "say")
	C.resolveUnquoted(parsed, raw, R.search({ nearby = accounts }, parsed.recipient))
	return parsed
end
local full = resolve("Bob meet outside", { Bob = 1, ["Bob meet"] = 9 })
assert(full.recipient == "" and full.message == "Bob meet outside")
assert(table.concat(full.recipientSplits, "|") == "Bob|Bob meet")
local wire, reason = C.payload(full, policy)
assert(not wire and reason == "ambiguous-recipient")
assert(C.render(full, whisper) == "/w Bob meet outside")
local unlisted = resolve("A[ b  c  hi", { ["a[ B"] = 2, ["A[ b  c"] = 3, ["a[ b  C"] = 4 })
assert(table.concat(unlisted.recipientSplits, "|") == "A[|A[ b|A[ b  c")
local dottedI = require("BetterChat/Bridge/Text").toGame(string.char(196, 176))
local spacedName = dottedI .. " meet"
local unicode = resolve(spacedName .. " here", { [spacedName] = 9 })
assert(unicode.recipientSplits[1] == dottedI and unicode.recipientSplits[2] == spacedName)
local boundary = resolve("Bob meeting outside", { ["Bob meet"] = 1 })
assert(not boundary.recipientSplits and boundary.recipient == "Bob" and boundary.message == "meeting outside")
local empty = resolve("Bob meet", { ["Bob meet"] = 3 })
assert(table.concat(empty.recipientSplits, "|") == "Bob|Bob meet")
local explicit = C.parse('/w "Bob" meet outside', whisper, "say")
assert(C.payload(explicit, policy) == "Bob meet outside")
local spaced = C.parse('/w "Bob meet"  outside', whisper, "say")
assert(C.payload(spaced, policy) == '"Bob meet"  outside')
local cases = R.search({ nearby = { BOB = 1, Bob = 2, Bobby = 3 } }, "BOB", "recent", { Bobby = 2, Bob = 1 })
assert(cases[1].name == "BOB" and cases[2].name == "Bob" and cases[3].name == "Bobby")

-- Interleaved ranks, case ties and overlapping observations across uneven halves.
local mixed = { nearby = { cat = 4, CAT = 4, ace = 1, fox = 8 }, scoreboard = { bee = 7, dog = 4, ace = 12, elk = 6 } }
for _, case in ipairs({
	{ "recent", { fox = 1, bee = 2 }, "bee,fox,ace,elk,CAT,cat,dog" },
	{ "recent", nil, "ace,fox,bee,elk,CAT,cat,dog" },
	{ "name", nil, "ace,bee,CAT,cat,dog,elk,fox" },
}) do
	local ranked = R.search(mixed, "", case[1], case[2])
	local ordered = {}
	for i, row in ipairs(ranked) do
		ordered[i] = row.name
	end
	assert(table.concat(ordered, ",") == case[3])
end
