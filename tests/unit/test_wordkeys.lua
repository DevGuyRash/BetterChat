-- The effect side of word-wise editing against a stand-in for the game's text box. The stand-in
-- follows UITextBox2's own key methods as read from the installed jar (javap): a caret and a
-- selection anchor; Left and Right step one character and keep the anchor only while Shift is
-- down; Backspace and Delete remove the selection if there is one, otherwise one character,
-- and tell onTextChange. Each frame the composer polls first (the game draws before it
-- delivers the frame's keys) and the game delivers its keys after.
local held = {}
local eventKey = nil
Keyboard = {
	KEY_LCONTROL = 29,
	KEY_RCONTROL = 157,
	KEY_LSHIFT = 42,
	KEY_RSHIFT = 54,
	KEY_LEFT = 203,
	KEY_RIGHT = 205,
	KEY_A = 30,
	isKeyDown = function(key)
		return held[key] == true
	end,
	getEventKey = function()
		return eventKey
	end,
}
isMouseButtonDown = function()
	return false
end
local CTRL, SHIFT, LEFT, RIGHT, BACK, DELETE = 29, 42, 203, 205, 14, 211

local WordKeys = require("BetterChat/UI/WordKeys")

local function newBox(text, pos)
	local box = { text = text, pos = pos or #text, anchor = pos or #text, focused = true, changes = 0 }
	local java = {}
	function java.onKeyLeft()
		box.pos = math.max(0, box.pos - 1)
		if not held[SHIFT] then
			box.anchor = box.pos
		end
	end
	function java.onKeyRight()
		box.pos = math.min(#box.text, box.pos + 1)
		if not held[SHIFT] then
			box.anchor = box.pos
		end
	end
	local function removeSelection()
		local a, b = math.min(box.pos, box.anchor), math.max(box.pos, box.anchor)
		box.text = box.text:sub(1, a) .. box.text:sub(b + 1)
		box.pos, box.anchor = a, a
		box:onTextChange()
	end
	function java.onKeyBack()
		if box.pos ~= box.anchor then
			return removeSelection()
		end
		if box.text == "" or box.pos <= 0 then
			return
		end
		box.text = box.text:sub(1, box.pos - 1) .. box.text:sub(box.pos + 1)
		box.pos = box.pos - 1
		box.anchor = box.pos
		box:onTextChange()
	end
	function java.onKeyDelete()
		if box.pos ~= box.anchor then
			return removeSelection()
		end
		if box.text == "" or box.pos >= #box.text then
			return
		end
		box.text = box.text:sub(1, box.pos) .. box.text:sub(box.pos + 2)
		box:onTextChange()
	end
	box.javaObject = java
	function box:isFocused()
		return self.focused
	end
	function box:getInternalText()
		return self.text
	end
	function box:getCursorPos()
		return self.pos
	end
	function box:onTextChange()
		self.changes = self.changes + 1
	end
	function box:setCursorPos(p)
		self.pos, self.anchor = p, p
	end
	function box:selection()
		return math.min(self.pos, self.anchor), math.max(self.pos, self.anchor)
	end
	return box
end

-- One frame: the keys down now, the poll that comes first, then the game delivering the
-- listed key events to the box that has the keyboard.
local function frame(box, down, events)
	held = {}
	for _, key in ipairs(down) do
		held[key] = true
	end
	WordKeys.poll(box)
	for _, key in ipairs(events or {}) do
		eventKey = key
		if key == LEFT then
			box.javaObject.onKeyLeft()
		elseif key == RIGHT then
			box.javaObject.onKeyRight()
		elseif key == BACK then
			box.javaObject.onKeyBack()
		elseif key == DELETE then
			box.javaObject.onKeyDelete()
		end
	end
end

-- Press: a frame with the keys down and the game's event, then a frame that sees the result.
local function press(box, down, key, repeats)
	local events = {}
	for i = 1, repeats or 1 do
		events[i] = key
	end
	frame(box, down, events)
	frame(box, down)
end

local function released(box)
	frame(box, {})
end

-- Ctrl+Left, from the end of "foo bar baz" (11): back to 8, 4, 0, and stay.
local box = newBox("foo bar baz")
frame(box, {})
press(box, { CTRL, LEFT }, LEFT)
assert(box.pos == 8 and box.anchor == 8)
released(box)
press(box, { CTRL, LEFT }, LEFT)
assert(box.pos == 4)
released(box)
press(box, { CTRL, LEFT }, LEFT)
assert(box.pos == 0)
released(box)
press(box, { CTRL, LEFT }, LEFT)
assert(box.pos == 0 and box.text == "foo bar baz")
released(box)

-- Ctrl+Right: 3, 7, 11.
press(box, { CTRL, RIGHT }, RIGHT)
assert(box.pos == 3 and box.anchor == 3)
released(box)
press(box, { CTRL, RIGHT }, RIGHT)
assert(box.pos == 7)
released(box)
press(box, { CTRL, RIGHT }, RIGHT)
assert(box.pos == 11)
released(box)

-- Without Ctrl the game's single step stands.
press(box, { LEFT }, LEFT)
assert(box.pos == 10)
released(box)

-- A key held down repeats: three events in one frame are three words.
box = newBox("foo bar baz")
frame(box, {})
press(box, { CTRL, LEFT }, LEFT, 3)
assert(box.pos == 0)
released(box)
press(box, { CTRL, RIGHT }, RIGHT, 2)
assert(box.pos == 7)
released(box)

-- Ctrl+Shift+Left: the selection's anchor stays where it was, the caret goes by words.
box = newBox("foo bar baz")
frame(box, {})
press(box, { CTRL, SHIFT, LEFT }, LEFT)
assert(box.pos == 8 and box.anchor == 11)
released(box)
press(box, { CTRL, SHIFT, LEFT }, LEFT)
assert(box.pos == 4 and box.anchor == 11)
released(box)
-- Ctrl+Shift+Right shrinks it again, by words.
press(box, { CTRL, SHIFT, RIGHT }, RIGHT)
assert(box.pos == 7 and box.anchor == 11)
local a, b = box:selection()
assert(a == 7 and b == 11)
released(box)

-- Ctrl+Backspace at the end of "foo bar baz": the word goes at once, the game's single step
-- included; again takes "bar ".
box = newBox("foo bar baz")
frame(box, {})
press(box, { CTRL, BACK }, BACK)
assert(box.text == "foo bar " and box.pos == 8 and box.anchor == 8)
released(box)
press(box, { CTRL, BACK }, BACK)
assert(box.text == "foo " and box.pos == 4)
released(box)
-- Plain Backspace takes one character.
press(box, { BACK }, BACK)
assert(box.text == "foo" and box.pos == 3)
released(box)

-- Ctrl+Delete from the start: "foo" goes, then " bar".
box = newBox("foo bar baz", 0)
frame(box, {})
press(box, { CTRL, DELETE }, DELETE)
assert(box.text == " bar baz" and box.pos == 0)
released(box)
press(box, { CTRL, DELETE }, DELETE)
assert(box.text == " baz" and box.pos == 0)
released(box)

-- Two Ctrl+Backspace repeats in one frame take two words.
box = newBox("one two three")
frame(box, {})
press(box, { CTRL, BACK }, BACK, 2)
assert(box.text == "one " and box.pos == 4)
released(box)

-- A selection is the game's to delete: Ctrl+Backspace removes it and nothing more, however it
-- was made (here by Shift+Left twice, then by Ctrl+Shift+Left).
box = newBox("foo bar baz")
frame(box, {})
press(box, { SHIFT, LEFT }, LEFT, 2)
released(box)
assert(box.pos == 9 and box.anchor == 11)
press(box, { CTRL, BACK }, BACK)
assert(box.text == "foo bar b" and box.pos == 9)
released(box)
-- One selected character is the case the text alone cannot tell from a single Backspace; the
-- Shift+Left that made it is remembered.
box = newBox("foo bar baz")
frame(box, {})
press(box, { SHIFT, LEFT }, LEFT)
released(box)
press(box, { CTRL, BACK }, BACK)
assert(box.text == "foo bar ba" and box.pos == 10)
released(box)
-- A plain caret move afterwards clears that, and the word goes again.
press(box, { LEFT }, LEFT)
released(box)
press(box, { RIGHT }, RIGHT)
released(box)
press(box, { CTRL, BACK }, BACK)
assert(box.text == "foo bar " and box.pos == 8)
released(box)

-- Editing is word-wise in the box that has the keyboard and in no other.
local other = newBox("one two")
other.focused = false
box = newBox("foo bar")
frame(box, {})
held = { [CTRL] = true, [BACK] = true }
WordKeys.poll(box, other)
other.pos = 7
eventKey = BACK
other.javaObject.onKeyBack()
assert(other.text == "one tw" and other.pos == 6)

-- An edit made by the program (no key event) under Ctrl is left as it is.
box = newBox("foo bar")
frame(box, {})
held = { [CTRL] = true }
eventKey = nil
box.text, box.pos, box.anchor = "foo ba", 6, 6
box:onTextChange()
assert(box.text == "foo ba")

-- A slow frame can let Ctrl go before the game handles the key: Ctrl seen down at the last
-- look still counts for the deletion (movement counts it the same way).
box = newBox("foo bar baz")
released(box)
frame(box, { CTRL, BACK })
held = {}
eventKey = BACK
box.javaObject.onKeyBack()
assert(box.text == "foo bar " and box.pos == 8)
