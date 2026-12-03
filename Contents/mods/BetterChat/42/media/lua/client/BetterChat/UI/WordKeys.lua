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
--             the text box's own Left and Right steps.
--   deleting  the game tells the box's onTextChange after each deletion, once per key
--             event. Under Ctrl, a deletion that is provably one character at the caret is
--             completed to the whole word with the text box's own Backspace or Delete, the
--             box's handler muted for those steps and run once afterwards, so it sees the
--             final text exactly as it would after a plain native edit (the game's display
--             string lags the text by a frame; setting the text outright would change that).
--
-- One rule decides every doubt: whenever the mod cannot prove what just happened, it adds
-- nothing and the key stays the game's one-character step. Over-deleting a draft is never
-- acceptable; an occasional one-character step instead of a word is. What can be proved is
-- limited: the game's key queue is not visible to Lua (modifier presses are not delivered to
-- anything), so a modifier counts only if it was down at looks that bracket the key event, a
-- press that could fall unseen between two looks (frames longer than GAP_LIMIT_MS) rules the
-- evidence out, and a selection is assumed whenever one could exist.
--
-- Nothing here moves focus or reaches the game; the composer's edge hop ignores Ctrl.
local Words = require("BetterChat/Words")

local WordKeys = {}

local KEY_BACK, KEY_DELETE = 14, 211
local KEY_LSHIFT, KEY_RSHIFT = 42, 54

-- Two looks (or a look and a key event) further apart than this, in milliseconds, could have
-- a whole key press, down and up, fall between them unseen; no ordinary tap is shorter, so at
-- 22 frames a second or more Ctrl+arrows work, and below that they go one character.
local GAP_LIMIT_MS = 45

-- The clock the gap rule reads: the game's, except that the lab (whose frames take seconds, so
-- on the game's own clock every word key would fall back) can lend it one that counts 16 ms a
-- drawn frame, as a 60 fps game would see. Nothing else replaces it. It is not a limit: the 45
-- ms above is the same either way.
local clock = function()
	return getTimestampMs()
end
function WordKeys.setClock(fn)
	clock = fn or function()
		return getTimestampMs()
	end
end

-- What was down at the last two looks, whether the last look's gap was wide, when it was, and
-- whether Ctrl was down at it and the look before (the evidence a deletion can lean on).
local h1 =
	{ ctrl = false, shift = false, shiftRaw = false, mouse = false, selectKey = false, left = false, right = false }
local h2 = { ctrl = false, shiftRaw = false }
local lastAt, lastGap, ctrlTied = nil, true, false
-- The flags handed to Words.observe, reused every frame.
local input = {
	ctrl = false,
	ctrlAny = false,
	left = false,
	right = false,
	mouse = false,
	selectKey = false,
	shiftAny = false,
	shiftAll = false,
	gap = false,
}

local function held(key)
	return Keyboard.isKeyDown(key)
end

-- Shift as the text box's own arrow steps read it (the game's cached key state), or nil if
-- this build does not give it. Lua's live reading can differ from it by a frame.
local function shiftRaw()
	if GameKeyboard and GameKeyboard.isKeyDownRaw then
		return GameKeyboard.isKeyDownRaw(KEY_LSHIFT) or GameKeyboard.isKeyDownRaw(KEY_RSHIFT)
	end
	return nil
end

-- Shift by any reading: for deciding that a selection may exist.
local function shiftAny()
	return held(Keyboard.KEY_LSHIFT) or held(Keyboard.KEY_RSHIFT) or shiftRaw() == true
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

-- Whether a deletion arriving now may be extended, as far as the evidence goes: Ctrl was down
-- at the last two looks and still is, nothing was down that could select, and the last look
-- and now are close enough that no press can hide between them.
local function deletionEvidence(entry)
	if not (ctrlTied and ctrlDown() and entry:isFocused()) or lastGap or lastAt == nil then
		return false
	end
	if clock() - lastAt > GAP_LIMIT_MS then
		return false
	end
	return not (isMouseButtonDown(0) or shiftAny())
end

