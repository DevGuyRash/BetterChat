local prefix = "Contents/mods/BetterChat/42/media/lua/"
package.path = prefix .. "client/?.lua;" .. package.path

local Engine = require "BetterChat/Bridge/Engine"
local Wire = require "BetterChat/Bridge/Wire"
local GameFiles = require "BetterChat/Bridge/GameFiles"
local testDirectory = assert(os.getenv("BETTERCHAT_TEST_DIR"), "BETTERCHAT_TEST_DIR is required")
local files, fixtureCount, assertionCount = {}, 0, 0

local function equal(actual, expected, label)
    assertionCount = assertionCount + 1
    assert(actual == expected, (label or "value") .. ": expected " .. tostring(expected) .. ", got " .. tostring(actual))
end

local function selection(mode, speak, target)
    return { "select", "whisper", target or "Bob Smith", mode or "body", speak == false and "0" or "1" }
end

local function command(id, expiry, body, target)
    return { "send", id, "whisper", target or "Bob Smith", body or "hello", tostring(expiry or 1100) }
end

local function fixture(localSelections)
    fixtureCount = fixtureCount + 1
    local fixtureIndex = fixtureCount
    local f = { now = 1000, milliseconds = 0, generation = 0, attachment = "", challenge = "challenge_A",
        connection = { server = "server-exact", account = "account-exact", incarnation = "incarnation_A" },
        selections = { selection() }, sends = 0, gateCalls = 0, writes = {}, reads = 0 }
    local function path(name)
        equal(name == "inbound.log" or name == "outbox-0.log" or name == "outbox-1.log"
            or name == "control-0.log" or name == "control-1.log", true, "fixed file name")
        local value = testDirectory .. "/" .. tostring(fixtureIndex) .. "-" .. name
        files[value] = true
        return value
    end
    function f.read(name)
        local handle = io.open(path(name), "rb")
        if not handle then return nil end
        local bytes = handle:read("*a")
        assert(handle:close())
        return bytes
    end
    function f.write(name, bytes)
        local handle = assert(io.open(path(name), "wb"))
        assert(handle:write(bytes))
        assert(handle:close())
    end
    function f.publish(commands, acknowledgements)
        f.generation = f.generation + 1
        local records = { { "policy", f.connection.incarnation, f.attachment, f.attachment == "" and "0" or "1" } }
        for index = 1, #f.selections do records[#records + 1] = f.selections[index] end
        for index = 1, #(commands or {}) do records[#records + 1] = commands[index] end
        for index = 1, #(acknowledgements or {}) do records[#records + 1] = acknowledgements[index] end
        f.write("inbound.log", assert(Wire.encode({ attachment = f.challenge, generation = f.generation,
            firstSequence = 1, records = records })))
    end
    f.gate = function(intent, permit)
        if not permit() then return false end
        f.sends = f.sends + 1
        f.lastIntent = intent
        return true
    end
    local evidence = { connectionIdentity = true, boundedRead = true, unicodeByteFraming = true,
        observationStreams = { whisper = true, general = true }, sendStreams = { whisper = true, general = true },
        whisperCounterpart = true, groupTargets = true }
    f.engine = assert(Engine.new({
        identity = function() return f.connection end,
        unixSeconds = function() return f.now end,
        monotonicMilliseconds = function() return f.milliseconds end,
        selections = localSelections or { selection() },
        io = {
            readBounded = function(name, maximum)
                f.reads = f.reads + 1
                local handle = io.open(path(name), "rb")
                if not handle then return nil, "missing" end
                local bytes = handle:read(maximum + 1) or ""
                assert(handle:close())
                if #bytes > maximum then return nil, "oversized" end
                return bytes
            end,
            writeTruncated = function(name, bytes)
                f.writes[#f.writes + 1] = { name, bytes }
                f.write(name, bytes)
                return true
            end,
        },
        sendGate = function(intent, permit)
            f.gateCalls = f.gateCalls + 1
            return f.gate(intent, permit)
        end,
    }, evidence))
    function f.step(commands, acknowledgements)
        f.now, f.milliseconds = f.now + 1, f.milliseconds + 1000
        f.publish(commands, acknowledgements)
        return f.engine:poll()
    end
    function f.attach()
        f.publish()
        equal(f.engine:poll(), true, "challenge poll")
        local hello = assert(Wire.decode(assert(f.read("control-0.log")))).records[1]
        equal(hello[4], "challenge_A", "challenge echo")
        equal(hello[5], "", "no attachment before assignment")
        f.attachment = "attachment_A"
        f.step()
        equal(f.engine:status().active, true, "attached")
    end
    function f.observe(extra)
        local observation = { stream = "whisper", target = "Bob Smith", author = "Bob Smith",
            body = "private body", classified = true, routeable = true, muted = false, origin = "game", selfEcho = false }
        for name, value in pairs(extra or {}) do observation[name] = value end
        return f.engine:observe(observation)
    end
    function f.result(id)
        local latest = nil
        for index = 0, 1 do
            local bytes = f.read("control-" .. tostring(index) .. ".log")
            if bytes then
                local frame = assert(Wire.decode(bytes))
                if not latest or frame.generation > latest.generation then latest = frame end
            end
        end
        for index = 1, #latest.records do
            local record = latest.records[index]
            if record[1] == "result" and record[2] == id then return record[3] end
        end
    end
    return f
end

local function suite()
    local disabled, reason = Engine.start({})
    equal(disabled, nil, "production disabled")
    equal(reason, "identity_unverified", "production evidence")

    local off = fixture({})
    equal(off.observe({ readBody = function() error("body accessed while off") end }), false, "no preapproval capture")
    off.attach()
    equal(off.observe({ readBody = function() error("body accessed while off") end }), false, "local off")
    equal(off.engine:status().queuedObservations, 0, "off queue empty")

    local boundary = fixture()
    boundary.attach()
    local gameGate = boundary.gate
    boundary.gate = function(intent, permit)
        boundary.now = boundary.now + 1
        return gameGate(intent, permit)
    end
    boundary.step({ command("clock_boundary") })
    equal(boundary.sends, 1, "one send across the wall-clock boundary")
    equal(boundary.engine:status().active, true, "later permit time preserves the attachment")
    equal(boundary.result("clock_boundary"), "handed_to_game", "terminal report survives the boundary")

    local notice = fixture({ selection("notice") })
    notice.attach()
    equal(notice.observe({ readBody = function() error("notice accessed body") end }), true, "notice accepted")
    notice.step()
    local notification = assert(Wire.decode(assert(notice.read("outbox-0.log")))).records[1]
    equal(#notification, 7, "chat arity")
    equal(notification[1], "chat", "typed chat")
    equal(notification[3], "Bob Smith", "exact counterpart")
    equal(notification[5], "", "notice body absent")
    equal(notification[6], "notice", "notice mode")
    equal(notification[7], "1001", "observation timestamp")
    equal(notice.observe({ classified = false }), false, "unknown classification")
    equal(notice.observe({ muted = true }), false, "muted")
    local unknownMute = { stream = "whisper", target = "Bob Smith", author = "Bob Smith",
        body = "private", classified = true, routeable = true, origin = "game", selfEcho = false }
    equal(notice.engine:observe(unknownMute), false, "unknown mute state")
    equal(notice.observe({ origin = "companion" }), false, "loop suppression")
    equal(notice.observe({ routeable = false }), false, "unknown counterpart")
    equal(notice.observe({ selfEcho = true }), false, "canonical self echo")

    local slots = fixture()
    slots.attach()
    equal(slots.observe(), true)
    slots.step()
    local first = assert(slots.read("outbox-0.log"))
    equal(slots.observe(), true)
    slots.step()
    local second = assert(slots.read("outbox-1.log"))
    equal(slots.observe(), true)
    local controlsBefore = #slots.writes
    slots.step()
    equal(slots.read("outbox-0.log"), first, "first slot immutable")
    equal(slots.read("outbox-1.log"), second, "second slot immutable")
    equal(#slots.writes, controlsBefore + 1, "control progresses while full")
    slots.step(nil, { { "ack", "0", "wrong_attachment", "1", "1", "1" } })
    equal(slots.read("outbox-0.log"), first, "wrong attachment ack ignored")
    slots.step(nil, { { "ack", "0", "attachment_A", "1", "1", "1" } })
    local reused = assert(Wire.decode(assert(slots.read("outbox-0.log"))))
    equal(reused.generation, 2, "generation advances on reuse")
    equal(reused.firstSequence, 3, "sequence follows both slots")
    local readCount = slots.reads
    equal(slots.engine:poll(), false, "poll throttled")
    equal(slots.reads, readCount, "throttle avoids reads")

    local sends = fixture()
    sends.attach()
    sends.step({ command("canonical_action") })
    equal(sends.sends, 1, "single send")
    equal(sends.lastIntent.target, "Bob Smith", "send exact target")
    equal(sends.lastIntent.origin, "companion", "origin metadata")
    equal(sends.result("canonical_action"), "handed_to_game", "honest outcome")
    sends.step({ command("canonical_action") })
    equal(sends.sends, 1, "provider redelivery dedup")
    equal(sends.result("canonical_action"), "handed_to_game", "result repeated")
    sends.step()
    equal(sends.result("canonical_action"), nil, "result removed after inbound acknowledgement")
    sends.step({ command("canonical_action") })
    equal(sends.sends, 1, "dedup retained after result removed")

    local changed = fixture()
    changed.attach()
    changed.gate = function(_, permit)
        changed.generation = changed.generation - 1
        changed.publish({})
        equal(permit(), false, "changed bytes under one generation cannot authorize dispatch")
        return false
    end
    changed.step({ command("conflicting_snapshot") })
    equal(changed.engine:status().active, false, "conflicting publication retires attachment")

    local uncertain = fixture()
    uncertain.attach()
    uncertain.gate = function() return false, "deferred" end
    uncertain.step({ command("slow_mode") })
    equal(uncertain.result("slow_mode"), "queued", "slow mode deferred")
    uncertain.gate = function(_, permit)
        equal(permit(), true, "attempt permit")
        uncertain.sends = uncertain.sends + 1
        error("untrusted transport error with secret-like body")
    end
    uncertain.step({ command("slow_mode") })
    equal(uncertain.result("slow_mode"), "outcome_unknown", "exception after consume")
    uncertain.step({ command("slow_mode") })
    equal(uncertain.sends, 1, "uncertain attempt not retried")
    equal(uncertain.gateCalls, 2, "dedup prevents second uncertain gate")
    equal(uncertain.engine:status().io, "ready", "exception text not status")

    local revoked = fixture()
    revoked.attach()
    revoked.gate = function(_, permit)
        revoked.attachment = ""
        revoked.publish()
        equal(permit(), false, "revocation checked at dispatch")
        return false
    end
    revoked.step({ command("pause_race") })
    equal(revoked.sends, 0, "revocation sends nothing")
    equal(revoked.engine:status().active, false, "game side stopped")

    local mutated = fixture()
    mutated.attach()
    mutated.gate = function(_, permit)
        mutated.publish({ command("changed", 1100, "different body") })
        equal(permit(), false, "changed body rejected")
        return false
    end
    mutated.step({ command("changed") })
    equal(mutated.result("changed"), "rejected", "stable command contents")
    equal(mutated.sends, 0, "changed body not sent")

    local changedIdentity = fixture()
    changedIdentity.attach()
    changedIdentity.gate = function(_, permit)
        changedIdentity.connection.account = "different-account"
        equal(permit(), false, "identity checked immediately")
        return false
    end
    local beforeChange = #changedIdentity.writes
    changedIdentity.step({ command("account_race") })
    equal(#changedIdentity.writes, beforeChange, "retired producer writes no control or data")
    equal(changedIdentity.sends, 0, "new account inherits no command")
    equal(changedIdentity.engine:poll(), nil, "changed identity permanently stops instance")

    local expiry = fixture()
    expiry.attach()
    expiry.step({ command("expired", 1001), command("future", 2000) })
    equal(expiry.result("expired"), "expired", "expiry")
    equal(expiry.result("future"), "rejected", "future freshness bound")
    equal(expiry.sends, 0, "invalid ages not sent")

    local policy = fixture()
    policy.attach()
    policy.observe()
    policy.selections = { selection("notice") }
    policy.step()
    equal(policy.engine:status().active, false, "policy mutation needs attachment")
    equal(policy.engine:status().queuedObservations, 0, "policy cancels pending capture")
    equal(policy.read("outbox-0.log"), nil, "cancelled capture not written")

    local stale = fixture()
    stale.attach()
    stale.now, stale.milliseconds = stale.now + 5, stale.milliseconds + 5000
    stale.engine:poll()
    equal(stale.engine:status().active, false, "heartbeat must advance")
    stale.step()
    equal(stale.engine:status().active, false, "stale attachment cannot resume")
    stale.challenge, stale.attachment = "challenge_B", "attachment_B"
    stale.step()
    equal(stale.engine:status().active, true, "fresh attachment recovers")
    stale.challenge, stale.attachment = "challenge_A", "attachment_A"
    stale.step()
    equal(stale.engine:status().active, false, "retired challenge rejected")

    local overflow = fixture()
    overflow.attach()
    for index = 1, 128 do equal(overflow.observe(), true, "bounded queue acceptance") end
    equal(overflow.observe(), false, "drop newest overflow")
    equal(overflow.engine:status().dropped, 1, "visible overflow count")
    overflow.step()
    local published = assert(Wire.decode(assert(overflow.read("outbox-0.log"))))
    equal(#published.records, 8, "bounded batch work")
    equal(overflow.engine:status().queuedObservations, 120, "remaining queue count")
    overflow.engine:setSelections({})
    equal(overflow.engine:status().queuedObservations, 0, "disable purges queue")

    local age = fixture()
    age.attach()
    age.observe(); age.step()
    age.observe(); age.step()
    age.observe()
    for index = 1, 119 do age.step() end
    equal(age.engine:status().queuedObservations, 1, "observation survives before age boundary")
    age.step()
    equal(age.engine:status().queuedObservations, 0, "old queued observation discarded")
    equal(age.engine:status().dropped, 1, "age drop counted")

    local saturated = fixture()
    saturated.attach()
    for batch = 1, 8 do
        local expired = {}
        for index = 1, 32 do expired[#expired + 1] = command("id_" .. tostring((batch - 1) * 32 + index), 1000) end
        saturated.step(expired)
    end
    saturated.step({ command("id_257") })
    equal(saturated.engine:status().state, "command_identity_capacity", "dedup saturation retires attachment")
    equal(saturated.sends, 0, "capacity cannot evict consumed identities")

    local allCounterparts = fixture({ selection("body", true, "") })
    allCounterparts.selections = { selection("body", true, "") }
    allCounterparts.attach()
    equal(allCounterparts.observe(), true, "all-counterparts permits exact Bob observation")
    equal(allCounterparts.observe({ target = "Eve", author = "Eve" }), true, "all-counterparts permits exact Eve observation")
    allCounterparts.step({ command("wild_Bob"), command("wild_Eve", 1100, "hello Eve", "Eve") })
    allCounterparts.step({ command("wild_Bob"), command("wild_Eve", 1100, "hello Eve", "Eve") })
    equal(allCounterparts.sends, 2, "two explicit counterpart sends")
    equal(allCounterparts.lastIntent.target, "Eve", "wildcard never changes supplied target")
    local exactRoutes = assert(Wire.decode(assert(allCounterparts.read("outbox-0.log")))).records
    equal(exactRoutes[1][3], "Bob Smith", "first exact export route")
    equal(exactRoutes[2][3], "Eve", "second exact export route")
    allCounterparts.engine:setSelections({ selection("body", true, ""), selection("off", false) })
    equal(allCounterparts.observe(), false, "local exact off overrides all")
    equal(allCounterparts.observe({ target = "Eve", author = "Eve" }), true, "unrestricted counterpart remains selected")

    local grantOverride = fixture({ selection("body", true, "") })
    grantOverride.selections = { selection("body", true, ""), selection("off", false) }
    grantOverride.attach()
    equal(grantOverride.observe(), false, "grant exact off overrides all")
    equal(grantOverride.observe({ target = "Eve", author = "Eve" }), true, "grant retains other counterparts")
    grantOverride.step({ command("denied_Bob"), command("allowed_Eve", 1100, "hello Eve", "Eve") })
    equal(grantOverride.result("denied_Bob"), "rejected", "grant exact off denies speech")
    equal(grantOverride.sends, 1, "only explicitly permitted target sent")
    equal(grantOverride.lastIntent.target, "Eve", "denied target not redirected")

    local noInferredTarget = fixture({ selection("body", true, "") })
    noInferredTarget.selections = { selection("body", true, "") }
    noInferredTarget.attach()
    equal(noInferredTarget.observe({ target = "" }), false, "observation needs exact counterpart")
    noInferredTarget.step({ command("missing_target", 1100, "hello", "") })
    equal(noInferredTarget.sends, 0, "permission never supplies missing send target")

    local bodies = fixture()
    bodies.attach()
    assert(bodies.observe({ body = string.rep("x", 2048) }))
    assert(bodies.observe({ body = "y" }))
    bodies.step()
    equal(#assert(Wire.decode(bodies.read("outbox-0.log"))).records, 1, "2048 plus one exceeds the poll budget")
    bodies.step()
    equal(assert(Wire.decode(bodies.read("outbox-1.log"))).records[1][5], "y", "deferred observation stays in order")

    local repaired = fixture()
    repaired.attach()
    assert(repaired.observe())
    repaired.step()
    local original = assert(repaired.read("outbox-0.log"))
    repaired.write("outbox-0.log", "torn")
    for _ = 1, 4 do repaired.step() end
    equal(repaired.read("outbox-0.log"), original, "repair repeats exact publication")
    local recovered = assert(Wire.decode(original))
    repaired.step(nil, { { "ack", "0", recovered.attachment, tostring(recovered.generation), "1", "1" } })
    equal(repaired.engine.state.slots[1], nil, "exact receipt frees repaired slot")

    local rotations = fixture()
    local process = string.rep("a", 32)
    for epoch = 1, 320 do
        rotations.challenge = process .. "-" .. epoch
        rotations.attachment = "attachment_" .. epoch
        rotations.step()
        equal(rotations.engine:status().active, true, "ordered cut recovers")
    end
    rotations.challenge = process .. "-1"
    rotations.step()
    equal(rotations.engine:status().active, false, "old epoch cannot restart")
    local boundary = fixture()
    boundary.attach()
    boundary.now, boundary.milliseconds = boundary.now + 4, boundary.milliseconds + 4000
    boundary.engine:poll()
    equal(boundary.engine:status().active, false, "four seconds without progress")
    boundary.write("inbound.log", "BCP\t2\n")
    boundary.milliseconds = boundary.milliseconds + 1000
    boundary.engine:poll()
    equal(boundary.engine:status().io, "unsupported_version", "new protocol distinguished from corruption")

    -- U+0800 occupies three bytes on disk. Count decoded units advanced
    -- independently of Java's fixed decoder/buffer read-ahead.
    local previousReader, cursor, mark, furthest, closedReader = getFileReader, 0, 0, 0, false
    local function advance(n)
        cursor = cursor + n
        furthest = math.max(furthest, cursor)
        return n
    end
    getFileReader = function()
        return {mark = function() mark = cursor end, reset = function() cursor = mark end,
            skip = function(_, n) return advance(n) end, read = function() advance(1); return 2048 end,
            close = function() closedReader = true end}
    end
    local nonAscii, readError = GameFiles.readBounded("inbound.log", 64)
    getFileReader = previousReader
    equal(nonAscii, nil, "non-ASCII rejected")
    equal(readError, "invalid_frame", "non-ASCII category")
    -- Documented bound, worked by hand for limit 64: sizing advances at most
    -- limit + 1 = 65 UTF-16 units, and each U+0800 unit is 3 source bytes, so
    -- at most 3 * 65 = 195 source bytes (plus the decoder's fixed read-ahead,
    -- which this stub does not model).
    equal(furthest <= 65, true, "unit budget holds before ASCII validation")
    equal(furthest * 3 <= 3 * (64 + 1), true, "source byte budget holds before ASCII validation")
    equal(closedReader, true, "closed hostile input")

    -- A known snapshot skips the pattern check for lines equal to it; any
    -- difference is still checked.
    local realFind, finds = string.find, 0
    local function stubReader(text)
        local at, held = 0, 0
        return {mark = function() held = at end, reset = function() at = held end,
            skip = function(_, n) local m = math.min(n, #text - at); at = at + m; return m end,
            read = function() if at >= #text then return -1 end at = at + 1; return text:byte(at) end,
            readLine = function()
                if at >= #text then return nil end
                local stop = realFind(text, "[\r\n]", at + 1) or #text + 1
                local line = text:sub(at + 1, stop - 1); at = stop - 1; return line
            end, close = function() end}
    end
    string.find = function(...) finds = finds + 1; return realFind(...) end
    local frameText = "BCP\t2\nrecord\ntrailer\n"
    local savedReader = getFileReader
    getFileReader = function() return stubReader(frameText) end
    equal(GameFiles.readBounded("inbound.log", 64), frameText, "unknown read")
    equal(finds, 3, "unknown lines are pattern checked")
    finds = 0
    equal(GameFiles.readBounded("inbound.log", 64, frameText), frameText, "known read")
    equal(finds, 0, "known lines skip pattern check")
    equal(GameFiles.readBounded("inbound.log", 64, "BCP\t2\nrecord\nXXXXXXX\n"), frameText, "partly known read")
    equal(finds, 1, "only the differing line is checked")
    string.find, getFileReader = realFind, savedReader

    local previousWriter, opened, closed, written = getFileWriter, nil, 0, nil
    getFileWriter = function(name, create, append)
        opened = { name, create, append }
        return { write = function(_, bytes) written = bytes end, close = function() closed = closed + 1 end }
    end
    equal(GameFiles.writeTruncated("outbox-0.log", "frame"), true, "game writer invoked")
    equal(opened[1], "BetterChat/outbox-0.log", "fixed game path")
    equal(opened[2], true, "create allowed")
    equal(opened[3], false, "truncate rather than append")
    equal(written, "frame", "exact bytes")
    equal(closed, 1, "closed writer")
    equal(GameFiles.writeTruncated("../outside.log", "frame"), nil, "path rejected")
    getFileWriter = function()
        return { write = function() error("write failed with private text") end, close = function() closed = closed + 1 end }
    end
    local result, category = GameFiles.writeTruncated("control-0.log", "frame")
    equal(result, nil, "failed write")
    equal(category, "write_failed", "redacted write category")
    equal(closed, 2, "closed after failure")
    getFileWriter = previousWriter
end

local ok, failure = xpcall(suite, debug.traceback)
for path in pairs(files) do os.remove(path) end
if not ok then error(failure) end
print("bridge engine: " .. tostring(fixtureCount) .. " scenarios, " .. tostring(assertionCount) .. " assertions passed")
