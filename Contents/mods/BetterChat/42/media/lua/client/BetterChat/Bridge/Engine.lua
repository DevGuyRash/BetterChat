local Wire = require("BetterChat/Bridge/Wire")
local State = require("BetterChat/Bridge/State")
local Text = require("BetterChat/Bridge/Text")
local BuildEvidence = require("BetterChat/Bridge/BuildEvidence")

local Engine = {}
Engine.POLL_MILLISECONDS = 1000

local function call(callback, ...)
	local ok, value, reason = pcall(callback, ...)
	if not ok then
		return nil, "adapter_error"
	end
	return value, reason
end

local function supported(evidence)
	if type(evidence) ~= "table" or evidence.connectionIdentity ~= true then
		return nil, "identity_unverified"
	end
	if evidence.boundedRead ~= true then
		return nil, "bounded_read_unverified"
	end
	if evidence.unicodeByteFraming ~= true then
		return nil, "unicode_framing_unverified"
	end
	if type(evidence.observationStreams) ~= "table" or type(evidence.sendStreams) ~= "table" then
		return nil, "streams_unverified"
	end
	return true
end

local function identity(config)
	local value = call(config.identity)
	if type(value) ~= "table" then
		return nil, "identity_unavailable"
	end
	local server = Text.fromGame(value.server, State.LIMITS.nameBytes)
	local account = Text.fromGame(value.account, State.LIMITS.nameBytes)
	if not server or not account then
		return nil, "identity_unavailable"
	end
	return { server = server, account = account, incarnation = value.incarnation }
end

local function selectionRecords(records)
	if type(records) ~= "table" or #records > State.LIMITS.selections then
		return nil, "invalid_selection"
	end
	local result = {}
	for index = 1, #records do
		local record = records[index]
		if type(record) ~= "table" or #record ~= 5 then
			return nil, "invalid_selection"
		end
		local target = Text.fromGame(record[3], State.LIMITS.nameBytes)
		if not target then
			return nil, "invalid_selection"
		end
		result[index] = { record[1], record[2], target, record[4], record[5] }
	end
	return result
end

function Engine.new(config, evidence)
	local enabled, reason = supported(evidence)
	if not enabled then
		return nil, reason
	end
	if
		type(config) ~= "table"
		or type(config.identity) ~= "function"
		or type(config.unixSeconds) ~= "function"
		or type(config.monotonicMilliseconds) ~= "function"
		or type(config.io) ~= "table"
		or type(config.io.readBounded) ~= "function"
		or type(config.io.writeTruncated) ~= "function"
		or type(config.sendGate) ~= "function"
	then
		return nil, "engine_interface_required"
	end
	local connection, error = identity(config)
	if not connection then
		return nil, error
	end
	local mine, selectionError = selectionRecords(config.selections or {})
	if not mine then
		return nil, selectionError
	end
	local state, stateError = State.new({
		incarnation = connection.incarnation,
		server = connection.server,
		account = connection.account,
		selections = mine,
	})
	if not state then
		return nil, stateError
	end
	return setmetatable({
		config = config,
		evidence = evidence,
		state = state,
		lastPoll = nil,
		wireCache = {},
		controlCache = {},
		snapshotCache = {},
		stopped = false,
		ioStatus = "ready",
	}, { __index = Engine })
end

function Engine.productionReady()
	local ready, reason = supported(BuildEvidence)
	if not ready then
		return nil, reason
	end
	if BuildEvidence.livePoll ~= true then
		return nil, "poll_unverified"
	end
	return true
end

function Engine.start(config)
	local ready, reason = Engine.productionReady()
	if not ready then
		return nil, reason
	end
	return Engine.new(config, BuildEvidence)
end