-- Take the game's Backspace or Delete `count` more times.
local function eraseMore(entry, dir, count)
	local java = entry.javaObject
	local erase = java.onKeyDelete
	if dir < 0 then
		erase = java.onKeyBack
	end
	if not erase then
		return
	end
	for _ = 1, count do
		erase(java)
	end
end

-- The box's change notice, after the game's own key handling changed its text. A Backspace
-- or Delete that is provably one character at the caret becomes the deletion of the word.
local function onChange(entry, rec, previous, self, ...)
	if rec.busy then
		-- A step of our own: the handler runs once, after the last of them.
		return
	end
	if rec.text ~= nil and deletionEvidence(entry) then
		local key = eventKey()
		local dir = (key == KEY_BACK and -1) or (key == KEY_DELETE and 1) or nil
		if dir then
			local _, _, extra = Words.deletion(rec, entry:getInternalText() or "", entry:getCursorPos(), dir)
			if extra then
				rec.busy = true
				pcall(eraseMore, entry, dir, extra)
				rec.busy = false
			end
		end
	end
	if previous then
		previous(self, ...)
	end
	-- An edit through the game's own key handling leaves no selection (the handler may have
	-- replaced the text; setting text leaves none either).
	remember(entry, rec, false)
	rec.collapsed = false
end

-- Listen to the box's own change notice, wrapping whatever handler it has, and note the
-- calls that replace its text or caret from Lua (the game's SetText gives no notice; a
-- vanilla history recall is one). Both leave no selection. Called every frame (a cheap
-- comparison): whoever sets a handler later is wrapped again.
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
			-- What the box holds is no longer what was remembered; the caller may follow it
			-- with an explicit caret, which is what gets remembered then.
			rec.text, rec.replaced = nil, true
			rec.collapsed = entry:isFocused()
			return setText(self, ...)
		end
		entry.setCursorPos = function(self, ...)
			local result = setCursorPos(self, ...)
			if entry:isFocused() then
				rec.collapsed = true
				if rec.replaced or rec.text ~= nil then
					-- Setting the caret collapses any selection: what the box holds now is
					-- known in full.
					remember(entry, rec, false)
				end
			end
			rec.replaced = false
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
		rec.unsure = Words.unsureAtFirstLook(text, rec.collapsed, input)
		rec.collapsed, rec.replaced = false, false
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
	rec.text, rec.unsure, rec.collapsed, rec.replaced = nil, false, false, false
	return false
end

-- Once per rendered frame, after the composer has settled which box has the keyboard.
-- Any of the boxes may be nil (the name box is hidden outside whispers, the picker's search
-- box exists only while the picker is open). With no box focused nothing else is read.
function WordKeys.poll(message, name, search)
	local a, b, c = look(message), look(name), look(search)
	if not (a or b or c) then
		lastAt = nil
		ctrlTied = false
		return
	end
	local now = clock()
	local ctrl = ctrlDown()
	local raw = shiftRaw()
	local shift = shiftAny()
	local mouse = isMouseButtonDown(0)
	local selectKey = held(Keyboard.KEY_A)
	local left, right = held(Keyboard.KEY_LEFT), held(Keyboard.KEY_RIGHT)
	local gap = lastAt == nil or now - lastAt > GAP_LIMIT_MS
	input.ctrl = ctrl and h1.ctrl and h2.ctrl and not gap
	input.ctrlAny = ctrl or h1.ctrl
	input.left = left or h1.left
	input.right = right or h1.right
	input.mouse = mouse or h1.mouse
	input.selectKey = selectKey or h1.selectKey
	input.shiftAny = shift or h1.shift
	input.shiftAll = raw == true and h1.shiftRaw and h2.shiftRaw
	-- The key events looked at now came in the two intervals since the look before last.
	input.gap = gap or lastGap
	-- What a deletion in this frame's key delivery may lean on.
	ctrlTied = ctrl and h1.ctrl
	lastGap, lastAt = gap, now
	h2.ctrl, h2.shiftRaw = h1.ctrl, h1.shiftRaw
	h1.ctrl, h1.shift, h1.shiftRaw, h1.mouse, h1.selectKey = ctrl, shift, raw == true, mouse, selectKey
	h1.left, h1.right = left, right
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
