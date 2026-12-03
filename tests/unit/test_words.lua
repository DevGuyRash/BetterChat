-- Word boundaries and the watcher that turns the game's one-character steps into word
-- steps. Positions count characters before the caret and are worked out by hand from the
-- strings (the index of each character is noted where the text is not obvious).
local W = require("BetterChat/Words")

-- "foo bar baz": f1 o2 o3 _4 b5 a6 r7 _8 b9 a10 z11
local t = "foo bar baz"
assert(W.left(t, 11) == 8 and W.left(t, 8) == 4 and W.left(t, 4) == 0 and W.left(t, 0) == 0)
assert(W.left(t, 9) == 8 and W.left(t, 6) == 4 and W.left(t, 5) == 4)
assert(W.right(t, 0) == 3 and W.right(t, 3) == 7 and W.right(t, 7) == 11 and W.right(t, 11) == 11)
assert(W.right(t, 5) == 7 and W.right(t, 1) == 3)
assert(W.left("", 0) == 0 and W.right("", 0) == 0)
-- Only gaps: Ctrl+Left runs to the start, Ctrl+Right to the end.
assert(W.left("   ", 3) == 0 and W.right("   ", 0) == 3)
assert(W.left("... ,", 5) == 0 and W.right("... ,", 0) == 5)

-- Punctuation separates words: "a.b" is a1 .2 b3.
assert(W.left("a.b", 3) == 2 and W.left("a.b", 2) == 0)
assert(W.right("a.b", 0) == 1 and W.right("a.b", 1) == 3)
-- Underscores and digits belong to words: "x_1 y2" is x1 _2 13 (space)4 y5 26.
assert(W.left("x_1 y2", 6) == 4 and W.left("x_1 y2", 4) == 0 and W.right("x_1 y2", 0) == 3)

-- An apostrophe between letters stays inside the word, any other one does not.
-- "don't stop": d1 o2 n3 '4 t5 _6 s7 t8 o9 p10; "'hi'": '1 h2 i3 '4.
assert(W.left("don't stop", 10) == 6 and W.left("don't stop", 6) == 0 and W.right("don't stop", 0) == 5)
assert(W.left("'hi'", 4) == 1 and W.right("'hi'", 0) == 3)

-- A name with brackets and a percent sign: L1 a2 b3 _4 [5 56 07 %8 ]9 _10 F11 r12 i13 e14 n15 d16.
local name = "Lab [50%] Friend"
assert(W.left(name, 16) == 10 and W.left(name, 10) == 5 and W.left(name, 5) == 0)
assert(W.right(name, 0) == 3 and W.right(name, 3) == 7 and W.right(name, 7) == 16)

-- A quoted name: "1 B2 o3 b4 _5 S6 m7 i8 t9 h10 "11 _12 h13 i14.
local quoted = '"Bob Smith" hi'
assert(W.left(quoted, 14) == 12 and W.left(quoted, 12) == 5 and W.left(quoted, 5) == 1 and W.left(quoted, 1) == 0)
assert(W.right(quoted, 0) == 4 and W.right(quoted, 4) == 10 and W.right(quoted, 10) == 14)


-- A letter outside ASCII is a letter: "café au" keeps café whole. The é is one character in the
-- game's Kahlua (its strings are UTF-16 units, like the caret): c1 a2 f3 é4 _5 a6 u7.
local e = string.char(233)
local cafe = "caf" .. e .. " au"
assert(W.left(cafe, 7) == 5 and W.left(cafe, 5) == 0 and W.right(cafe, 0) == 4)

-- Non-ASCII spaces and punctuation separate words. "alpha" 1-5, the separator 6, "beta" 7-10:
-- no-break space, em space, em dash, ideographic space, inverted exclamation mark.
for _, code in ipairs({ 160, 0x2003, 0x2014, 0x3000, 0xA1 }) do
	local made, sep = pcall(string.char, code)
	local text = "alpha" .. tostring(sep) .. "beta"
	-- Only the game's Kahlua makes a character above 255; a byte-wise Lua skips those.
	if made then
		assert(W.left(text, 10) == 6, code)
		assert(W.right(text, 0) == 5 and W.right(text, 5) == 10, code)
	end