function Engine:_refresh(now)
	local bytes, reason = call(self.config.io.readBounded, "inbound.log", Wire.MAX_FRAME_BYTES, self.acceptedBytes)
	if bytes == nil then
		if reason == "invalid_frame" then
			self.ioStatus = "incompatible_frame"
			self.state:invalidate(self.ioStatus)
			return nil, self.ioStatus
		end
		self.ioStatus = reason == "missing" and "awaiting_companion" or "read_failed"
		if self.state.live then
			self.state:invalidate("inbound_unavailable")
		end
		return nil, self.ioStatus
	end
	if type(bytes) ~= "string" or #bytes > Wire.MAX_FRAME_BYTES then
		self.state:invalidate("read_limit")
		self.ioStatus = "read_limit"
		return nil, self.ioStatus
	end
	if self.acceptedBytes == bytes then
		self.state:tick(now)
		self.ioStatus = "ready"
		return true
	end
	local frame, decodeError = Wire.decode(bytes, self.wireCache)
	if not frame then
		self.ioStatus = decodeError == "unsupported_version" and "unsupported_version" or "incompatible_frame"
		self.state:invalidate(self.ioStatus)
		return nil, self.ioStatus
	end
	local accepted, error = self.state:accept(frame, now, self.snapshotCache)
	if accepted == false then
		self.ioStatus = "conflicting_or_old_snapshot"
		self.state:invalidate(self.ioStatus)
		return nil, self.ioStatus
	end
	if accepted == nil then
		self.ioStatus = error
		return nil, error
	end
	self.acceptedBytes = bytes
	self.ioStatus = "ready"
	return true
end

function Engine:_dispatch(now)
	local command = self.state:command(now)
	if not command then
		return
	end
	if
		self.evidence.sendStreams[command.stream] ~= true
		or (command.stream == "whisper" and self.evidence.whisperCounterpart ~= true)
		or ((command.stream == "faction" or command.stream == "safehouse") and self.evidence.groupTargets ~= true)
	then
		self.state:reject(command.id)
		return
	end
	local consumed, gateOpen = false, true
	local target = command.gameTarget or Text.toGame(command.target, State.LIMITS.nameBytes)
	local body = command.gameBody or Text.toGame(command.body, State.LIMITS.bodyBytes)
	if not target or not body then
		self.state:reject(command.id)
		return
	end
	command.gameTarget, command.gameBody = target, body
	local intent = {
		id = command.id,
		attachment = command.attachment,
		stream = command.stream,
		target = target,
		body = body,
		origin = "companion",
	}
	local function permit()
		if not gateOpen or consumed or self.stopped then
			return false
		end
		local latestNow = call(self.config.unixSeconds)
		if type(latestNow) ~= "number" then
			self.state:invalidate("invalid_clock")
			return false
		end
		if not self:_sameIdentity() or not self:_refresh(latestNow) then
			return false
		end
		if self.state:command(latestNow) ~= command then
			return false
		end
		local current = self.state:consume(command.id, latestNow)
		if not current then
			return false
		end
		consumed = true
		return true
	end
	local ok, outcome, reason = pcall(self.config.sendGate, intent, permit)
	gateOpen = false
	if consumed then
		self.state:complete(command.id, ok and outcome == true and "handed_to_game" or "outcome_unknown")
	elseif not (ok and outcome == false and reason == "deferred") then
		self.state:reject(command.id)
	end
end

function Engine:_sameIdentity()
	local connection = identity(self.config)
	if
		not connection
		or connection.incarnation ~= self.state.incarnation
		or connection.server ~= self.state.server
		or connection.account ~= self.state.account
	then
		self.state:invalidate("connection_changed")
		self.stopped = true
		return false
	end
	return true
end

function Engine:_write(name, frame)
	local bytes = Wire.encode(frame, self.controlCache)
	if not bytes then
		self.ioStatus = "encode_failed"
		return nil
	end
	local written = call(self.config.io.writeTruncated, name, bytes)
	if written ~= true then
		self.ioStatus = "write_failed"
		return nil
	end
	return true
end

