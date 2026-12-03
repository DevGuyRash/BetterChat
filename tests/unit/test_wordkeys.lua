-- The effect side of word-wise editing against a stand-in for the game's text box. The stand-in
-- follows UITextBox2's own methods as read from the installed jar (javap): a caret and a
-- selection anchor; Left and Right step one character and keep the anchor only while Shift is
-- down; Backspace and Delete remove the selection if there is one, otherwise one character,
-- and tell onTextChange; SetText replaces the text without telling anyone and puts the caret
-- at its end; setCursorPos collapses the selection. Each frame the composer polls first (the
-- game draws before it delivers the frame's keys) and the game delivers its keys after.
--
-- The rule under test: whenever the mod cannot prove what just happened it adds nothing, and
-- the key stays the game's one-character step. Expectations are worked out by hand.
local held = {}
local eventKey = nil
local mouseDown = false
local NOW = 100000
local keyReads = 0
Keyboard = {
	KEY_LCONTROL = 29,
	KEY_RCONTROL = 157,
	KEY_LSHIFT = 42,
	KEY_RSHIFT = 54,
	KEY_LEFT = 203,
	KEY_RIGHT = 205,
	KEY_A = 30,
	isKeyDown = function(key)
		keyReads = keyReads + 1
		return held[key] == true
	end,
	getEventKey = function()
		return eventKey
	end,
}
isMouseButtonDown = function()
	return mouseDown
end
getTimestampMs = function()
	return NOW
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
	function java.setCursorPos(_, p)
		box.pos, box.anchor = p, p
	end
	function java.SetText(_, text)
		box.text = text
		box.pos, box.anchor = #text, #text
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
	function box:setText(text)
		self.javaObject:SetText(text)
	end
	function box:setCursorPos(p)
		self.pos, self.anchor = p, p
	end
	function box:selection()
		return math.min(self.pos, self.anchor), math.max(self.pos, self.anchor)
	end
	return box
end

-- One frame: the keys down now, the poll that comes first, then (mid) whatever happens
-- between the poll and the game's key delivery, then the listed key events.
local function frame(box, down, events, dt, mid)
	NOW = NOW + (dt or 16)
	held = {}
	for _, key in ipairs(down) do
		held[key] = true
	end
	WordKeys.poll(box)
	if mid then
		mid()
	end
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

-- Press: a frame with the keys down and the game's events, then a frame that sees the result.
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

local failures = {}
local function scenario(name, fn)
	held, eventKey, mouseDown = {}, nil, false
	local ok, err = pcall(fn)
	if not ok then
		failures[#failures + 1] = name .. ": " .. tostring(err)
	end
end

scenario("Ctrl+Left goes by words and stays at the start", function()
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
end)

scenario("Ctrl+Right goes by words, a plain Left steps one character", function()
	local box = newBox("foo bar baz", 0)
	frame(box, {})
	press(box, { CTRL, RIGHT }, RIGHT)
	assert(box.pos == 3 and box.anchor == 3)
	released(box)
	press(box, { CTRL, RIGHT }, RIGHT)
	assert(box.pos == 7)
	released(box)
	press(box, { CTRL, RIGHT }, RIGHT)
	assert(box.pos == 11)
	released(box)
	press(box, { LEFT }, LEFT)
	assert(box.pos == 10)
end)

scenario("repeats in one frame are one word each", function()
	local box = newBox("foo bar baz")
	frame(box, {})
	press(box, { CTRL, LEFT }, LEFT, 3)
	assert(box.pos == 0)
	released(box)
	press(box, { CTRL, RIGHT }, RIGHT, 2)
	assert(box.pos == 7)
end)

scenario("Ctrl+Shift+Left and Right move the caret by words and keep the anchor", function()
	local box = newBox("foo bar baz")
	frame(box, {})
	press(box, { CTRL, SHIFT, LEFT }, LEFT)
	assert(box.pos == 8 and box.anchor == 11)
	released(box)
	press(box, { CTRL, SHIFT, LEFT }, LEFT)
	assert(box.pos == 4 and box.anchor == 11)
	released(box)
	press(box, { CTRL, SHIFT, RIGHT }, RIGHT)
	assert(box.pos == 7 and box.anchor == 11)
	local a, b = box:selection()
	assert(a == 7 and b == 11)
end)

scenario("Ctrl+Backspace deletes the word at once and calls the handler once per key", function()
	local box = newBox("foo bar baz")
	frame(box, {})
	press(box, { CTRL, BACK }, BACK)
	assert(box.text == "foo bar " and box.pos == 8 and box.anchor == 8)
	assert(box.changes == 1, "handler ran " .. box.changes .. " times")
	released(box)
	press(box, { CTRL, BACK }, BACK)
	assert(box.text == "foo " and box.pos == 4 and box.changes == 2)
	released(box)
	press(box, { BACK }, BACK)
	assert(box.text == "foo" and box.pos == 3)
end)

scenario("Ctrl+Delete deletes forward by words", function()
	local box = newBox("foo bar baz", 0)
	frame(box, {})
	press(box, { CTRL, DELETE }, DELETE)
	assert(box.text == " bar baz" and box.pos == 0)
	released(box)
	press(box, { CTRL, DELETE }, DELETE)
	assert(box.text == " baz" and box.pos == 0)
end)

scenario("two Ctrl+Backspace repeats in one frame take two words", function()
	local box = newBox("one two three")
	frame(box, {})
	press(box, { CTRL, BACK }, BACK, 2)
	assert(box.text == "one " and box.pos == 4)
end)

scenario("a selection is the game's to delete", function()
	local box = newBox("foo bar baz")
	frame(box, {})
	press(box, { SHIFT, LEFT }, LEFT, 2)
	released(box)
	assert(box.pos == 9 and box.anchor == 11)
	press(box, { CTRL, BACK }, BACK)
	assert(box.text == "foo bar b" and box.pos == 9)
end)

scenario("one selected character made with Shift is deleted alone", function()
	local box = newBox("foo bar baz")
	frame(box, {})
	press(box, { SHIFT, LEFT }, LEFT)
	released(box)
	press(box, { CTRL, BACK }, BACK)
	assert(box.text == "foo bar ba" and box.pos == 10)
	released(box)
	-- The deletion ended the doubt: plain moves do not bring it back, and the word goes.
	press(box, { LEFT }, LEFT)
	released(box)
	press(box, { RIGHT }, RIGHT)
	released(box)
	press(box, { CTRL, BACK }, BACK)
	assert(box.text == "foo bar " and box.pos == 8)
end)

scenario("only the box that has the keyboard is word-wise", function()
	local other = newBox("one two")
	other.focused = false
	local box = newBox("foo bar")
	frame(box, {})
	held = { [CTRL] = true, [BACK] = true }
	WordKeys.poll(box, other)
	eventKey = BACK
	other.javaObject.onKeyBack()
	assert(other.text == "one tw" and other.pos == 6)
end)

scenario("an edit made by the program under Ctrl is left as it is", function()
	local box = newBox("foo bar")
	frame(box, {})
	held = { [CTRL] = true }
	eventKey = nil
	box.text, box.pos, box.anchor = "foo ba", 6, 6
	box:onTextChange()
	assert(box.text == "foo ba")
end)

-- Reviewer scenarios: each must leave the game's one-character step alone.

scenario("a one-character mouse selection first seen with the button down", function()
	local box = newBox("foo bar baz")
	frame(box, {})
	-- The drag selects the z: caret 10, anchor 11, button down when the next poll looks.
	frame(box, {}, nil, nil, function()
		box.pos = 10
		mouseDown = true
	end)
	frame(box, {})
	mouseDown = false
	released(box)
	press(box, { CTRL, BACK }, BACK)
	-- Java removed the selected z; nothing more may go.
	assert(box.text == "foo bar ba" and box.pos == 10, box.text)
end)

scenario("a Shift press that fits between two polls", function()
	local box = newBox("foo bar baz")
	frame(box, {})
	-- Shift+Left is pressed and released entirely between polls (anchor 11, caret 10); the next
	-- poll comes 200 ms later and sees only that the caret moved.
	frame(box, {}, nil, nil, function()
		box.pos = 10
	end)
	frame(box, {}, nil, 200)
	press(box, { CTRL, BACK }, BACK)
	assert(box.text == "foo bar ba" and box.pos == 10, box.text)
end)

scenario("Ctrl released before the Backspace is handled", function()
	local box = newBox("foo bar baz")
	frame(box, {})
	frame(box, { CTRL, BACK }, nil)
	-- Ctrl goes up after the poll, before the key is delivered.
	held = { [BACK] = true }
	eventKey = BACK
	box.javaObject.onKeyBack()
	assert(box.text == "foo bar ba" and box.pos == 10, box.text)
end)

scenario("history recall in the same drain as Ctrl+Backspace", function()
	-- The cached text is "/say foo ." and the recalled one "/say foo x": one character removed
	-- from either leaves the same "/say foo ", which a stale snapshot would take for proof.
	local box = newBox("/say foo .")
	frame(box, {})
	frame(box, { CTRL, BACK }, { BACK }, nil, function()
		box:setText("/say foo x")
	end)
	assert(box.text == "/say foo " and box.pos == 9, box.text)
end)

scenario("Ctrl+Left then Ctrl+Backspace in one drain", function()
	local box = newBox("foo bar baz")
	frame(box, {})
	frame(box, { CTRL, LEFT, BACK }, { LEFT, BACK })
	frame(box, { CTRL, LEFT, BACK })
	-- The game stepped Left (caret 10) and then removed the a before it. Neither is a proven
	-- word step, so both stay as the game did them.
	assert(box.text == "foo bar bz" and box.pos == 9, box.text .. " " .. box.pos)
end)

scenario("opposite arrows in one drain", function()
	local box = newBox("foo bar baz", 7)
	frame(box, {})
	frame(box, { CTRL, LEFT, RIGHT }, { LEFT, LEFT, RIGHT })
	frame(box, { CTRL, LEFT, RIGHT })
	-- Net one step left (caret 6); which events made it is not known, so it stays.
	assert(box.pos == 6, box.pos)
end)

scenario("Shift released before the carry", function()
	local box = newBox("foo bar baz")
	frame(box, {})
	frame(box, { CTRL, SHIFT, LEFT }, { LEFT })
	-- Shift is up when the next poll would carry the caret on: Java's own steps would then
	-- drop the anchor, so the game's one-character extension stays.
	frame(box, { CTRL, LEFT })
	assert(box.pos == 10 and box.anchor == 11, box.pos .. "/" .. box.anchor)
end)

scenario("a poll with no box focused reads no keys", function()
	local box = newBox("foo bar")
	box.focused = false
	frame(box, {})
	keyReads = 0
	frame(box, {})
	assert(keyReads == 0, keyReads)
end)

if #failures > 0 then
	error(#failures .. " scenario(s) failed:\n" .. table.concat(failures, "\n"))
end
