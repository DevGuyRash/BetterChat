local Wire = require("BetterChat/Bridge/Wire")

local GameFiles = {}
local names = {
	["outbox-0.log"] = true,
	["outbox-1.log"] = true,
	["control-0.log"] = true,
	["control-1.log"] = true,
}

local readable = { ["inbound.log"] = true, ["outbox-0.log"] = true, ["outbox-1.log"] = true }

-- All protocol frames are ASCII. Each accepted character is exactly one byte on disk.
local function readAscii(reader, limit)
	local bytes = {}
	for i = 1, limit + 1 do
		local c = reader:read()
		if c == -1 then
			return table.concat(bytes)
		end
		if i > limit or c < 0 or c > 127 then
			return nil, "invalid_frame"
		end
		bytes[i] = string.char(c)
	end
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
