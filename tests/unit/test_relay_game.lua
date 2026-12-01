-- A new game callback, a local send and a companion command share one attachment.
local files, events = {}, {}
local player = { isDead = function() return false end }
local now, serial, selectionChanged = 1000, 0, nil
local allow = true
local account = "My Account"
getPlayer = function() return player end
getClientUsername = function() return account end
isClient = function() return true end
getCore = function() return { getVersionNumber = function() return "42.22.2" end } end
getServerIP = function() return "127.0.0.1" end
getServerPort = function() return "16261" end
getTimestamp = function() return now end
GameTime = { getServerTimeMills = function() return now * 1000 end }
getRandomUUID = function() serial = serial + 1; return "game-" .. serial end
local function event(name)
	return { Add = function(f) events[name] = f end, Remove = function() events[name] = nil end }
end
Events = { OnTick = event("tick"), OnCreatePlayer = event("create") }
package.loaded["BetterChat/UI/Settings"] = {
	relaySelections = function()
		return allow and { { "select", "whisper", "", "body", true } } or {}
	end,
	onChange = function(f) selectionChanged = f end,
}
package.loaded["BetterChat/Bridge/GameFiles"] = {
	readBounded = function(name) return files[name] end,
	writeTruncated = function(name, bytes) files[name] = bytes; return true end,
}
package.loaded["BetterChat/Bridge/BuildEvidence"] = {
	livePoll = true, connectionIdentity = true, boundedRead = true, unicodeByteFraming = true,
	observationStreams = { whisper = true }, sendStreams = { whisper = true }, whisperCounterpart = true,
}
local B = require("BetterChat/Engine")
local Game = require("BetterChat/Bridge/Game")
local Wire = require("BetterChat/Bridge/Wire")
local wires = {}
local cooling, disconnectOnSend = false, false
local chat = { isMuted = function() return false end }
B.bindSend({ { name = "whisper" } }, function() return { limit = 256, cooling = cooling } end,
	function(_, wire)
		wires[#wires + 1] = wire
		if disconnectOnSend then Game.disconnect() end
		return "Other Account"
	end, getTimestamp, function(d, body) Game.sent(d, body, chat) end)
local function whisper(author, body)
	Game.received({ rawType = "whisper", author = author, message = body, isLocal = false,
		serverAuthor = false, serverAlert = false, fromDiscord = false })
end
local function publish(generation, attached, command)
	local records = { { "policy", "game-1", attached and "session" or "", attached and "1" or "0" },
		{ "select", "whisper", "", "body", "1" } }
	if command then records[3] = { "send", type(command) == "string" and command or "reply", "whisper", "Other Account", "/help", "1100" } end
	files["inbound.log"] = assert(Wire.encode({ attachment = "challenge", generation = generation, firstSequence = 1, records = records }))
	now = now + 1
	events.tick()
end
isClient = function() return false end
Game.start()
assert(events.tick == nil)
isClient = function() return true end
Game.start()
events.tick()
whisper("Before", "before approval")
publish(1, false)
publish(2, true)
local d = { stream = "whisper", recipient = "Other Account", message = "from\nkeyboard" }
assert(B.setComposition(d) and B.send())
d.message = "unfinished draft"
B.setComposition(d)
whisper(account, "from keyboard")
whisper("Other Account", "from peer")
selectionChanged() -- applying an unrelated option preserves queued chat
cooling = true
publish(3, true, true)
assert(#wires == 1)
local rows = assert(Wire.decode(files["outbox-0.log"])).records
assert(#rows == 2)
assert(rows[1][3] == "Other Account" and rows[1][4] == account and rows[1][5] == "from keyboard")
assert(rows[2][3] == "Other Account" and rows[2][4] == "Other Account" and rows[2][5] == "from peer")
cooling = false
publish(4, true, true)
assert(#wires == 2 and wires[2] == '"Other Account" /help')
assert(B.composition().message == "unfinished draft" and B.composition().recipient == "Other Account")
assert(#B.history("whisper") == 1)
publish(5, true, true)
assert(#wires == 2)
allow = false
selectionChanged()
whisper("Other Account", "after revoke")
publish(6, true, true)
assert(files["outbox-1.log"] == nil)
allow = true
selectionChanged()
disconnectOnSend = true
local firstControl, secondControl = files["control-0.log"], files["control-1.log"]
publish(7, true, "disconnect")
assert(events.tick == nil and #wires == 3)
assert(files["control-0.log"] == firstControl and files["control-1.log"] == secondControl)
Game.start()
events.tick()
events.create(0)
events.tick()
assert(serial == 3 and #wires == 3)
Game.disconnect()
assert(events.tick == nil)
