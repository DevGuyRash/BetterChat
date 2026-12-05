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

-- A left click outside the chat hands the keyboard back: on the game's panels too
-- (inventory, hotbar), where the game itself would leave the chat holding the keys.
local click = N.releasesOnClick
-- Typing, then a press on another panel or the world: released.
assert(click({ focused = true, pressed = true }) == true)
-- The chat does not have the keyboard: nothing to release.
assert(click({ focused = false, pressed = true }) == false)
-- No press this frame (the button held from before, or up): nothing happens.
assert(click({ focused = true, pressed = false }) == false)
-- A press on the chat window itself (its boxes, tabs, title bar, scroll bar) keeps it.
assert(click({ focused = true, pressed = true, overChat = true }) == false)
-- A press on the chat's own menus and windows (stream menu, name picker, toast,
-- conversations window) keeps it: they act on the chat.
assert(click({ focused = true, pressed = true, overOwn = true }) == false)
-- A press while a context menu is open picks from it (the gear menu, a tab's menu).
assert(click({ focused = true, pressed = true, menuOpen = true }) == false)
