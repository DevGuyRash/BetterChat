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

-- Characters outside ASCII are letters: "café au" keeps café whole (positions by length so the
-- test holds for bytes and characters alike).
local cafe = "caf\195\169 au"
assert(W.left(cafe, #cafe) == #"caf\195\169 " and W.left(cafe, #cafe - 3) == 0)
assert(W.right(cafe, 0) == #"caf\195\169")

-- step repeats and stops at an end.
assert(W.step(t, 11, -1, 2) == 4 and W.step(t, 11, -1, 3) == 0 and W.step(t, 11, -1, 9) == 0)
assert(W.step(t, 0, 1, 2) == 7 and W.step(t, 0, 1, 9) == 11 and W.step(t, 4, 1, 0) == 4)

-- observe: what the game did for the keys held, and the word position that stands for it.
local rec = {}
assert(W.observe(rec, "foo bar", 7, { ctrl = true, left = true }) == nil and rec.text == "foo bar")
-- Ctrl+Left: the game stepped one character back (7 to 6); one word back is 4.
assert(W.observe(rec, "foo bar", 6, { ctrl = true, left = true }) == 4 and rec.pos == 4)
-- Two repeats in one frame (4 to 2): two words back from 4 is 0.
assert(W.observe(rec, "foo bar", 2, { ctrl = true, left = true }) == 0 and rec.pos == 0)
-- Ctrl+Right: 0 to 1 means the end of the first word, 3; then 3 to 4 means 7.
assert(W.observe(rec, "foo bar", 1, { ctrl = true, right = true }) == 3 and rec.pos == 3)
assert(W.observe(rec, "foo bar", 4, { ctrl = true, right = true }) == 7 and rec.pos == 7)
-- Repeats past the start land where the word steps end anyway: nothing to add.
rec = { text = "foo", pos = 2, sel = false }
assert(W.observe(rec, "foo", 0, { ctrl = true, left = true }) == nil and rec.pos == 0)
-- Without Ctrl, or with the mouse down, the game's step stands.
rec = { text = "foo bar", pos = 7, sel = false }
assert(W.observe(rec, "foo bar", 6, { left = true }) == nil and rec.pos == 6)
assert(W.observe(rec, "foo bar", 4, { ctrl = true, left = true, mouse = true }) == nil)
-- The arrow itself is not needed (it may be up again by the next look); the direction is the
-- caret's: one step left under Ctrl is a word left.
rec = { text = "foo bar", pos = 7, sel = false }
assert(W.observe(rec, "foo bar", 6, { ctrl = true }) == 4 and rec.pos == 4)
-- Ctrl+Home and Ctrl+End are jumps to an edge, which the word steps reach too: nothing to add.
rec = { text = "foo bar", pos = 6, sel = false }
assert(W.observe(rec, "foo bar", 0, { ctrl = true }) == nil and rec.pos == 0)
assert(W.observe(rec, "foo bar", 7, { ctrl = true }) == nil and rec.pos == 7)
-- Typing is not movement.
rec = { text = "foo", pos = 3, sel = false }
assert(W.observe(rec, "fooX", 4, { ctrl = true, left = true }) == nil and rec.text == "fooX")

-- The selection guess: Shift with a move, a drag, or Ctrl+A may leave a selection; a plain
-- move, a click and any edit clear it.
rec = { text = "foo bar", pos = 7, sel = false }
W.observe(rec, "foo bar", 6, { shift = true, left = true })
assert(rec.sel == true)
W.observe(rec, "foo bar", 5, { left = true })
assert(rec.sel == false)
W.observe(rec, "foo bar", 3, { mouse = true, mousePrev = false })
assert(rec.sel == false)
W.observe(rec, "foo bar", 1, { mouse = true, mousePrev = true })
assert(rec.sel == true)
W.observe(rec, "foo bar!", 8, {})
assert(rec.sel == false)
W.observe(rec, "foo bar!", 0, { ctrl = true, selectKey = true })
assert(rec.sel == true)
-- Ctrl+Shift+Left still moves by words and keeps the selection flag.
rec = { text = "foo bar", pos = 7, sel = false }
assert(W.observe(rec, "foo bar", 6, { ctrl = true, shift = true, left = true }) == 4 and rec.sel == true)

-- deletion: the game removed one character (Backspace: the one before the caret, Delete: the
-- one after); the answer is how many more go with it.
local free = { sel = false }
-- Backspace at the end of "foo bar": 'r' went, caret 6; "ba" remain of the word: 2 more.
assert(W.deletion(free, "foo bar", "foo ba", 6, -1) == 2)
-- With a trailing space the gap goes with the word before it: " bar" is 4, one went, 3 more.
assert(W.deletion(free, "foo bar ", "foo bar", 7, -1) == 3)
-- A one-letter word: nothing more.
assert(W.deletion(free, "a b", "a ", 2, -1) == 0)
-- In the middle of a word only the part before the caret goes: "foo bar" with the caret after "ba".
assert(W.deletion(free, "foo bar", "foo br", 5, -1) == 1)
-- Delete at the start of "foo bar": 'f' went (caret stays 0); "oo" more.
assert(W.deletion(free, "foo bar", "oo bar", 0, 1) == 2)
-- Delete at a gap: caret after "foo", the space went; the word after goes too: 3 more.
assert(W.deletion(free, "foo bar", "foobar", 3, 1) == 3)
-- A selection that may exist, a multi-character removal, or text that is not the old text
-- minus one character at the caret is the game's own to keep.
assert(W.deletion({ sel = true }, "foo bar", "foo ba", 6, -1) == nil)
assert(W.deletion(free, "foo bar", "foo b", 5, -1) == nil)
assert(W.deletion(free, "foo bar", "fxo ba", 6, -1) == nil)
assert(W.deletion(free, "foo bar", "foo bar", 6, -1) == nil)
