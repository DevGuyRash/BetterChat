-- Ctrl+Left, Ctrl+Right, Ctrl+Backspace and Ctrl+Delete in the composer's text boxes
-- (the message box, the name box and the picker's search box), with Shift extending the
-- selection by words.
--
-- The game's text box takes those keys one character at a time and ignores Ctrl; Lua cannot
-- replace its key handling, only act around it. So the game's step is allowed to happen and
-- is then completed to a whole word from the state it left (BetterChat/Words.lua says where
-- the word ends), which composes with the game's own key repeat: every key event the game
-- delivers, repeats included, becomes exactly one word step.
--
--   moving    the game delivers its keys after the frame that drew before them, so the
--             caret is compared with last frame's; a move of n characters under Ctrl and
--             one arrow key was n key events, and the caret is carried on to n words with
--             the text box's own Left and Right steps (with Shift held at both looks, so
--             the selection's anchor survives exactly as the game keeps it).
--   deleting  the game tells the box's onTextChange after each deletion, once per key
--             event. Under Ctrl, a deletion that is provably one character at the caret is
--             replaced by the deletion of the whole word: the final text and caret are set
--             once and the box's own handler then runs once, on that final text.
--
-- One rule decides every doubt: whenever the mod cannot prove what just happened, it adds
-- nothing and the key stays the game's one-character step. Over-deleting a draft is never
-- acceptable; an occasional one-character step instead of a word is.
--
-- Nothing here moves focus or reaches the game; the composer's edge hop ignores Ctrl.
local Words = require("BetterChat/Words")

local WordKeys = {}

local KEY_BACK, KEY_DELETE = 14, 211

-- Two looks further apart than this (milliseconds) could have a whole key press, down and
-- up, fall between them unseen; no ordinary tap is shorter. The lab holds every key for
-- seconds and sets this high, since a hold cannot hide in a gap.
WordKeys.gapLimitMs = 45

-- What was down at the last look, and when that was.
local last = { ctrl = false, shift = false, mouse = false, selectKey = false, left = false, right = false }
local lastAt = nil
-- The flags handed to Words.observe, reused every frame.
local input = {
	ctrl = false,
	left = false,
	right = false,
	mouse = false,
	selectKey = false,
	shiftNow = false,
	shiftLast = false,
	gap = false,
}

local function held(key)
	return Keyboard.isKeyDown(key)
end

-- The key of the event the game is delivering right now (the event queue is the game's: only
-- the event being handled is visible, and only from inside its handling; the game keeps
-- returning the last one afterwards, and throws before any has been read).
local function eventKey()
	local ok, key = pcall(Keyboard.getEventKey)
	if ok then
		return key
	end
	return nil
end

local function ctrlDown()
	return held(Keyboard.KEY_LCONTROL) or held(Keyboard.KEY_RCONTROL)
end

-- Remember what the box holds now. `unsure` says whether a selection may exist.
local function remember(entry, rec, unsure)
	rec.text, rec.pos = entry:getInternalText() or "", entry:getCursorPos()
	rec.unsure = unsure
end

-- The box's change notice, after the game's own key handling changed its text. Under Ctrl
-- (read now, not at the last look) a Backspace or Delete that is provably one character
-- at the caret becomes the deletion of the word; the box's handler then runs once.
local function onChange(entry, rec, previous, self, ...)
	local text, pos
	if ctrlDown() and not isMouseButtonDown(0) and entry:isFocused() then
		local key = eventKey()
		local dir = (key == KEY_BACK and -1) or (key == KEY_DELETE and 1) or nil
		if dir then
			text, pos = Words.deletion(rec, entry:getInternalText() or "", entry:getCursorPos(), dir)
		end
	end
	if text then
		-- One set instead of a chain of per-character deletions; setting the caret leaves
		-- no selection behind.
		entry.javaObject:SetText(text)
		entry.javaObject:setCursorPos(pos)
	end
	rec.setCalled = false
	if previous then
		previous(self, ...)
	end
	-- An edit through the game's own key handling leaves no selection; text that was
	-- replaced by the handler itself is not known to.
	remember(entry, rec, rec.setCalled)
	rec.setCalled = false
end

-- Listen to the box's own change notice, wrapping whatever handler it has, and note the
-- calls that replace its text or caret from Lua (the game's SetText gives no notice; a
-- vanilla history recall is one). Called every frame (a cheap comparison): whoever sets a
-- handler later is wrapped again.
local function listen(entry, rec)
	if rec.hook and entry.onTextChange == rec.hook then
		return
	end
	local previous = entry.onTextChange
	local hook = function(self, ...)
		onChange(entry, rec, previous, self, ...)
	end
	rec.hook = hook
	entry.onTextChange = hook
	if not rec.setter then
		local setText, setCursorPos = entry.setText, entry.setCursorPos
		rec.setter = true
		entry.setText = function(self, ...)
			rec.text, rec.setCalled = nil, true
			return setText(self, ...)
		end
		entry.setCursorPos = function(self, ...)
			local result = setCursorPos(self, ...)
			-- Setting the caret collapses any selection.
			if rec.text ~= nil then
				rec.pos, rec.unsure = entry:getCursorPos(), false
			end
			return result
		end
	end
end

-- Move the caret to `target` with the text box's own arrow steps.
local function carryTo(entry, target)
	local java = entry.javaObject
	local pos = entry:getCursorPos()
	local move = java.onKeyRight
	if target < pos then
		move = java.onKeyLeft
	end
	if not move then
		return
	end
	for _ = 1, math.abs(target - pos) do
		move(java)
	end
end

local function watch(entry, rec)
	local text, pos = entry:getInternalText() or "", entry:getCursorPos()
	if rec.text == nil then
		-- First look since the box got the keyboard, or since its text was replaced.
		rec.text, rec.pos = text, pos
		rec.unsure = rec.unsure or rec.setCalled == true
		rec.setCalled = false
		return
	end
	local target = Words.observe(rec, text, pos, input)
	if target then
		carryTo(entry, target)
		rec.text, rec.pos = entry:getInternalText() or "", entry:getCursorPos()
	end
end

local function recordOf(entry)
	local rec = entry.bcWords
	if not rec then
		rec = { unsure = false }
		entry.bcWords = rec
	end
	return rec
end

-- Hook an entry and drop what is remembered of it while it has no keyboard. Returns whether
-- it has the keyboard.
local function look(entry)
	if not entry then
		return false
	end
	local rec = recordOf(entry)
	listen(entry, rec)
	if entry:isFocused() then
		return true
	end
	if rec.text ~= nil then
		-- Not watched while unfocused: it is looked at afresh from the frame it gets the
		-- keyboard.
		rec.text, rec.unsure = nil, false
	end
	return false
end

-- Once per rendered frame, after the composer has settled which box has the keyboard.
-- Any of the boxes may be nil (the name box is hidden outside whispers, the picker's search
-- box exists only while the picker is open). With no box focused nothing else is read.
function WordKeys.poll(message, name, search)
	local a, b, c = look(message), look(name), look(search)
	if not (a or b or c) then
		lastAt = nil
		return
	end
	local now = getTimestampMs()
	local ctrl = ctrlDown()
	local shift = held(Keyboard.KEY_LSHIFT) or held(Keyboard.KEY_RSHIFT)
	local mouse = isMouseButtonDown(0)
	local selectKey = held(Keyboard.KEY_A)
	local left, right = held(Keyboard.KEY_LEFT), held(Keyboard.KEY_RIGHT)
	input.ctrl = ctrl or last.ctrl
	input.left = left or last.left
	input.right = right or last.right
	input.mouse = mouse or last.mouse
	input.selectKey = selectKey or last.selectKey
	input.shiftNow, input.shiftLast = shift, last.shift
	input.gap = lastAt == nil or now - lastAt > WordKeys.gapLimitMs
	last.ctrl, last.shift, last.mouse, last.selectKey, last.left, last.right =
		ctrl, shift, mouse, selectKey, left, right
	lastAt = now
	if a then
		watch(message, message.bcWords)
	end
	if b then
		watch(name, name.bcWords)
	end
	if c then
		watch(search, search.bcWords)
	end
end

return WordKeys
