local Wire = require "BetterChat/Bridge/Wire"
local Text = require "BetterChat/Bridge/Text"
local Engine = require "BetterChat/Bridge/Engine"
local State = require "BetterChat/Bridge/State"
local assertions = 0
local function equal(actual, expected)
    assertions = assertions + 1
    assert(actual == expected, "expected " .. tostring(expected) .. ", got " .. tostring(actual))
end

local expected = string.char(195, 169, 240, 159, 152, 128)
equal(Text.fromUnits({ 233, 55357, 56832 }), expected)
local units = assert(Text.toUnits(expected))
equal(#units, 3)
equal(units[1], 233)
equal(units[2], 55357)
equal(units[3], 56832)
equal(Text.fromUnits({ 55357 }), nil)
equal(Text.fromUnits({ 56832 }), nil)
equal(Text.fromUnits({ 55357, 65 }), nil)
equal(Text.toUnits(string.char(237, 160, 128)), nil)
equal(Text.fromUnits({ 233 }, 1), nil)
local gameText = Text.runtime() == "utf16" and string.char(233, 55357, 56832) or expected
equal(Text.fromGame(gameText), expected)
equal(Text.toGame(expected), gameText)
equal(Text.fromGame(Text.toGame(expected)), expected)

local frame = { attachment = "unicode", generation = 1, firstSequence = 1, records = { { "text", expected } } }
local encoded = assert(Wire.encode(frame))
equal(string.find(encoded, "[^%z\1-\127]"), nil)
equal(string.find(encoded, "%C3%A9%F0%9F%98%80", 1, true) ~= nil, true)
equal(assert(Wire.decode(encoded)).records[1][2], expected)

local fixtureText = string.char(90, 111, 195, 171, 32, 233, 155, 170, 32, 240, 159, 152, 128, 32, 101, 204, 129)
local fixtureWire = "BCP\t1\ta\t1\t1\t1\t1\t45\t03040a2f\ntext\tZo%C3%AB %E9%9B%AA %F0%9F%98%80 e%CC%81\nEND\t1\ta\t1\t1\t1\t1\t45\t03040a2f\n"
equal(Wire.encode({ attachment = "a", generation = 1, firstSequence = 1, records = { { "text", fixtureText } } }), fixtureWire)
equal(assert(Wire.decode(fixtureWire)).records[1][2], fixtureText)
equal(Text.fromUnits({ 90, 111, 235, 32, 38634, 32, 55357, 56832, 32, 101, 769 }), fixtureText)
equal(Text.fromGame(Text.toGame(fixtureText)), fixtureText)

local boundaryBytes = string.char(194, 128, 223, 191, 224, 160, 128, 237, 159, 191,
    238, 128, 128, 239, 191, 191, 240, 144, 128, 128, 244, 143, 191, 191)
local boundaryUnits = {128, 2047, 2048, 55295, 57344, 65535, 55296, 56320, 56319, 57343}
local decodedUnits = assert(Text.toUnits(boundaryBytes))
equal(#decodedUnits, #boundaryUnits)
for i, unit in ipairs(boundaryUnits) do equal(decodedUnits[i], unit) end
for _, invalid in ipairs({string.char(192, 128), string.char(224, 159, 191), string.char(237, 160, 128),
    string.char(240, 143, 191, 191), string.char(244, 144, 128, 128), string.char(245, 128, 128, 128),
    string.char(128), string.char(240, 144, 128)}) do
    equal(Wire.validUtf8(invalid), false)
    equal(Text.toUnits(invalid), nil)
    equal(Wire.encode({attachment = "abc", generation = 1, firstSequence = 1, records = {{invalid}}}), nil)
end

local controlCache = {}
local controlRecord = { "drops", "0" }
local controlFrame = { attachment = "abc", generation = 1, firstSequence = 1, records = { controlRecord } }
assert(Wire.encode(controlFrame, controlCache))
controlFrame.generation = 2
local newer = assert(Wire.decode(assert(Wire.encode(controlFrame, controlCache))))
equal(newer.generation, 2)
equal(newer.records[1][2], "0")
controlRecord[2] = "9"
equal(assert(Wire.decode(assert(Wire.encode(controlFrame, controlCache)))).records[1][2], "9")
controlRecord[2] = false
equal(Wire.encode(controlFrame, controlCache), nil)

local now, milliseconds, generation, sendCount, gateCount = 1000, 0, 0, 0, 0
local disk, writes = {}, {}
local counterpart = "Bob " .. expected
local gameCounterpart = assert(Text.toGame(counterpart))
local selection = { "select", "whisper", counterpart, "body", "1" }
local attachment = ""
local connection = { server = "server", account = Text.toGame(expected), incarnation = "incarnation" }
local gate
local evidence = { connectionIdentity = true, boundedRead = true, unicodeByteFraming = true,
    observationStreams = { whisper = true }, sendStreams = { whisper = true },
    whisperCounterpart = true, groupTargets = false }
local config = {
    identity = function() return connection end,
    unixSeconds = function() return now end,
    monotonicMilliseconds = function() return milliseconds end,
    selections = { { "select", "whisper", gameCounterpart, "body", "1" } },
    io = {
        readBounded = function(name, maximum)
            equal(name, "inbound.log")
            if not disk[name] then return nil, "missing" end
            if #disk[name] > maximum then return nil, "oversized" end
            return disk[name]
        end,
        writeTruncated = function(name, bytes)
            equal(name == "control-0.log" or name == "control-1.log" or name == "outbox-0.log" or name == "outbox-1.log", true)
            disk[name] = bytes
            writes[#writes + 1] = name
            return true
        end,
    },
    sendGate = function(intent, permit)
        gateCount = gateCount + 1
        return gate(intent, permit)
    end,
}
local engine = assert(Engine.new(config, evidence))
local function publish(commands, ack)
    generation = generation + 1
    local records = { { "policy", "incarnation", attachment, attachment == "" and "0" or "1" }, selection }
    for index = 1, #(commands or {}) do records[#records + 1] = commands[index] end
    if ack then records[#records + 1] = ack end
    disk["inbound.log"] = assert(Wire.encode({ attachment = "challenge", generation = generation, firstSequence = 1, records = records }))
end
local function step(commands, ack)
    now, milliseconds = now + 1, milliseconds + 1000
    publish(commands, ack)
    return engine:poll()
end
gate = function(intent, permit)
    equal(intent.target, gameCounterpart)
    equal(intent.body, Text.toGame(expected))
    now = now + 1
    if not permit() then return false end
    sendCount = sendCount + 1
    return true
end
publish()
equal(engine:poll(), true)
local hello = assert(Wire.decode(disk["control-0.log"])).records[1]
equal(hello[3], expected)
equal(hello[4], "challenge")
equal(hello[5], "")
attachment = "attachment"
step()
equal(engine:status().active, true)
equal(engine:observe({ stream = "whisper", target = gameCounterpart, author = Text.toGame(expected),
    classified = true, routeable = true, origin = "game", selfEcho = false, muted = false, body = Text.toGame(expected) }), true)
local unverified = { stream = "whisper", target = gameCounterpart, author = gameCounterpart,
    classified = true, routeable = true, muted = false, selfEcho = false }
local bodyReads = 0
unverified.readBody = function() bodyReads = bodyReads + 1; return "private" end
equal(engine:observe(unverified), false)
unverified.origin, unverified.selfEcho = "game", nil
equal(engine:observe(unverified), false)
equal(bodyReads, 0)
step()
local exported = assert(Wire.decode(disk["outbox-0.log"])).records[1]
equal(exported[3], counterpart)
equal(exported[4], expected)
equal(exported[5], expected)
equal(exported[7], "1001")
local request = { "send", "once", "whisper", counterpart, expected, "1100" }
step({ request })
equal(sendCount, 1)
equal(engine:status().active, true)
step({ request })
equal(sendCount, 1)
equal(gateCount, 1)

gate = function(_, permit)
    attachment = ""
    publish()
    equal(permit(), false)
    return false
end
step({ { "send", "revoked", "whisper", counterpart, expected, "1100" } })
equal(sendCount, 1)
equal(engine:status().active, false)
equal(engine:status().queuedCommands, 0)

local missingUnicode = { connectionIdentity = true, boundedRead = true, observationStreams = {}, sendStreams = {} }
local disabled, reason = Engine.new(config, missingUnicode)
equal(disabled, nil)
equal(reason, "unicode_framing_unverified")

local wildcard = assert(State.new({ incarnation = "wildcard", server = "server", account = "account",
    selections = { { "select", "whisper", "", "body", "1" } } }))
equal(wildcard:accept({ attachment = "challenge_wildcard", generation = 1, records = {
    { "policy", "wildcard", "attachment_wildcard", "1" }, { "select", "whisper", "", "body", "1" },
    { "select", "whisper", "Bob", "off", "0" },
    { "send", "denied", "whisper", "Bob", "hello Bob", "1100" },
    { "send", "allowed", "whisper", "Eve", "hello Eve", "1100" },
} }, 1000), true)
equal(wildcard:observe({ stream = "whisper", target = "Bob", author = "Bob", body = "hello",
    classified = true, routeable = true, origin = "game", selfEcho = false, muted = false }, 1000), false)
equal(wildcard:observe({ stream = "whisper", target = "Eve", author = "Eve", body = "hello",
    classified = true, routeable = true, origin = "game", selfEcho = false, muted = false }, 1000), true)
equal(wildcard:observe({ stream = "whisper", target = "", author = "Eve", body = "hello",
    classified = true, routeable = true, origin = "game", selfEcho = false, muted = false }, 1000), false)
equal(wildcard:command(1000).id, "allowed")
equal(wildcard:command(1000).target, "Eve")
wildcard:setSelections({ { "select", "whisper", "", "body", "1" }, { "select", "whisper", "Eve", "off", "0" } })
equal(wildcard:command(1000), nil)
print("bridge state: " .. tostring(assertions) .. " assertions passed; text runtime " .. Text.runtime())
