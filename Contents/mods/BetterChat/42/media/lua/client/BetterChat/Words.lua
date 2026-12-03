-- Word-wise editing for the chat's text boxes, as pure functions over a string
-- and a caret position. The game's text box moves and deletes one character per
-- key and knows nothing of Ctrl; the UI side (UI/WordKeys.lua) lets the game
-- take its one-character step and then completes it to a whole word with the
-- answers below.
--
-- A caret position counts characters before the caret (0 is the start, #text
-- the end), as the text box's own getCursorPos does. A word is a run of
-- letters, digits and underscores (anything outside ASCII counts as a letter,
-- so accented and non-Latin words stay whole) with an apostrophe between two
-- of them ("don't"). Every other run, spaces and punctuation alike, is a gap.
-- That makes a name such as `Lab [50%] Friend` three words, and `"Bob Smith"`
-- two with the quotes in the gaps.
local Words = {}

local function plain(byte)
	return byte ~= nil
		and (
			(byte >= 48 and byte <= 57)
			or (byte >= 65 and byte <= 90)
			or (byte >= 97 and byte <= 122)
			or byte == 95
			or byte >= 128
		)
end

-- Whether the character at 1-based index `i` belongs to a word.
local function isWord(text, i)
	local byte = string.byte(text, i)
	if byte == 39 then
		return plain(string.byte(text, i - 1)) and plain(string.byte(text, i + 1))
	end
	return plain(byte)
end

-- The caret position after Ctrl+Left: the start of the word at or before the
-- caret (gaps are skipped first).
function Words.left(text, pos)
	local i = pos
	while i > 0 and not isWord(text, i) do
		i = i - 1
	end
	while i > 0 and isWord(text, i) do
		i = i - 1
	end
	return i
end

-- The caret position after Ctrl+Right: the end of the word at or after the
-- caret (gaps are skipped first).
function Words.right(text, pos)
	local n = #text
	local i = pos
	while i < n and not isWord(text, i + 1) do
		i = i + 1
	end
	while i < n and isWord(text, i + 1) do
		i = i + 1
	end
	return i
end

-- `count` word steps from `pos`, left (dir < 0) or right.
function Words.step(text, pos, dir, count)
	local move = dir < 0 and Words.left or Words.right
	for _ = 1, count do
		local nextPos = move(text, pos)
		if nextPos == pos then
			break
		end
		pos = nextPos
	end
	return pos
end

-- Watching one box between frames. `rec` is that box's record: the text and
-- caret last seen, and whether a selection may exist (the game keeps the
-- selection's far end private, so this is inferred from what moved it).
-- `input` says what was held: ctrl, shift, mouse (the left button is down),
-- mousePrev (it was down at the last look too) and selectKey (A). Each key flag
-- counts a key held now or at the last look, since the game delivers a key
-- press after the frame that drew before it.
--
-- When the caret has moved with Ctrl held and the text is the same, the game
-- took that many single-character steps for Ctrl+Left or Ctrl+Right (the arrow
-- is not looked for: at a low frame rate it can be up again by the next look,
-- and Ctrl+Home and Ctrl+End, which end at an edge either way, come out the
-- same). This returns the position that many whole words away (the caret is
-- then taken to be there, and the caller moves it); otherwise nil.
function Words.observe(rec, text, pos, input)
	local oldText, oldPos = rec.text, rec.pos
	rec.text, rec.pos = text, pos
	if oldText == nil then
		rec.sel = false
		return nil
	end
	if text ~= oldText then
		-- Every edit leaves the caret alone at its place.
		rec.sel = false
		return nil
	end
	if pos == oldPos then
		return nil
	end
	if input.ctrl and input.selectKey then
		-- Ctrl+A selects everything.
		rec.sel = true
		return nil
	end
	if input.ctrl and not input.mouse then
		local dir = pos < oldPos and -1 or 1
		local target = Words.step(text, oldPos, dir, math.abs(pos - oldPos))
		rec.sel = input.shift == true
		if target ~= pos then
			rec.pos = target
			return target
		end
		return nil
	end
	if input.shift then
		rec.sel = true
	elseif input.mouse then
		-- A press places the caret; moving with the button already down drags.
		rec.sel = input.mousePrev == true
	else
		rec.sel = false
	end
	return nil
end

-- How many more characters to delete after the game deleted one under Ctrl
-- with Backspace (dir < 0) or Delete (dir > 0), so that the whole word goes.
-- `before` and `after` are the text either side of the game's deletion and
-- `pos` the caret after it. nil leaves the game's deletion alone: it was not a
-- single character at the caret (a selection went, or the text changed some
-- other way), or a selection may have held that one character.
function Words.deletion(rec, before, after, pos, dir)
	if rec.sel or #before - #after ~= 1 then
		return nil
	end
	if string.sub(before, 1, pos) .. string.sub(before, pos + 2) ~= after then
		return nil
	end
	if dir < 0 then
		return pos - Words.left(before, pos + 1)
	end
	return Words.right(before, pos) - pos - 1
end

return Words
