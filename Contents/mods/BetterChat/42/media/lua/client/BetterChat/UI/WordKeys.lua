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
--             an arrow key was n key events, and the caret is carried on to n words with
--             the text box's own Left and Right steps, so Shift keeps the selection's
--             anchor exactly as the game does.
--   deleting  the game tells the box's onTextChange after each deletion, once per key
--             event, so there the extra characters of the word are deleted at once with the
--             text box's own Backspace and Delete.
--
-- Nothing here moves focus or reaches the game; the composer's edge hop ignores Ctrl.
local Words = require("BetterChat/Words")

local WordKeys = {}

local KEY_BACK, KEY_DELETE = 14, 211

-- What was held at the last look, so a flag also counts a key held since the frame before.
local last = { ctrl = false, shift = false, mouse = false, selectKey = false }
-- The flags handed to Words.observe, reused every frame.
local input = { ctrl = false, shift = false, mouse = false, mousePrev = false, selectKey = false }

local function held(key)
	return Keyboard.isKeyDown(key)
end

-- The key of the event the game is delivering right now (the event queue is the game's: only
-- the event being handled is visible, and only from inside its handling; before any event
-- has been read the game throws, and a build without the call gives nil).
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

-- A deletion by the game: under Ctrl, a Backspace or Delete that removed one character
-- extends to the word.
local function afterChange(entry, rec)
	if rec.busy then
		return
	end
	local before = rec.text
	local after = entry:getInternalText() or ""
	local pos = entry:getCursorPos()
	local extra, dir
	if before and (ctrlDown() or last.ctrl) then
		local key = eventKey()
		if key == KEY_BACK then
			dir = -1
		elseif key == KEY_DELETE then
			dir = 1
		end
		if dir then
			extra = Words.deletion(rec, before, after, pos, dir)
		end
	end
	rec.text, rec.pos, rec.sel = after, pos, false
	if extra and extra > 0 then
		rec.busy = true
		local ok = pcall(eraseMore, entry, dir, extra)
		rec.busy = false
		rec.text, rec.pos = entry:getInternalText() or "", entry:getCursorPos()
		if not ok then
			rec.text = nil
		end
	end
end

-- Listen to the box's own change notice, wrapping whatever handler it has. Called every
-- frame (a cheap comparison): whoever sets the handler later is wrapped again.
local function listen(entry, rec)
	if rec.hook and entry.onTextChange == rec.hook then
		return
	end
	local previous = entry.onTextChange
	local hook = function(self, ...)
		if previous then
			previous(self, ...)
		end
		afterChange(entry, rec)
	end
	rec.hook = hook
	entry.onTextChange = hook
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

local function watch(entry)
	if not entry then
		return
	end
	local rec = entry.bcWords
	if not rec then
		rec = {}
		entry.bcWords = rec
	end
	listen(entry, rec)
	if not entry:isFocused() then
		-- Not watched while unfocused: what it holds is only looked at again from the
		-- frame it gets the keyboard.
		rec.text = nil
		return
	end
	local target = Words.observe(rec, entry:getInternalText() or "", entry:getCursorPos(), input)
	if target then
		carryTo(entry, target)
		rec.text, rec.pos = entry:getInternalText() or "", entry:getCursorPos()
	end
end

-- Once per rendered frame, after the composer has settled which box has the keyboard.
-- Any of the boxes may be nil (the name box is hidden outside whispers, the picker's search
-- box exists only while the picker is open).
function WordKeys.poll(message, name, search)
	local ctrl = ctrlDown()
	local shift = held(Keyboard.KEY_LSHIFT) or held(Keyboard.KEY_RSHIFT)
	local mouse = isMouseButtonDown(0)
	local selectKey = held(Keyboard.KEY_A)
	input.ctrl = ctrl or last.ctrl
	input.shift = shift or last.shift
	input.mouse = mouse
	input.mousePrev = last.mouse
	input.selectKey = selectKey or last.selectKey
	last.ctrl, last.shift, last.mouse, last.selectKey = ctrl, shift, mouse, selectKey
	watch(message)
	watch(name)
	watch(search)
end

return WordKeys
