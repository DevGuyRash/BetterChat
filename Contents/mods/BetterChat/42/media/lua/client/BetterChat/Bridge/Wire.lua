local Utf8 = require("BetterChat/Bridge/Utf8")
local Wire = {}

Wire.MAX_FRAME_BYTES = 69632
Wire.MAX_PAYLOAD_BYTES = 65536
Wire.MAX_RECORDS = 64
Wire.MAX_FIELDS = 24
Wire.MAX_FIELD_BYTES = 8192
Wire.MAX_COUNTER = 2147483647

local validUtf8 = Utf8.valid
Wire.validUtf8 = validUtf8

local function split(value, separator)
	local result, start = {}, 1
	while true do
		local position = string.find(value, separator, start, true)
		if not position then
			result[#result + 1] = string.sub(value, start)
			return result
		end
		result[#result + 1] = string.sub(value, start, position - 1)
		start = position + #separator
	end
end

local function positiveCounter(value)
	return type(value) == "number" and value >= 1 and value <= Wire.MAX_COUNTER and value == math.floor(value)
end

local function parseCounter(value)
	if
		#value == 0
		or #value > 10
		or not string.match(value, "^%d+$")
		or (#value > 1 and string.sub(value, 1, 1) == "0")
	then
		return nil
	end
	local parsed = tonumber(value)
	if not parsed or parsed > Wire.MAX_COUNTER then
		return nil
	end
	return parsed
end

local function validAttachment(value)
	return type(value) == "string" and #value >= 1 and #value <= 64 and not string.find(value, "[^A-Za-z0-9_-]")
end

local function sequenceEnd(first, count)
	if count > Wire.MAX_RECORDS then
		return nil, "invalid_record"
	end
	if count == 0 then
		if first == 0 then
			return 0
		end
		return nil, "invalid_counter"
	end
	if not positiveCounter(first) or first + count - 1 > Wire.MAX_COUNTER then
		return nil, "invalid_counter"
	end
	return first + count - 1
end

function Wire.lastSequence(frame)
	return sequenceEnd(frame.firstSequence, #frame.records)
end

local function updateChecksum(value, a, b)
	local byte = string.byte
	-- Read four bytes per VM call. Each contributes to a once and to b
	-- once for every remaining position in the block (Adler-32).
	local tail = #value - #value % 4
	for index = 1, tail, 4 do
		local w, x, y, z = byte(value, index, index + 3)
		b = b + 4 * a + 4 * w + 3 * x + 2 * y + z
		a = a + w + x + y + z
	end
	for index = tail + 1, #value do
		a = a + byte(value, index)
		b = b + a
	end
	return a, b
end

local function checksumHex(a, b)
	return string.format("%04x%04x", b % 65521, a % 65521)
end

local function mustEscape(byte)
	return byte < 32 or byte >= 127 or byte == 37
end

local escapes, decodedEscapes, sums, weights = {}, {}, {}, {}
for byte = 0, 255 do
	if mustEscape(byte) then
		local encoded = string.format("%%%02X", byte)
		local x, y = string.byte(encoded, 2, 3)
		sums[byte], weights[byte] = 37 + x + y, 3 * 37 + 2 * x + y
		escapes[byte] = encoded
		decodedEscapes[encoded] = string.char(byte)
	else
		sums[byte], weights[byte] = byte, byte
		escapes[byte] = string.char(byte)
	end
end

-- For an n-byte symbol, Adler b gains n*a plus its weighted byte sum.
local function escape(value, a, b)
	local pieces, state = {}, Utf8.start
	for i = 1, #value do
		local byte = string.byte(value, i)
		state = state[byte]
		if not state then
			return nil
		end
		local symbol = escapes[byte]
		pieces[i] = symbol
		b = b + #symbol * a + weights[byte]
		a = a + sums[byte]
	end
	if state == Utf8.start then
		return table.concat(pieces), a, b
	end
end

local function unescape(value)
	if not string.find(value, "^[ -~]*$") then
		return nil, "invalid_escape"
	end
	if string.find(value, "%", 1, true) then
		local decoded, count = string.gsub(value, "%%.?.?", decodedEscapes)
		-- A canonical escape shrinks by two. Unknown or short matches
		-- survive table substitution unchanged, so any one rejects the field.
		if #value - #decoded ~= 2 * count then
			return nil, "invalid_escape"
		end
		value = decoded
		if not validUtf8(value) then
			return nil, "invalid_utf8"
		end
	end
	if #value > Wire.MAX_FIELD_BYTES then
		return nil, "invalid_record"
	end
	return value
end

local function sameRecords(records, previous)
	if not previous or #previous ~= #records then
		return false
	end
	for i = 1, #records do
		local row = records[i]
		if type(row) ~= "table" or #row ~= #previous[i] then
			return false
		end
		for j = 1, #row do
			if row[j] ~= previous[i][j] then
				return false
			end
		end
	end
	return true
end

local function encodePayload(records)
	local lines, bytes = {}, 0
	local a, b = 1, 0
	for recordIndex = 1, #records do
		local record = records[recordIndex]
		if type(record) ~= "table" or #record == 0 or #record > Wire.MAX_FIELDS then
			return nil, "invalid_record"
		end
		local fields = {}
		for fieldIndex = 1, #record do
			local field = record[fieldIndex]
			if type(field) ~= "string" or #field > Wire.MAX_FIELD_BYTES then
				return nil, "invalid_record"
			end
			if string.find(field, "^[ -$&-~]*$") then
				a, b = updateChecksum(field, a, b)
			else
				field, a, b = escape(field, a, b)
				if not field then
					return nil, "invalid_utf8"
				end
			end
			a = a + (fieldIndex == #record and 10 or 9)
			b = b + a
			fields[#fields + 1] = field
		end
		local line = table.concat(fields, "\t") .. "\n"
		bytes = bytes + #line
		if bytes > Wire.MAX_PAYLOAD_BYTES then
			return nil, "frame_too_large"
		end
		lines[#lines + 1] = line
	end
	return table.concat(lines), checksumHex(a, b)
end

function Wire.encode(frame, cache)
	if type(frame) ~= "table" or not validAttachment(frame.attachment) then
		return nil, "invalid_attachment"
	end
	if not positiveCounter(frame.generation) then
		return nil, "invalid_counter"
	end
	if type(frame.records) ~= "table" then
		return nil, "invalid_record"
	end
	local last, err = Wire.lastSequence(frame)
	if not last then
		return nil, err
	end
	local payload, sum
	if cache and sameRecords(frame.records, cache.records) then
		payload, sum = cache.payload, cache.sum
	else
		payload, sum = encodePayload(frame.records)
		if not payload then
			return nil, sum
		end
		if cache then
			local copy = {}
			for i, record in ipairs(frame.records) do
				local row = {}
				for j = 1, #record do
					row[j] = record[j]
				end
				copy[i] = row
			end
			cache.records, cache.payload, cache.sum = copy, payload, sum
		end
	end
	local metadata = table.concat({
		"1",
		frame.attachment,
		frame.generation,
		frame.firstSequence,
		last,
		#frame.records,
		#payload,
		sum,
	}, "\t") .. "\n"
	local output = "BCP\t" .. metadata .. payload .. "END\t" .. metadata
	if #output > Wire.MAX_FRAME_BYTES then
		return nil, "frame_too_large"
	end
	return output
end

local function decode(input, cache)
	if type(input) ~= "string" then
		return nil, "invalid_framing"
	end
	if #input > Wire.MAX_FRAME_BYTES then
		return nil, "frame_too_large"
	end
	local headerEnd = string.find(input, "\n", 1, true)
	if not headerEnd then
		return nil, "invalid_framing"
	end
	local header = string.sub(input, 1, headerEnd - 1)
	local fields = split(header, "\t")
	if fields[1] ~= "BCP" or #fields < 2 then
		return nil, "invalid_framing"
	end
	if fields[2] ~= "1" then
		return nil, "unsupported_version"
	end
	if #fields ~= 9 then
		return nil, "invalid_framing"
	end
	if not validAttachment(fields[3]) then
		return nil, "invalid_attachment"
	end
	local generation = parseCounter(fields[4])
	local first, last = parseCounter(fields[5]), parseCounter(fields[6])
	local count, length = parseCounter(fields[7]), parseCounter(fields[8])
	if not generation or not positiveCounter(generation) or not first or not last or not count then
		return nil, "invalid_counter"
	end
	local expectedLast, err = sequenceEnd(first, count)
	if not expectedLast then
		return nil, err
	end
	if expectedLast ~= last or not length then
		return nil, "invalid_counter"
	end
	if length > Wire.MAX_PAYLOAD_BYTES then
		return nil, "frame_too_large"
	end
	if #fields[9] ~= 8 or string.find(fields[9], "[^0-9a-f]") then
		return nil, "invalid_framing"
	end
	local payload = string.sub(input, headerEnd + 1, headerEnd + length)
	local trailer = string.sub(input, headerEnd + length + 1)
	if #payload ~= length or trailer ~= "END\t" .. string.sub(header, 5) .. "\n" then
		return nil, "invalid_framing"
	end
	if cache and cache.payload == payload and cache.checksum == fields[9] and #cache.records == count then
		return { attachment = fields[3], generation = generation, firstSequence = first, records = cache.records }
	end
	if checksumHex(updateChecksum(payload, 1, 0)) ~= fields[9] then
		return nil, "checksum_mismatch"
	end
	local records = {}
	if count == 0 then
		if #payload ~= 0 then
			return nil, "invalid_framing"
		end
	else
		if string.sub(payload, -1) ~= "\n" then
			return nil, "invalid_framing"
		end
		local lines = split(string.sub(payload, 1, -2), "\n")
		if #lines ~= count then
			return nil, "invalid_framing"
		end
		for _, line in ipairs(lines) do
			local encodedFields = split(line, "\t")
			if #encodedFields > Wire.MAX_FIELDS then
				return nil, "invalid_record"
			end
			local record = {}
			for _, field in ipairs(encodedFields) do
				local decoded, fieldError = unescape(field)
				if not decoded then
					return nil, fieldError
				end
				record[#record + 1] = decoded
			end
			records[#records + 1] = record
		end
	end
	if cache then
		cache.payload, cache.checksum, cache.records = payload, fields[9], records
	end
	return { attachment = fields[3], generation = generation, firstSequence = first, records = records }
end

function Wire.decode(input, cache)
	local frame, reason = decode(input, cache)
	-- A valid frame is entirely ASCII. Classify malformed raw UTF-8 on the error path.
	if not frame and type(input) == "string" and #input <= Wire.MAX_FRAME_BYTES and not validUtf8(input) then
		return nil, "invalid_utf8"
	end
	return frame, reason
end

return Wire