end

-- step repeats and stops at an end.
assert(W.step(t, 11, -1, 2) == 4 and W.step(t, 11, -1, 3) == 0 and W.step(t, 11, -1, 9) == 0)
assert(W.step(t, 0, 1, 2) == 7 and W.step(t, 0, 1, 9) == 11 and W.step(t, 4, 1, 0) == 4)

-- observe: what the game did for the keys held, and the word position that stands for it. The
-- flags are those of Words.observe; `look` builds them with nothing down.
local function look(o)
	local input = { ctrl = false, left = false, right = false, mouse = false, selectKey = false }
	input.shiftNow, input.shiftLast, input.gap = false, false, false
	for k, v in pairs(o) do
		input[k] = v
	end
	return input
end

local rec = {}
assert(W.observe(rec, "foo bar", 7, look({ ctrl = true, left = true })) == nil and rec.text == "foo bar")
-- Ctrl+Left: the game stepped one character back (7 to 6); one word back is 4.
assert(W.observe(rec, "foo bar", 6, look({ ctrl = true, left = true })) == 4 and rec.pos == 4)
-- Two repeats in one frame (4 to 2): two words back from 4 is 0.
assert(W.observe(rec, "foo bar", 2, look({ ctrl = true, left = true })) == 0 and rec.pos == 0)
-- Ctrl+Right: 0 to 1 means the end of the first word, 3; then 3 to 4 means 7.
assert(W.observe(rec, "foo bar", 1, look({ ctrl = true, right = true })) == 3 and rec.pos == 3)
assert(W.observe(rec, "foo bar", 4, look({ ctrl = true, right = true })) == 7 and rec.pos == 7)
assert(not rec.unsure)
-- Repeats past the start land where the word steps end anyway: nothing to add.
rec = { text = "foo", pos = 2 }
assert(W.observe(rec, "foo", 0, look({ ctrl = true, left = true })) == nil and rec.pos == 0)
-- Without Ctrl, with the mouse down, with no arrow, with the wrong arrow or with both arrows
-- the game's steps stand.
rec = { text = "foo bar", pos = 7 }
assert(W.observe(rec, "foo bar", 6, look({ left = true })) == nil and rec.pos == 6)
rec = { text = "foo bar", pos = 7 }
assert(W.observe(rec, "foo bar", 6, look({ ctrl = true, left = true, mouse = true })) == nil)
rec = { text = "foo bar", pos = 7 }
assert(W.observe(rec, "foo bar", 6, look({ ctrl = true })) == nil and rec.pos == 6)
rec = { text = "foo bar", pos = 7 }
assert(W.observe(rec, "foo bar", 6, look({ ctrl = true, right = true })) == nil)
rec = { text = "foo bar", pos = 7 }
assert(W.observe(rec, "foo bar", 6, look({ ctrl = true, left = true, right = true })) == nil)
-- A gap between looks too long to rule out an unseen press: no word step either.
rec = { text = "foo bar", pos = 7 }
assert(W.observe(rec, "foo bar", 6, look({ ctrl = true, left = true, gap = true })) == nil and rec.unsure == true)
-- With Shift the carry needs it down at both looks (Java keeps the anchor only then).
rec = { text = "foo bar", pos = 7 }
assert(W.observe(rec, "foo bar", 6, look({ ctrl = true, left = true, shiftNow = true, shiftLast = true })) == 4)
assert(rec.unsure == true)
rec = { text = "foo bar", pos = 7 }
assert(W.observe(rec, "foo bar", 6, look({ ctrl = true, left = true, shiftLast = true })) == nil)
rec = { text = "foo bar", pos = 7 }
assert(W.observe(rec, "foo bar", 6, look({ ctrl = true, left = true, shiftNow = true })) == nil)
-- Ctrl+Home jumps to the edge, which the word steps reach too: nothing to add.
rec = { text = "foo bar", pos = 6 }
assert(W.observe(rec, "foo bar", 0, look({ ctrl = true, left = true })) == nil and rec.pos == 0)
-- Typing is not movement.
rec = { text = "foo", pos = 3 }
assert(W.observe(rec, "fooX", 4, look({ ctrl = true, left = true })) == nil and rec.text == "fooX")

