-- Word-wise editing for the chat's text boxes, as pure functions over a string
-- and a caret position. The game's text box moves and deletes one character per
-- key and knows nothing of Ctrl; the UI side (UI/WordKeys.lua) lets the game
-- take its one-character step and then completes it to a whole word with the
-- answers below.
--
-- A caret position counts characters before the caret (0 is the start, #text
-- the end), as the text box's own getCursorPos does. A word is a run of
-- letters, digits and underscores (a letter outside ASCII counts, so accented
-- and non-Latin words stay whole; non-ASCII spaces and punctuation do not) with
-- an apostrophe between two of them ("don't"). Every other run, spaces and
-- punctuation alike, is a gap.
-- That makes a name such as `Lab [50%] Friend` three words, and `"Bob Smith"`
-- two with the quotes in the gaps.
local Words = {}

-- Word work is bounded: text longer than this, or a word longer than MAX_WORD, is left to the
-- game's one-character steps (a paste can make a text box far longer than typing allows).
Words.MAX_TEXT = 2000
Words.MAX_WORD = 256

-- Characters above ASCII that separate words: no-break space and the Latin-1 punctuation
-- and symbols (but not the letters among them), general punctuation and spaces
-- (U+2000-U+206F), supplemental punctuation and CJK symbols and punctuation (but not the
-- letters among them: the iteration marks U+3005-3007, the numerals U+3021-3029, the kana
-- repeat marks U+3031-3035 and U+3038-303C). Every other character above ASCII is a letter,
-- so accented and non-Latin words stay whole.
local function separator(byte)
	if byte >= 0x3000 and byte <= 0x303F then
		return not (
			(byte >= 0x3005 and byte <= 0x3007)
			or (byte >= 0x3021 and byte <= 0x3029)
			or (byte >= 0x3031 and byte <= 0x3035)
			or (byte >= 0x3038 and byte <= 0x303C)
		)
	end
	return (byte >= 0xA0 and byte <= 0xBF and byte ~= 0xAA and byte ~= 0xB5 and byte ~= 0xBA)
		or byte == 0xD7
		or byte == 0xF7
		or (byte >= 0x2000 and byte <= 0x206F)
		or (byte >= 0x2E00 and byte <= 0x2E7F)
end

local function plain(byte)
	return byte ~= nil
		and (
			(byte >= 48 and byte <= 57)
			or (byte >= 65 and byte <= 90)
			or (byte >= 97 and byte <= 122)
			or byte == 95
			or (byte >= 128 and not separator(byte))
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

-- Whether a selection may exist when a box is first looked at after getting the keyboard:
-- unless the text is empty it may (focusing keeps the selection, and a click, Ctrl+A or Shift
-- may have made one), except when the caller just set the caret itself (`collapsed`), which
-- leaves none. Any selection evidence seen on that look counts either way.
function Words.unsureAtFirstLook(text, collapsed, input)
	if input.shiftAny or input.mouse or (input.ctrlAny and input.selectKey) then
		return true
	end
	return text ~= "" and not collapsed
end

-- Watching one box between frames. `rec` is that box's record: the text and caret
-- last seen, and `unsure`, whether a selection may exist. The game keeps the
-- selection's far end private, so a selection is ruled out only when nothing that
-- could make one was possible: unsure turns on when Shift, the left mouse button
-- or Ctrl+A was seen down, when the caret moved in a gap between looks too long to
-- rule out a press that came and went unseen (`input.gap`), and when the text was
-- replaced without the box's change notice. Only an edit through the box's own key
-- handling (its change notice) turns it off.
--
-- `input`: left, right, mouse, selectKey and ctrlAny say a key or the button was down
-- now or at the last look; shiftAny that Shift was (by any reading of it); ctrl that
-- Ctrl was down at this look and the two before (so it was down before the press
-- being looked at, which the game delivered after the previous look); shiftAll the same
-- for Shift as the text box's own steps read it; gap that the looks were too far apart
-- to be sure no press fell between them.
--
-- When the caret has moved under Ctrl and exactly one arrow key, with the text the
-- same, the game took that many single-character steps for Ctrl+Left or
-- Ctrl+Right; this returns the position that many whole words away (the caret is
-- then taken to be there, and the caller moves it). Otherwise nil, and the game's
-- steps stand: with both arrows seen (opposite steps in one go), Ctrl+A or the
-- mouse involved, any gap between looks, Shift not held throughout (the native steps
-- keep a selection's anchor only then, and extend one only then), or a text or word
-- longer than the bounds.
function Words.observe(rec, text, pos, input)
	local oldText, oldPos = rec.text, rec.pos
	rec.text, rec.pos = text, pos
	if oldText == nil then
		return nil
	end
	if input.shiftAny or input.mouse or (input.ctrlAny and input.selectKey) then
		rec.unsure = true
	end
	if text ~= oldText then
		rec.unsure = true
		return nil
	end
	if pos == oldPos then
		return nil
	end
	if input.gap then
		rec.unsure = true
		return nil
	end
	if not input.ctrl or input.mouse or input.selectKey or #text > Words.MAX_TEXT then
		return nil
	end
	local arrow, other = input.right, input.left
	local dir = 1
	if pos < oldPos then
		arrow, other, dir = input.left, input.right, -1
	end
	if not arrow or other then
		return nil
	end
	if input.shiftAny and not input.shiftAll then
		return nil
	end
	local target = Words.step(text, oldPos, dir, math.abs(pos - oldPos))
	if target == pos or math.abs(target - pos) > Words.MAX_WORD then
		return nil
	end
	rec.pos = target
	return target
end

-- After the game deleted one character under Ctrl with Backspace (dir < 0) or Delete
-- (dir > 0): the text and caret with the whole word gone, and how many more characters
-- that is, or nil to leave the game's deletion as it is. `after` and `pos` are what the
-- box holds now; `rec` holds what it held before the key. Only a deletion that is provably
-- that one character is extended: the box held a snapshot (nothing replaced it behind our
-- back), no selection may exist, and `after` is exactly the snapshot minus the character on
-- the key's side of the snapshot's caret, with the caret where that leaves it. Anything
-- else (a selection went, a caret move came first in the same go, the text was replaced) is
-- not, nor a text or word beyond the bounds.
function Words.deletion(rec, after, pos, dir)
	local before, caret = rec.text, rec.pos
	if rec.unsure or before == nil or caret == nil or #before > Words.MAX_TEXT then
		return nil
	end
	local cut, to
	if dir < 0 then
		if caret < 1 or pos ~= caret - 1 then
			return nil
		end
		cut, to = caret - 1, Words.left(before, caret)
	else
		if caret >= #before or pos ~= caret then
			return nil
		end
		cut, to = caret, Words.right(before, caret)
	end
	if string.sub(before, 1, cut) .. string.sub(before, cut + 2) ~= after then
		return nil
	end
	local text
	if dir < 0 then
		if to >= cut then
			return nil
		end
		text = string.sub(before, 1, to) .. string.sub(before, caret + 1)
		pos = to
	else
		if to <= cut + 1 then
			return nil
		end
		text = string.sub(before, 1, caret) .. string.sub(before, to + 1)
		pos = caret
	end
	if #after - #text > Words.MAX_WORD then
		return nil
	end
	return text, pos, #after - #text
end

return Words
