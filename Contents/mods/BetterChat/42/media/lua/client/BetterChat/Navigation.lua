-- Keyboard navigation over the composer's boxes and streams, as pure
-- functions over plain tables. The widgets own focus and caret state; these
-- only say where a key should lead.
local N = {}

-- The box after (dir > 0) or before (dir < 0) `current` in `boxes`, or nil at
-- either end. Unknown `current` yields nil.
function N.neighbour(boxes, current, dir)
	for i, box in ipairs(boxes) do
		if box == current then
			return boxes[i + (dir < 0 and -1 or 1)]
		end
	end
	return nil
end

-- The next available stream above or below `current` (Up and Down). Entries
-- are { id, label, available }. The list does not wrap: the ends stay put and
-- unavailable streams are skipped. Returns the id, or nil when there is none.
function N.step(streams, current, dir)
	local at = 0
	for i, s in ipairs(streams) do
		if s.id == current then
			at = i
		end
	end
	local step = dir < 0 and -1 or 1
	local i = at + step
	if at == 0 then
		i = step > 0 and 1 or #streams
	end
	while i >= 1 and i <= #streams do
		if streams[i].available then
			return streams[i].id
		end
		i = i + step
	end
	return nil
end

local function startsWith(text, c)
	return string.lower(string.sub(text, 1, #c)) == c
end

-- The stream a typed letter selects: among available streams whose label (or
-- any other name in `names`, such as the command word "yell" for the stream
-- labelled "Shout") starts with it, case-insensitively, the one after
-- `current`, wrapping back to the first; the first when `current` is not
-- among them. nil when no available stream matches.
function N.letter(streams, current, char)
	local c = string.lower(char or "")
	if c == "" then
		return nil
	end
	local matches = {}
	for _, s in ipairs(streams) do
		local hit = s.available and startsWith(s.label, c)
		if s.available and not hit then
			for _, name in ipairs(s.names or {}) do
				hit = hit or startsWith(name, c)
			end
		end
		if hit then
			matches[#matches + 1] = s.id
		end
	end
	if #matches == 0 then
		return nil
	end
	for i, id in ipairs(matches) do
		if id == current then
			return matches[i % #matches + 1]
		end
	end
	return matches[1]
end

-- Whether a left click hands the keyboard back to the game. The game itself
-- lets go of the chat only for a click on open ground: a click on any of its
-- panels (inventory, hotbar, another window) leaves the chat holding the keys,
-- so the player cannot move. `t` is { focused (the chat has the keyboard),
-- pressed (the left button went down this frame), overChat (the pointer is on
-- the chat window), overOwn (on one of the chat's own menus or windows: they
-- take the click themselves), menuOpen (a context menu is open: the click picks
-- from it) }.
function N.releasesOnClick(t)
	return t.focused == true and t.pressed == true and not t.overChat and not t.overOwn and not t.menuOpen
end

return N