function Engine:poll()
	if self.stopped then
		return nil, "stopped"
	end
	local milliseconds = call(self.config.monotonicMilliseconds)
	if type(milliseconds) ~= "number" or milliseconds ~= milliseconds or milliseconds < 0 then
		self.state:invalidate("invalid_clock")
		self.stopped = true
		return nil, "invalid_clock"
	end
	if self.lastPoll and milliseconds < self.lastPoll then
		self.state:invalidate("clock_reversed")
		self.stopped = true
		return nil, "clock_reversed"
	end
	if self.lastPoll and milliseconds - self.lastPoll < Engine.POLL_MILLISECONDS then
		return false, "throttled"
	end
	self.lastPoll = milliseconds
	if not self:_sameIdentity() then
		return nil, "connection_changed"
	end
	local now = call(self.config.unixSeconds)
	if type(now) ~= "number" then
		self.state:invalidate("invalid_clock")
		return nil, "invalid_clock"
	end
	self.state:tick(now)
	self:_refresh(now)
	self:_dispatch(now)
	if self.stopped then
		return nil, "stopped"
	end
	now = call(self.config.unixSeconds)
	if type(now) ~= "number" then
		self.state:invalidate("invalid_clock")
		return nil, "invalid_clock"
	end
	self.state:reserveBatch(now)
	for index = 1, 2 do
		local slot = self.state.slots[index]
		if slot then
			local name = "outbox-" .. tostring(index - 1) .. ".log"
			slot.bytes = slot.bytes or Wire.encode(slot.frame)
			if
				slot.bytes
				and (
					not slot.written
					or (
						milliseconds >= slot.verifyAt
						and call(self.config.io.readBounded, name, Wire.MAX_FRAME_BYTES, slot.bytes) ~= slot.bytes
					)
				)
			then
				slot.written = call(self.config.io.writeTruncated, name, slot.bytes) == true
				if not slot.written then
					self.ioStatus = "write_failed"
				end
			end
			if not slot.verifyAt or milliseconds >= slot.verifyAt then
				slot.verifyAt = milliseconds + 4000
			end
		end
	end
	local control = self.state:control(now)
	if control then
		self:_write("control-" .. tostring((control.generation - 1) % 2) .. ".log", control)
	end
	return true
end

function Engine:observe(observation)
	if self.stopped or type(observation) ~= "table" or self.evidence.observationStreams[observation.stream] ~= true then
		return false, "classification_unverified"
	end
	if observation.stream == "whisper" and self.evidence.whisperCounterpart ~= true then
		return false, "counterpart_unverified"
	end
	if
		(observation.stream == "faction" or observation.stream == "safehouse")
		and self.evidence.groupTargets ~= true
	then
		return false, "target_unverified"
	end
	if not self:_sameIdentity() then
		return false, "connection_changed"
	end
	local now = call(self.config.unixSeconds)
	local target = Text.fromGame(observation.target, State.LIMITS.nameBytes)
	local author = Text.fromGame(observation.author, State.LIMITS.nameBytes)
	if not target or not author then
		return false, "invalid_unicode"
	end
	local normalized = {
		stream = observation.stream,
		target = target,
		author = author,
		classified = observation.classified,
		muted = observation.muted,
		origin = observation.origin,
		routeable = observation.routeable,
		selfEcho = observation.selfEcho,
	}
	local mode, reason = self.state:observationMode(normalized, now)
	if not mode then
		return false, reason
	end
	local body = ""
	if mode == "body" then
		if type(observation.readBody) == "function" then
			body = call(observation.readBody)
		else
			body = observation.body
		end
		body = Text.fromGame(body, State.LIMITS.bodyBytes)
		if not body then
			return false, "invalid_unicode"
		end
	end
	normalized.body = body
	return self.state:observe(normalized, now)
end

function Engine:setSelections(records)
	local mine, reason = selectionRecords(records)
	if not mine then
		return nil, reason
	end
	return self.state:setSelections(mine)
end

function Engine:stop()
	self.state:invalidate("stopped")
	self.stopped = true
end

function Engine:status()
	local status = self.state:status()
	status.io = self.ioStatus
	return status
end

return Engine
