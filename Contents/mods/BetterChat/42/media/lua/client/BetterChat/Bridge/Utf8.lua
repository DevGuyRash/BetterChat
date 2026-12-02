local Utf8 = {}

-- Each row maps the next byte to the required continuation state. Missing
-- entries reject overlong encodings, surrogates, or values above U+10FFFF.
local start, one, two, three = {}, {}, {}, {}
local e0, ed, f0, f4 = {}, {}, {}, {}
local function allow(row, low, high, nextRow)
	for byte = low, high do
		row[byte] = nextRow
	end
end
allow(start, 0, 127, start)
allow(start, 194, 223, one)
allow(start, 225, 236, two)
allow(start, 238, 239, two)
allow(start, 241, 243, three)
start[224], start[237], start[240], start[244] = e0, ed, f0, f4
allow(e0, 160, 191, one)
allow(ed, 128, 159, one)
allow(f0, 144, 191, two)
allow(f4, 128, 143, two)
allow(three, 128, 191, two)
allow(two, 128, 191, one)
allow(one, 128, 191, start)
Utf8.start = start

function Utf8.valid(value)
	if type(value) ~= "string" then
		return false
	end
	if string.find(value, "^[\1-\127%z]*$") then
		return true
	end
	local state = start
	local tail = #value - #value % 4
	for i = 1, tail, 4 do
		local a, b, c, d = string.byte(value, i, i + 3)
		state = state[a]
		state = state and state[b]
		state = state and state[c]
		state = state and state[d]
		if not state then
			return false
		end
	end
	for i = tail + 1, #value do
		state = state and state[string.byte(value, i)]
	end
	return state == start
end

function Utf8.decode(value, asCharacters)
	local state, code, units = start, 0, {}
	for i = 1, #value do
		local byte = string.byte(value, i)
		local nextState = state[byte]
		if not nextState then
			return nil
		end
		if state ~= start then
			code = code * 64 + byte - 128
		elseif byte < 128 then
			code = byte
		elseif byte < 224 then
			code = byte - 192
		elseif byte < 240 then
			code = byte - 224
		else
			code = byte - 240
		end
		state = nextState
		if state == start then
			if code >= 65536 then
				code = code - 65536
				local high = 55296 + math.floor(code / 1024)
				units[#units + 1] = asCharacters and string.char(high) or high
				code = 56320 + code % 1024
			end
			units[#units + 1] = asCharacters and string.char(code) or code
		end
	end
	if state == start then
		return units
	end
end

return Utf8
