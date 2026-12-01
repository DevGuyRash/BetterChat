local Wire = {}

Wire.MAX_FRAME_BYTES = 69632
Wire.MAX_PAYLOAD_BYTES = 65536
Wire.MAX_RECORDS = 64
Wire.MAX_FIELDS = 24
Wire.MAX_FIELD_BYTES = 8192
Wire.MAX_COUNTER = 2147483647

local upperHex = "0123456789ABCDEF"
local lowerHex = "0123456789abcdef"

local function validUtf8(value)
    if type(value) ~= "string" then return false end
    local index = 1
    while index <= #value do
        local first = string.byte(value, index)
        local count, minimum, maximum = 0, 128, 191
        if first < 128 then
            count = 0
        elseif first >= 194 and first <= 223 then
            count = 1
        elseif first >= 224 and first <= 239 then
            count = 2
            if first == 224 then minimum = 160 end
            if first == 237 then maximum = 159 end
        elseif first >= 240 and first <= 244 then
            count = 3
            if first == 240 then minimum = 144 end
            if first == 244 then maximum = 143 end
        else
            return false
        end
        if index + count > #value then return false end
        if count > 0 then
            local second = string.byte(value, index + 1)
            if second < minimum or second > maximum then return false end
            for offset = 2, count do
                local byte = string.byte(value, index + offset)
                if byte < 128 or byte > 191 then return false end
            end
        end
        index = index + count + 1
    end
    return true
end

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
    return type(value) == "number" and value >= 1 and value <= Wire.MAX_COUNTER
        and value == math.floor(value)
end

