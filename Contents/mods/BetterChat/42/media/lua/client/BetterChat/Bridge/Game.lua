local Engine = require("BetterChat/Bridge/Engine")
local Files = require("BetterChat/Bridge/GameFiles")
local Evidence = require("BetterChat/Bridge/BuildEvidence")
local Settings

local Game = {}
local engine, player, incarnation, applied, lastTry
local activeBuild = Engine.productionReady()

local function identity()
	if not isClient() or not player or getPlayer() ~= player or player:isDead() then
		return nil
	end
	local host, port, account = getServerIP(), getServerPort(), getClientUsername()
	if not host or host == "" or not port or not port:match("^%d+$") or not account or account == "" then
		return nil
	end
	return { server = host .. ":" .. port, account = account, incarnation = incarnation }
end

local function selections()
	local rows = Settings.relaySelections()
	for _, row in ipairs(rows) do
		row[5] = row[5] == true and "1" or "0"
	end
	return rows
end

local function sameSelections(a, b)
	if #a ~= #b then
		return false
	end
	for i, row in ipairs(a) do
		for j = 1, 5 do
			if row[j] ~= b[i][j] then
				return false
			end
		end
	end
	return true
end

function Game.stop()
	if engine then
		engine:stop()
	end
	engine, player, incarnation, applied, lastTry = nil, nil, nil, nil, nil
end

local function poll()
	if engine then
		engine:poll()
		if engine and engine.stopped then
			Game.stop()
		end
		return
	end
	local now = GameTime.getServerTimeMills()
	if lastTry and now >= lastTry and now - lastTry < Engine.POLL_MILLISECONDS then
		return
	end
	lastTry = now
	local current = getPlayer()
	if not current or current:isDead() or not isClient() then
		return
	end
	player, incarnation = current, getRandomUUID()
	applied = selections()
	engine = Engine.start({
		identity = identity,
		unixSeconds = getTimestamp,
		monotonicMilliseconds = GameTime.getServerTimeMills,
		io = Files,
		sendGate = BetterChat.sendRelay,
		selections = applied,
	})
end

function Game.start()
	Game.stop()
	if activeBuild and isClient() and getCore():getVersionNumber() == "42.22.2" then
		Events.OnTick.Remove(poll)
		Events.OnTick.Add(poll)
	end
end

function Game.disconnect()
	if activeBuild then
		Events.OnTick.Remove(poll)
	end
	Game.stop()
end

if activeBuild then
	Settings = require("BetterChat/UI/Settings")
	Events.OnCreatePlayer.Add(function(index)
		if index == 0 then
			Game.stop()
		end
	end)
	Settings.onChange(function()
		if engine then
			local rows = selections()
			if not sameSelections(rows, applied) then
				if engine:setSelections(rows) then
					applied = rows
				else
					Game.stop()
				end
			end
		end
	end)
end

function Game.received(record)
	if
		not engine
		or record.isLocal ~= false
		or record.serverAuthor ~= false
		or record.serverAlert ~= false
		or record.fromDiscord ~= false
	then
		return
	end
	local stream = record.rawType
	if Evidence.observationStreams[stream] ~= true or stream == "faction" or stream == "safehouse" then
		return
	end
	local account = getClientUsername()
	if not account or account == "" or record.author == account then
		return
	end
	engine:observe({
		stream = stream,
		target = stream == "whisper" and record.author or "",
		author = record.author,
		body = record.message,
		classified = true,
		muted = false,
		origin = "game",
		routeable = true,
		selfEcho = false,
	})
end

function Game.sent(d, body, chat)
	if not engine or d.stream == "faction" or d.stream == "safehouse" then
		return
	end
	local account = getClientUsername()
	if chat:isMuted(account) or (d.stream == "whisper" and chat:isMuted(d.recipient)) then
		return
	end
	engine:observe({
		stream = d.stream == "yell" and "shout" or d.stream,
		target = d.stream == "whisper" and d.recipient or "",
		author = account,
		body = body,
		classified = true,
		muted = false,
		origin = "game",
		routeable = true,
		selfEcho = false,
	})
end

return Game
