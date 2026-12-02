local Wire = require("BetterChat/Bridge/Wire")
local Utf8 = require("BetterChat/Bridge/Utf8")
local Text = {}

local probeOk, probe = pcall(string.char, 256)
local utf16 = probeOk and string.byte(probe, 1) == 256

local function appendCodePoint(result, code)
	if code < 128 then
		result[#result + 1] = string.char(code)
	elseif code < 2048 then
		result[#result + 1] = string.char(192 + math.floor(code / 64), 128 + code % 64)
	elseif code < 65536 then
		result[#result + 1] =
			string.char(224 + math.floor(code / 4096), 128 + math.floor(code / 64) % 64, 128 + code % 64)
	else
		result[#result + 1] = string.char(
			240 + math.floor(code / 262144),
			128 + math.floor(code / 4096) % 64,
			128 + math.floor(code / 64) % 64,
			128 + code % 64
		)
	end
end

function Text.fromUnits(units, maximum)
	if type(units) ~= "table" or #units > (maximum or Wire.MAX_FIELD_BYTES) then
		return nil, "text_limit"
	end
	local result, index = {}, 1
	while index <= #units do
		local code = units[index]
		if type(code) ~= "number" or code < 0 or code > 65535 or code ~= math.floor(code) then
			return nil, "invalid_unicode"
		end
		if code >= 55296 and code <= 56319 then
			local low = units[index + 1]
			if type(low) ~= "number" or low < 56320 or low > 57343 or low ~= math.floor(low) then
				return nil, "invalid_unicode"
			end
			code = 65536 + (code - 55296) * 1024 + low - 56320
			index = index + 1
		elseif code >= 56320 and code <= 57343 then
			return nil, "invalid_unicode"
		end
		appendCodePoint(result, code)
		index = index + 1
	end
	local bytes = table.concat(result)
	if #bytes > (maximum or Wire.MAX_FIELD_BYTES) then
		return nil, "text_limit"
	end
	return bytes
end

function Text.toUnits(bytes, maximum)
	if type(bytes) ~= "string" or #bytes > (maximum or Wire.MAX_FIELD_BYTES) then
		return nil, "text_limit"
	end
	local units = Utf8.decode(bytes, false)
	if not units then
		return nil, "invalid_unicode"
	end
	return units
end

function Text.fromGame(value, maximum)
	maximum = maximum or Wire.MAX_FIELD_BYTES
	if type(value) ~= "string" or #value > maximum then
		return nil, "text_limit"
	end
	if not string.find(value, "[^%z\1-\127]") then
		return value
	end
	if not utf16 then
		if not Wire.validUtf8(value) then
			return nil, "invalid_unicode"
		end
		return value
	end
	local units = {}
	for index = 1, #value do
		units[index] = string.byte(value, index)
	end
	return Text.fromUnits(units, maximum)
end

function Text.toGame(bytes, maximum)
	if type(bytes) ~= "string" or #bytes > (maximum or Wire.MAX_FIELD_BYTES) then
		return nil, "text_limit"
	end
	if string.find(bytes, "^[\1-\127%z]*$") then
		return bytes
	end
	if not utf16 then
		if Utf8.valid(bytes) then
			return bytes
		end
		return nil, "invalid_unicode"
	end
	local characters = Utf8.decode(bytes, true)
	if not characters then
		return nil, "invalid_unicode"
	end
	return table.concat(characters)
end

function Text.runtime()
	return utf16 and "utf16" or "bytes"
end

return Text
