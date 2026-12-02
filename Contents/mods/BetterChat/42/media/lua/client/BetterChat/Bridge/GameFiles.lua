local Wire = require("BetterChat/Bridge/Wire")

local GameFiles = {}
local names = {
	["outbox-0.log"] = true,
	["outbox-1.log"] = true,
	["control-0.log"] = true,
	["control-1.log"] = true,
}

local readable = { ["inbound.log"] = true, ["outbox-0.log"] = true, ["outbox-1.log"] = true }

local function scalar(reader, pieces, count)
	for _ = 1, count do
		local c = reader:read()
		if c == -1 then
			return false
		elseif c < 0 or c > 127 then
			return nil
		end
		pieces[#pieces + 1] = string.char(c)
	end
	return true
end

-- Read only from a marked window whose last captured character is LF.
-- The file may grow after EOF, so EOF alone cannot bound readLine.
local function lines(reader, pieces, size)
	local remaining = size
	for _ = 1, Wire.MAX_RECORDS + 2 do
		reader:mark(remaining + 1)
		local line = reader:readLine()
		if not string.find(line, "^[\1-\127%z]*$") then
			return false
		end
		-- Replay the exact delimiter. Java strips CR and LF from the line.
		reader:reset()
		reader:skip(#line)
		pieces[#pieces + 1] = line
		pieces[#pieces + 1] = string.char(reader:read())
		remaining = remaining - #line - 1
		if remaining == 0 then
			return true
		end
	end
	return scalar(reader, pieces, remaining)
end

local function readAscii(reader, limit)
	local pieces, remaining = {}, limit
	while remaining >= 4 do
		-- An unchecked UTF-16 unit can require up to four source bytes.
		-- Only validated ASCII counts one for one against the byte budget.
		local probe = math.min(8191, math.floor(remaining / 4))
		reader:mark(probe + 1)
		local size = reader:skip(probe)
		reader:reset()
		if size == 0 then
			return table.concat(pieces)
		end
		reader:skip(size - 1)
		local terminated = reader:read() == 10
		reader:reset()
		local ok
		if terminated then
			ok = lines(reader, pieces, size)
		else
			ok = scalar(reader, pieces, size)
		end
		if not ok then
			return nil, "invalid_frame"
		end
		if size < probe then
			return table.concat(pieces)
		end
		remaining = remaining - size
	end
	local full = scalar(reader, pieces, remaining)
	if full == nil or (full and reader:read() ~= -1) then
		return nil, "invalid_frame"
	end
	return table.concat(pieces)
end

function GameFiles.readBounded(name, limit)
	if
		not readable[name]
		or type(limit) ~= "number"
		or limit < 0
		or limit > Wire.MAX_FRAME_BYTES
		or limit ~= math.floor(limit)
	then
		return nil, "read_limit"
	end
	local opened, reader = pcall(getFileReader, "BetterChat/" .. name, false)
	if not opened then
		return nil, "open_failed"
	end
	if not reader then
		return nil, "missing"
	end
	local ok, bytes, reason = pcall(readAscii, reader, limit)
	local closed = pcall(function()
		reader:close()
	end)
	if not ok or not closed then
		return nil, "read_failed"
	end
	return bytes, reason
end

function GameFiles.writeTruncated(name, bytes)
	if not names[name] or type(bytes) ~= "string" or #bytes > Wire.MAX_FRAME_BYTES then
		return nil, "write_limit"
	end
	if type(getFileWriter) ~= "function" then
		return nil, "writer_unavailable"
	end
	local opened, writer = pcall(getFileWriter, "BetterChat/" .. name, true, false)
	if not opened or not writer then
		return nil, "open_failed"
	end
	local written = pcall(function()
		writer:write(bytes)
	end)
	local closed = pcall(function()
		writer:close()
	end)
	if not written or not closed then
		return nil, "write_failed"
	end
	return true
end

return GameFiles
