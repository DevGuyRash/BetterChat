local root = arg and arg[1] or "."
package.path = root .. "/Contents/mods/BetterChat/42/media/lua/client/?.lua;" .. package.path
local Wire = require "BetterChat/Bridge/Wire"
local State = require "BetterChat/Bridge/State"

local function fields(line)
    local result = {}
    for value in string.gmatch(line .. "\t", "([^\t]*)\t") do result[#result + 1] = value end
    return result
end

local function snapshot(attachment, generation, command)
    local records = {
        { "policy", "game", attachment, "1" },
        { "select", "whisper", "Exact User", "body", "1" },
    }
    if command then records[#records + 1] = { "send", "9007199254740993", "whisper", "Exact User", "fixture message", "130" } end
    local encoded = assert(Wire.encode({ attachment = "companion", generation = generation,
        firstSequence = 1, records = records }))
    return assert(Wire.decode(encoded))
end

local function dispatch(state)
    local command = state:command(100)
    if not command then return 0 end
    assert(command.id == "9007199254740993", "exact opaque command identity")
    assert(state:consume(command.id, 100))
    assert(state:complete(command.id, "handed_to_game"))
    assert(state:command(100) == nil, "one pending command")
    return 1
end

local file = assert(io.open(root .. "/protocol/fixtures/lifecycle.tsv", "rb"))
local exercised = 0
for line in file:lines() do
    if string.sub(line, 1, 1) ~= "#" then
        local case = fields(line)
        assert(#case == 5, "lifecycle fixture columns")
        local state = assert(State.new({ incarnation = "game", server = "server", account = "account",
            selections = { { "select", "whisper", "Exact User", "body", "1" } } }))
        assert(state:accept(snapshot("retired", 1, false), 100))
        assert(state:accept(snapshot("current", 2, true), 100))
        assert(dispatch(state) == tonumber(case[4]), case[1] .. ": initial effects")
        state:accept(snapshot(case[2], tonumber(case[3]), true), 100)
        assert(dispatch(state) == tonumber(case[5]), case[1] .. ": replay effects")
        exercised = exercised + 1
    end
end
file:close()
assert(exercised == 3, "lifecycle fixture count")
print("Shared lifecycle contract: " .. exercised .. " cases passed")
