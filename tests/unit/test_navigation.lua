local N = require("BetterChat/Navigation")
local boxes = { "stream", "name", "message" }
assert(N.neighbour(boxes, "stream", 1) == "name" and N.neighbour(boxes, "name", -1) == "stream")
assert(N.neighbour(boxes, "message", 1) == nil and N.neighbour(boxes, "stream", -1) == nil)
assert(N.neighbour({ "stream", "message" }, "stream", 1) == "message" and N.neighbour(boxes, "none", 1) == nil)

local streams = {
	{ id = "say", label = "Say", available = true },
	{ id = "yell", label = "Shout", available = true },
	{ id = "whisper", label = "Whisper", available = true },
	{ id = "faction", label = "Faction", available = false },
	{ id = "safehouse", label = "Safehouse", available = false },
	{ id = "general", label = "All", available = true },
	{ id = "admin", label = "Admin", available = true },
}
-- Up and Down skip unavailable streams and stop at the ends.
assert(N.step(streams, "whisper", 1) == "general" and N.step(streams, "general", -1) == "whisper")
assert(N.step(streams, "admin", 1) == nil and N.step(streams, "say", -1) == nil)
assert(N.step(streams, "bogus", 1) == "say" and N.step(streams, "bogus", -1) == "admin")
-- A letter picks the next available stream with that initial and wraps.
assert(N.letter(streams, "say", "a") == "general" and N.letter(streams, "general", "A") == "admin")
assert(N.letter(streams, "admin", "a") == "general")
assert(N.letter(streams, "say", "s") == "yell" and N.letter(streams, "yell", "s") == "say")
assert(N.letter(streams, "say", "f") == nil and N.letter(streams, "say", "q") == nil)
assert(N.letter(streams, "say", "w") == "whisper" and N.letter(streams, "say", "") == nil)
