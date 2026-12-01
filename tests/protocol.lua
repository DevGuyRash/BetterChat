local root = arg and arg[1] or "."
package.path = root .. "/Contents/mods/BetterChat/42/media/lua/client/?.lua;" .. package.path
local Wire = require "BetterChat/Bridge/Wire"

local function split(value, delimiter)
    local result, start = {}, 1
    while true do
        local position = string.find(value, delimiter, start, true)
        if not position then
            result[#result + 1] = string.sub(value, start)
            return result
        end
        result[#result + 1] = string.sub(value, start, position - 1)
        start = position + #delimiter
    end
end

local function bytes(hex)
    local result, size = {}, 0
    for _, part in ipairs(split(hex, "/")) do
        local repeatedByte, count = string.match(part, "^([0-9a-f][0-9a-f])%*(%d+)$")
        if repeatedByte then
            count = tonumber(count)
            assert(count >= 16 and count <= 69633, "bounded fixture repeat")
            result[#result + 1] = string.rep(string.char(tonumber(repeatedByte, 16)), count)
            size = size + count
        else
            assert(#part % 2 == 0, "fixture hex must have complete bytes")
            for index = 1, #part, 2 do
                local pair = string.sub(part, index, index + 1)
                assert(string.match(pair, "^[0-9a-f][0-9a-f]$"), "fixture hex must be lowercase")
                result[#result + 1] = string.char(tonumber(pair, 16))
                size = size + 1
            end
        end
        assert(size <= 69633, "bounded fixture expansion")
    end
    return table.concat(result)
end

local function check(value, message)
    if not value then error(message, 0) end
end

local file = assert(io.open(root .. "/protocol/fixtures/framing.tsv", "rb"))
local exercised = 0
for line in file:lines() do
    if string.sub(line, 1, 1) ~= "#" then
        local columns = split(line, "\t")
        check(#columns == 8, "fixture must have eight columns")
        local name, input = columns[1], bytes(columns[3])
        local decoded, reason = Wire.decode(input)
        if columns[2] ~= "ok" then
            check(decoded == nil and reason == columns[2], name .. ": rejection category")
        else
            check(decoded ~= nil, name .. ": rejected valid frame")
            check(not string.find(input, "[\128-\255]"), name .. ": every published byte is ASCII")
            local records = {}
            if columns[8] ~= "-" then
                for _, encodedRecord in ipairs(split(columns[8], ";")) do
                    local record = {}
                    for _, field in ipairs(split(encodedRecord, ",")) do
                        record[#record + 1] = bytes(field)
                    end
                    records[#records + 1] = record
                end
            end
            local expected = { attachment = bytes(columns[4]), generation = tonumber(columns[5]),
                firstSequence = tonumber(columns[6]), records = records }
            check(decoded.attachment == expected.attachment, name .. ": attachment")
            check(decoded.generation == expected.generation, name .. ": generation")
            check(decoded.firstSequence == expected.firstSequence, name .. ": first sequence")
            check(#decoded.records == #records, name .. ": record count")
            for recordIndex = 1, #records do
                check(#decoded.records[recordIndex] == #records[recordIndex], name .. ": field count")
                for fieldIndex = 1, #records[recordIndex] do
                    check(decoded.records[recordIndex][fieldIndex] == records[recordIndex][fieldIndex],
                        name .. ": exact decoded string")
                end
            end
            check(Wire.lastSequence(expected) == tonumber(columns[7]), name .. ": last sequence")
            check(Wire.encode(expected) == input, name .. ": exact encoded bytes")
        end
        exercised = exercised + 1
    end
end
file:close()
check(exercised == 43, "fixture count")
print("Shared framing contract: " .. exercised .. " cases passed")
