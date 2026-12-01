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

assert(B.cycle("Fresh") == nil)
B.snapshot("scoreboard", { FreshlyJoined = 205 })
assert(B.cycle("Fresh") == "FreshlyJoined")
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