local function parseCounter(value)
    if #value == 0 or #value > 10 or not string.match(value, "^%d+$")
        or (#value > 1 and string.sub(value, 1, 1) == "0") then return nil end
    local parsed = tonumber(value)
    if not parsed or parsed > Wire.MAX_COUNTER then return nil end
    return parsed
end

local function decimal(value)
    return string.format("%.0f", value)
end

local function validAttachment(value)
    return type(value) == "string" and #value >= 1 and #value <= 64
        and not string.find(value, "[^A-Za-z0-9_-]")
end

local function sequenceEnd(first, count)
    if count > Wire.MAX_RECORDS then return nil, "invalid_record" end
    if count == 0 then
        if first == 0 then return 0 end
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

local function checksum(value)
    local a, b = 1, 0
    for index = 1, #value do
        a = (a + string.byte(value, index)) % 65521
        b = (b + a) % 65521
    end
    local number, output = b * 65536 + a, {}
    for index = 8, 1, -1 do
        local digit = number % 16
        output[index] = string.sub(lowerHex, digit + 1, digit + 1)
        number = math.floor(number / 16)
    end
    return table.concat(output)
end

local function mustEscape(byte)
    return byte < 32 or byte >= 127 or byte == 37
end

local function escape(value)
    local output = {}
    for index = 1, #value do
        local byte = string.byte(value, index)
        if mustEscape(byte) then
            local high, low = math.floor(byte / 16) + 1, byte % 16 + 1
            output[#output + 1] = "%" .. string.sub(upperHex, high, high)
                .. string.sub(upperHex, low, low)
        else
            output[#output + 1] = string.sub(value, index, index)
        end
    end
    return table.concat(output)
end

local function hexValue(character)
    local index = string.find(upperHex, character, 1, true)
    if not index or #character ~= 1 then return nil end
    return index - 1
end

local function unescape(value)
    local output, size, index = {}, 0, 1
    while index <= #value do
        local byte = string.byte(value, index)
        if byte == 37 then
            local high = hexValue(string.sub(value, index + 1, index + 1))
            local low = hexValue(string.sub(value, index + 2, index + 2))
            if not high or not low or not mustEscape(high * 16 + low) then
                return nil, "invalid_escape"
            end
            output[#output + 1] = string.char(high * 16 + low)
            index = index + 3
        else
            if mustEscape(byte) then return nil, "invalid_escape" end
            output[#output + 1] = string.sub(value, index, index)
            index = index + 1
        end
        size = size + 1
        if size > Wire.MAX_FIELD_BYTES then return nil, "invalid_record" end
    end
    local decoded = table.concat(output)
    if not validUtf8(decoded) then return nil, "invalid_utf8" end
    return decoded
end

function Wire.encode(frame)
    if type(frame) ~= "table" or not validAttachment(frame.attachment) then
        return nil, "invalid_attachment"
    end
    if not positiveCounter(frame.generation) then return nil, "invalid_counter" end
    if type(frame.records) ~= "table" then return nil, "invalid_record" end
    local last, err = Wire.lastSequence(frame)
    if not last then return nil, err end
    local lines, bytes = {}, 0
    for recordIndex = 1, #frame.records do
        local record = frame.records[recordIndex]
        if type(record) ~= "table" or #record == 0 or #record > Wire.MAX_FIELDS then
            return nil, "invalid_record"
        end
        local fields = {}
        for fieldIndex = 1, #record do
            local field = record[fieldIndex]
            if type(field) ~= "string" or #field > Wire.MAX_FIELD_BYTES then
                return nil, "invalid_record"
            end
            if not validUtf8(field) then return nil, "invalid_utf8" end
            fields[#fields + 1] = escape(field)
        end
        local line = table.concat(fields, "\t") .. "\n"
        bytes = bytes + #line
        if bytes > Wire.MAX_PAYLOAD_BYTES then return nil, "frame_too_large" end
        lines[#lines + 1] = line
    end
    local payload = table.concat(lines)
    local metadata = table.concat({ "1", frame.attachment, decimal(frame.generation),
        decimal(frame.firstSequence), decimal(last), decimal(#frame.records),
        decimal(#payload), checksum(payload) }, "\t") .. "\n"
    local output = "BCP\t" .. metadata .. payload .. "END\t" .. metadata
    if #output > Wire.MAX_FRAME_BYTES then return nil, "frame_too_large" end
    return output
end

function Wire.decode(input)
    if type(input) ~= "string" then return nil, "invalid_framing" end
    if #input > Wire.MAX_FRAME_BYTES then return nil, "frame_too_large" end
    if not validUtf8(input) then return nil, "invalid_utf8" end
    local headerEnd = string.find(input, "\n", 1, true)
    if not headerEnd then return nil, "invalid_framing" end
    local header = string.sub(input, 1, headerEnd - 1)
    local fields = split(header, "\t")
    if fields[1] ~= "BCP" or #fields < 2 then return nil, "invalid_framing" end
    if fields[2] ~= "1" then return nil, "unsupported_version" end
    if #fields ~= 9 then return nil, "invalid_framing" end
    if not validAttachment(fields[3]) then return nil, "invalid_attachment" end
    local generation = parseCounter(fields[4])
    local first, last = parseCounter(fields[5]), parseCounter(fields[6])
    local count, length = parseCounter(fields[7]), parseCounter(fields[8])
    if not generation or not positiveCounter(generation) or not first or not last or not count then
        return nil, "invalid_counter"
    end
    local expectedLast, err = sequenceEnd(first, count)
    if not expectedLast then return nil, err end
    if expectedLast ~= last or not length then return nil, "invalid_counter" end
    if length > Wire.MAX_PAYLOAD_BYTES then return nil, "frame_too_large" end
    if #fields[9] ~= 8 or string.find(fields[9], "[^0-9a-f]") then
        return nil, "invalid_framing"
    end
    local payload = string.sub(input, headerEnd + 1, headerEnd + length)
    local trailer = string.sub(input, headerEnd + length + 1)
    if #payload ~= length or trailer ~= "END\t" .. string.sub(header, 5) .. "\n" then
        return nil, "invalid_framing"
    end
    if checksum(payload) ~= fields[9] then return nil, "checksum_mismatch" end
    if not validUtf8(payload) then return nil, "invalid_utf8" end
    local records = {}
    if count == 0 then
        if #payload ~= 0 then return nil, "invalid_framing" end
    else
        if string.sub(payload, -1) ~= "\n" then return nil, "invalid_framing" end
        local lines = split(string.sub(payload, 1, -2), "\n")
        if #lines ~= count then return nil, "invalid_framing" end
        for _, line in ipairs(lines) do
            local encodedFields = split(line, "\t")
            if #encodedFields > Wire.MAX_FIELDS then return nil, "invalid_record" end
            local record = {}
            for _, field in ipairs(encodedFields) do
                local decoded, fieldError = unescape(field)
                if not decoded then return nil, fieldError end
                record[#record + 1] = decoded
            end
            records[#records + 1] = record
        end
    end
    return { attachment = fields[3], generation = generation, firstSequence = first,
        records = records }
end

return Wire
