local Wire = require("BetterChat/Bridge/Wire")

local GameFiles = {}
local names = {
	["outbox-0.log"] = true,
	["outbox-1.log"] = true,
	["control-0.log"] = true,
	["control-1.log"] = true,
}

local readable = { ["inbound.log"] = true, ["outbox-0.log"] = true, ["outbox-1.log"] = true }

-- Every valid frame is header, at most MAX_RECORDS record lines and trailer,
-- and ends in LF (fields escape CR and LF). The caller has pinned an LF as the
-- last character of the snapshot, so no readLine can run past it even if the
-- file grows after EOF. Java strips CR and LF from the line: replay the
-- delimiter from the mark so both characters reach the decoder as written.
-- A CRLF pair therefore costs two of the MAX_RECORDS + 2 line reads.
-- known is an optional string already verified as ASCII by an earlier read; a
-- line equal to the same span of it skips the allocation-heavy pattern check.
local function lines(reader, size, known)
	local pieces, remaining, position = {}, size, 1
	for _ = 1, Wire.MAX_RECORDS + 2 do
		reader:mark(remaining + 1)
		local line = reader:readLine()
		if not line then
			return nil
		end
		local length = #line
		if
			not (known and string.sub(known, position, position + length - 1) == line)
			and not string.find(line, "^[\1-\127%z]*$")
		then
			return nil
		end
		position = position + length + 1
		reader:reset()
		reader:skip(#line)
		pieces[#pieces + 1] = line
		pieces[#pieces + 1] = string.char(reader:read())
		remaining = remaining - #line - 1
		if remaining == 0 then
			return table.concat(pieces)
		end
	end
end

-- Size the snapshot with native skips, never per-character reads. An unchecked
-- UTF-16 unit can occupy up to three source bytes (four for the first of a
-- surrogate pair's two units), so a file past the first window may cost the
-- game reader up to 3 * (limit + 1) bytes before the ASCII check rejects it.
local function readAscii(reader, limit, known)
	local probe = math.min(8191, math.floor(limit / 4))
	reader:mark(probe + 1)
	local size = reader:skip(probe)
	reader:reset()
	if size == probe then
		-- The file may be longer than the first window: size all of it.
		-- Marking a large window allocates its buffer, so only do this here.
		reader:mark(limit + 1)
		size = reader:skip(limit + 1)
		reader:reset()
		if size > limit then
			return nil, "invalid_frame"
		end
	end
	if size == 0 then
		return ""
	end
	reader:skip(size - 1)
	local terminated = reader:read() == 10
	reader:reset()
	local bytes = terminated and lines(reader, size, known)
	if not bytes then
		return nil, "invalid_frame"
	end
	return bytes
end

function GameFiles.readBounded(name, limit, known)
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
	local ok, bytes, reason = pcall(readAscii, reader, limit, type(known) == "string" and known or nil)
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