-- What could leave a selection: Shift, the mouse button or Ctrl+A seen, a move across a gap, a
-- text replaced behind the box's back. A plain move does not clear the doubt; only an edit
-- through the box (the effect module's say, not Words') does.
rec = { text = "foo bar", pos = 7 }
W.observe(rec, "foo bar", 6, look({ shiftNow = true, left = true }))
assert(rec.unsure == true)
rec = { text = "foo bar", pos = 7 }
W.observe(rec, "foo bar", 6, look({ left = true }))
assert(not rec.unsure)
rec = { text = "foo bar", pos = 7 }
W.observe(rec, "foo bar", 6, look({ mouse = true }))
assert(rec.unsure == true)
rec = { text = "foo bar", pos = 7 }
W.observe(rec, "foo bar", 6, look({ gap = true }))
assert(rec.unsure == true)
rec = { text = "foo bar", pos = 7 }
W.observe(rec, "foo bar!", 8, look({}))
assert(rec.unsure == true)
rec = { text = "foo bar", pos = 7, unsure = true }
W.observe(rec, "foo bar", 3, look({}))
assert(rec.unsure == true)
-- Ctrl+A with the caret already at the end moves nothing, and still may leave a selection.
rec = { text = "foo bar", pos = 7 }
W.observe(rec, "foo bar", 7, look({ ctrl = true, selectKey = true }))
assert(rec.unsure == true)

-- deletion: the game removed one character (Backspace: the one before the snapshot's caret,
-- Delete: the one after); the answer is the text and caret with the whole word gone.
local function del(text, pos, after, newPos, dir)
	return W.deletion({ text = text, pos = pos, unsure = false }, after, newPos, dir)
end
-- Backspace at the end of "foo bar": 'r' went, caret 6; the word goes: "foo ", caret 4.
local x, y = del("foo bar", 7, "foo ba", 6, -1)
assert(x == "foo " and y == 4)
-- With a trailing space the gap goes with the word before it: "foo bar " to "foo ".
x, y = del("foo bar ", 8, "foo bar", 7, -1)
assert(x == "foo " and y == 4)
-- A one-letter word: nothing more (nil).
assert(del("a b", 3, "a ", 2, -1) == nil)
-- In the middle of a word only the part before the caret goes: "foo bar", caret after "ba".
x, y = del("foo bar", 6, "foo br", 5, -1)
assert(x == "foo r" and y == 4)
-- Delete at the start of "foo bar": 'f' went; "foo" goes: " bar", caret 0.
x, y = del("foo bar", 0, "oo bar", 0, 1)
assert(x == " bar" and y == 0)
-- Delete at a gap: caret after "foo", the space went; the word after goes too: "foo".
x, y = del("foo bar", 3, "foobar", 3, 1)
assert(x == "foo" and y == 3)
-- Not provable, so the game's deletion stays: a selection may exist, more than one character
-- removed, text that is not the snapshot minus one character at the snapshot's caret (a
-- caret move or a replaced text came first), or no snapshot.
assert(W.deletion({ text = "foo bar", pos = 7, unsure = true }, "foo ba", 6, -1) == nil)
assert(del("foo bar", 7, "foo b", 5, -1) == nil)
assert(del("foo bar", 7, "fxo ba", 6, -1) == nil)
assert(del("foo bar", 7, "foo bar", 6, -1) == nil)
-- The caret stepped left once and then Backspace removed the 'a': "foo br", caret 5, from a
-- snapshot caret 7 is the shape of neither.
assert(del("foo bar", 7, "foo br", 5, -1) == nil)
assert(W.deletion({ pos = 7 }, "foo ba", 6, -1) == nil and W.deletion({ text = "foo bar" }, "foo ba", 6, -1) == nil)
