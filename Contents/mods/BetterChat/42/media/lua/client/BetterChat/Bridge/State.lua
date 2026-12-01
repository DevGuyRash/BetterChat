local Wire = require "BetterChat/Bridge/Wire"
local State = {}

State.LIMITS = {
    selections = 16,
    queuedObservations = 128,
    batchRecords = 8,
    pendingCommands = 32,
    commandIdentities = 256,
    bodyBytes = 2048,
    nameBytes = 128,
    idBytes = 128,
    heartbeatSeconds = 4,
    commandLifetimeSeconds = 120,
    counter = 2147483647,
}

local exportStreams = {
    general = true, whisper = true, say = true, shout = true, faction = true,
    safehouse = true, radio = true, admin = true, server = true,
}
local sendStreams = {
    general = true, whisper = true, say = true, shout = true, faction = true,
    safehouse = true, admin = true,
}
local targeted = { whisper = true, faction = true, safehouse = true }
local statuses = {
    queued = true, rejected = true, expired = true,
    handed_to_game = true, outcome_unknown = true,
}

local function text(value, maximum, empty)
    return type(value) == "string" and #value <= maximum and Wire.validUtf8(value)
        and (empty or #value > 0) and not string.find(value, "[%z\1-\31\127]")
end

local function number(value, minimum)
    if type(value) ~= "string" or not string.match(value, "^%d+$") then return nil end
    local parsed = tonumber(value)
    if not parsed or parsed < minimum or parsed > State.LIMITS.counter or parsed ~= math.floor(parsed) then return nil end
    if tostring(parsed) ~= value then return nil end
    return parsed
end

local function time(value)
    return type(value) == "number" and value == value and value >= 0
        and value <= State.LIMITS.counter
end

local function attachment(value, empty)
    return type(value) == "string" and #value <= 64 and (empty or #value > 0)
        and not string.find(value, "[^A-Za-z0-9_-]")
end

local function key(stream, target)
    return stream .. "\0" .. target
end

local function selection(record)
    if type(record) ~= "table" or #record ~= 5 or record[1] ~= "select"
        or not exportStreams[record[2]] or not text(record[3], State.LIMITS.nameBytes, true)
        or (record[4] ~= "off" and record[4] ~= "notice" and record[4] ~= "body")
        or (record[5] ~= "0" and record[5] ~= "1") then return nil end
    if record[2] ~= "whisper" and (targeted[record[2]] == true) ~= (record[3] ~= "") then return nil end
    if record[5] == "1" and not sendStreams[record[2]] then return nil end
    return { stream = record[2], target = record[3], mode = record[4], speak = record[5] == "1" }
end

local function selections(records)
    if type(records) ~= "table" or #records > State.LIMITS.selections then return nil end
    local result = {}
    local ordered = {}
    for index = 1, #records do
        local item = selection(records[index])
        if not item or result[key(item.stream, item.target)] then return nil end
        result[key(item.stream, item.target)] = item
        ordered[#ordered + 1] = { "select", item.stream, item.target, item.mode, item.speak and "1" or "0" }
    end
    return result, ordered
end

local function permission(self, stream, target)
    local mine = self.selections[key(stream, target)]
    local grant = self.grants[key(stream, target)]
    if stream == "whisper" then
        mine = mine or self.selections[key(stream, "")]
        grant = grant or self.grants[key(stream, "")]
    end
    if not mine or not grant then return "off", false end
    local mode = "off"
    if mine.mode ~= "off" and grant.mode ~= "off" then
        mode = mine.mode == "body" and grant.mode == "body" and "body" or "notice"
    end
    return mode, mine.speak and grant.speak
end

local function sameGrants(left, right)
    for name, item in pairs(left) do
        local other = right[name]
        if not other or item.mode ~= other.mode or item.speak ~= other.speak then return false end
    end
    for name in pairs(right) do if not left[name] then return false end end
    return true
end

local function discardPending(self, outcome)
    for index = 1, #self.pending do
        local command = self.pending[index]
        self.seen[command.id] = outcome
    end
    self.pending = {}
    self.observations = {}
end

local function stop(self, reason)
    if self.attachment ~= "" then self.retired[self.attachment] = true end
    discardPending(self, "rejected")
    self.live = false
    self.reason = reason
end

function State.new(config)
    if type(config) ~= "table" or not attachment(config.incarnation)
        or not text(config.server, State.LIMITS.nameBytes) or not text(config.account, State.LIMITS.nameBytes) then
        return nil, "identity_required"
    end
    local mine, ordered = selections(config.selections or {})
    if not mine then return nil, "invalid_selection" end
    local self = {
        incarnation = config.incarnation, server = config.server, account = config.account,
        selections = mine, selectionRecords = ordered, grants = {}, challenge = "", attachment = "",
        revision = "", inboundGeneration = 0, lastHeartbeat = nil, lastNow = nil,
        live = false, reason = "awaiting_companion", pending = {}, seen = {}, seenCount = 0,
        presentCommands = {}, observations = {}, slots = {}, slotGenerations = { 0, 0 },
        nextSequence = 1, controlGeneration = 0, dropped = 0, retired = {}, processEpochs = {}, challenges = {}, challengeCount = 0,
        attachments = {}, attachmentCount = 0,
    }
    return setmetatable(self, { __index = State })
end

function State:setSelections(records)
    local mine, ordered = selections(records)
    if not mine then return nil, "invalid_selection" end
    self.selections = mine
    self.selectionRecords = ordered
    self.observations = {}
    local keep = {}
    for index = 1, #self.pending do
        local command = self.pending[index]
        local _, speak = permission(self, command.stream, command.target)
        if speak then keep[#keep + 1] = command else self.seen[command.id] = "rejected" end
    end
    self.pending = keep
    return true
end

function State:tick(now)
    if not time(now) then stop(self, "invalid_clock"); return nil, self.reason end
    if self.lastNow and now < self.lastNow then
        if self.attachment ~= "" then self.retired[self.attachment] = true end
        stop(self, "clock_reversed")
        return nil, self.reason
    end
    self.lastNow = now
    if self.lastHeartbeat and now - self.lastHeartbeat >= State.LIMITS.heartbeatSeconds then
        stop(self, "companion_stale")
    end
    return self.live
end

local function parseSnapshot(frame)
    if type(frame) ~= "table" or not attachment(frame.attachment)
        or type(frame.generation) ~= "number" or frame.generation < 1
        or frame.generation > State.LIMITS.counter or frame.generation ~= math.floor(frame.generation)
        or type(frame.records) ~= "table" or #frame.records < 1 or #frame.records > 64 then return nil end
    local policy = frame.records[1]
    if type(policy) ~= "table" or #policy ~= 4 or policy[1] ~= "policy"
        or not attachment(policy[2]) or not attachment(policy[3], true)
        or (policy[3] == "" and policy[4] ~= "0") or (policy[3] ~= "" and policy[4] ~= "1") then return nil end
    local grants = {}
    local commands = {}
    local acknowledgements = {}
    for index = 2, #frame.records do
        local record = frame.records[index]
        if type(record) ~= "table" then return nil end
        if record[1] == "select" then
            grants[#grants + 1] = record
        elseif record[1] == "send" then
            if #record ~= 6 or not text(record[2], State.LIMITS.idBytes) or not sendStreams[record[3]]
                or not text(record[4], State.LIMITS.nameBytes, true) or not text(record[5], State.LIMITS.bodyBytes)
                or not number(record[6], 0) then return nil end
        elseif record[1] == "ack" then
            if #record ~= 6 or (record[2] ~= "0" and record[2] ~= "1")
                or not text(record[3], State.LIMITS.idBytes) or not number(record[4], 1)
                or not number(record[5], 1) or not number(record[6], 1) then return nil end
            acknowledgements[#acknowledgements + 1] = record
        else return nil end
        if record[1] == "send" then
            commands[#commands + 1] = {
                id = record[2], stream = record[3], target = record[4], body = record[5],
                expires = number(record[6], 0),
            }
        end
    end
    if #commands > State.LIMITS.pendingCommands then return nil end
    local grantMap = selections(grants)
    if not grantMap then return nil end
    local ids = {}
    for index = 1, #commands do
        local command = commands[index]
        if ids[command.id] or (targeted[command.stream] == true) ~= (command.target ~= "") then return nil end
        ids[command.id] = true
    end
    return { incarnation = policy[2], attachment = policy[3], revision = policy[4], grants = grantMap,
        commands = commands, acknowledgements = acknowledgements, ids = ids }
end

function State:accept(frame, now, cache)
    self:tick(now)
    if not time(now) or (self.lastNow and now < self.lastNow) then return nil, "invalid_clock" end
    local snapshot = cache and cache.records == frame.records and cache.snapshot or parseSnapshot(frame)
    if cache then cache.records, cache.snapshot = frame.records, snapshot end
    if not snapshot then stop(self, "incompatible_snapshot"); return nil, self.reason end
    if snapshot.incarnation ~= self.incarnation then stop(self, "wrong_incarnation"); return nil, self.reason end
    if self.challenge == frame.attachment and frame.generation <= self.inboundGeneration then return false, "unchanged" end
    if self.challenge == frame.attachment and snapshot.attachment == self.attachment and snapshot.revision == self.revision
        and not sameGrants(self.grants, snapshot.grants) then stop(self, "policy_revision_required"); return nil, self.reason end
    local process, epoch = string.match(frame.attachment, "^(%x+)%-(%d+)$")
    local ordered = process and #process == 32 and number(epoch, 1)
    if ordered and self.challenge ~= frame.attachment then
        local previous = self.processEpochs[process]
        if previous and (process ~= self.process or ordered <= previous) then stop(self, "retired_challenge"); return nil, self.reason end
        if not previous and self.challengeCount >= State.LIMITS.commandIdentities then stop(self, "process_capacity"); return nil, self.reason end
        if not previous then self.challengeCount = self.challengeCount + 1 end
        self.process = process
        self.processEpochs[process] = ordered
        self.attachments, self.attachmentCount, self.retired = {}, 0, {}
    end
    if snapshot.attachment ~= "" and not self.attachments[snapshot.attachment] then
        if self.attachmentCount >= State.LIMITS.commandIdentities then stop(self, "attachment_capacity"); return nil, self.reason end
        self.attachments[snapshot.attachment] = true
        self.attachmentCount = self.attachmentCount + 1
    end
    if self.challenge ~= frame.attachment then
        if not ordered and (self.challenges[frame.attachment] or self.challengeCount >= State.LIMITS.commandIdentities) then
            stop(self, "retired_challenge"); return nil, self.reason
        end
        if not ordered then
            self.challenges[frame.attachment] = true
            self.challengeCount = self.challengeCount + 1
        end
        if self.attachment ~= "" then self.retired[self.attachment] = true end
        discardPending(self, "rejected")
        self.seen, self.seenCount = {}, 0
        self.attachment = ""
    elseif snapshot.attachment ~= self.attachment then
        if self.attachment ~= "" then self.retired[self.attachment] = true end
        discardPending(self, "rejected")
        self.seen, self.seenCount = {}, 0
    elseif snapshot.revision ~= self.revision then
        discardPending(self, "rejected")
    end
    self.challenge, self.inboundGeneration = frame.attachment, frame.generation
    self.attachment, self.revision = snapshot.attachment, snapshot.revision
    self.grants, self.lastHeartbeat = snapshot.grants, now
    self.presentCommands = snapshot.ids
    if self.attachment == "" then stop(self, "awaiting_attachment")
    elseif self.retired[self.attachment] then stop(self, "retired_attachment")
    else self.live, self.reason = true, "active" end
    for index = 1, #snapshot.acknowledgements do
        local ack = snapshot.acknowledgements[index]
        local slot = self.slots[tonumber(ack[2]) + 1]
        if slot and slot.frame.attachment == ack[3] and slot.frame.generation == tonumber(ack[4])
            and slot.frame.firstSequence == tonumber(ack[5])
            and slot.frame.firstSequence + #slot.frame.records - 1 == tonumber(ack[6]) then
            self.slots[tonumber(ack[2]) + 1] = nil
        end
    end
    local pending = {}
    for index = 1, #self.pending do
        local command = self.pending[index]
        if snapshot.ids[command.id] then
            local unchanged = false
            for currentIndex = 1, #snapshot.commands do
                local current = snapshot.commands[currentIndex]
                if current.id == command.id then
                    unchanged = current.stream == command.stream and current.target == command.target
                        and current.body == command.body and current.expires == command.expires
                end
            end
            local _, speak = permission(self, command.stream, command.target)
            if self.live and speak and unchanged and command.expires > now then
                pending[#pending + 1] = command
            else self.seen[command.id] = command.expires <= now and "expired" or "rejected" end
        else self.seen[command.id] = "rejected" end
    end
    self.pending = pending
    for index = 1, #snapshot.commands do
        local command = snapshot.commands[index]
        if not self.seen[command.id] then
            if self.seenCount >= State.LIMITS.commandIdentities then
                self.retired[self.attachment] = true
                stop(self, "command_identity_capacity")
                return nil, self.reason
            end
            self.seenCount = self.seenCount + 1
            local _, speak = permission(self, command.stream, command.target)
            if command.expires <= now then self.seen[command.id] = "expired"
            elseif not self.live or not speak or command.expires > now + State.LIMITS.commandLifetimeSeconds then
                self.seen[command.id] = "rejected"
            elseif #self.pending >= State.LIMITS.pendingCommands then self.seen[command.id] = "rejected"
            else
                command.attachment, command.revision = self.attachment, self.revision
                self.seen[command.id] = "queued"
                self.pending[#self.pending + 1] = command
            end
        end
    end
    return true
end

function State:observationMode(observation, now)
    self:tick(now)
    if not self.live or type(observation) ~= "table" or observation.classified ~= true
        or observation.muted ~= false or observation.origin ~= "game" or observation.selfEcho ~= false
        or not exportStreams[observation.stream] or not text(observation.target, State.LIMITS.nameBytes, true)
        or not text(observation.author, State.LIMITS.nameBytes) then return nil, "not_exportable" end
    if (targeted[observation.stream] == true) ~= (observation.target ~= "") then return nil, "unrouteable" end
    if observation.stream == "whisper" and observation.routeable ~= true then return nil, "unrouteable" end
    local mode = permission(self, observation.stream, observation.target)
    if mode == "off" then return nil, "export_off" end
    return mode
end

function State:observe(observation, now)
    local mode, error = self:observationMode(observation, now)
    if not mode then return false, error end
    local body = ""
    if mode == "body" then
        if not text(observation.body, State.LIMITS.bodyBytes, true) then return false, "body_limit" end
        body = observation.body
    end
    if #self.observations >= State.LIMITS.queuedObservations then
        self.dropped = math.min(State.LIMITS.counter, self.dropped + 1)
        return false, "overflow"
    end
    self.observations[#self.observations + 1] = { "chat", observation.stream, observation.target, observation.author,
        body, mode, string.format("%.0f", math.floor(now)) }
    return true
end

function State:reserveBatch(now)
    self:tick(now)
    if not self.live or #self.observations == 0 then return nil end
    while #self.observations > 0 and now - tonumber(self.observations[1][7]) >= State.LIMITS.commandLifetimeSeconds do
        table.remove(self.observations, 1)
        self.dropped = math.min(State.LIMITS.counter, self.dropped + 1)
    end
    if #self.observations == 0 then return nil end
    local index = not self.slots[1] and 1 or (not self.slots[2] and 2 or nil)
    if not index then return nil end
    local count, bodyBytes = 0, 0
    for index = 1, math.min(State.LIMITS.batchRecords, #self.observations) do
        bodyBytes = bodyBytes + #self.observations[index][5]
        if bodyBytes > State.LIMITS.bodyBytes then break end
        count = index
    end
    if self.slotGenerations[index] >= State.LIMITS.counter or self.nextSequence + count - 1 > State.LIMITS.counter then
        self.retired[self.attachment] = true
        stop(self, "sequence_exhausted")
        return nil
    end
    local records = {}
    for record = 1, count do records[record] = table.remove(self.observations, 1) end
    self.slotGenerations[index] = self.slotGenerations[index] + 1
    local frame = { attachment = self.attachment, generation = self.slotGenerations[index], firstSequence = self.nextSequence, records = records }
    self.nextSequence = self.nextSequence + count
    self.slots[index] = { frame = frame, written = false }
    return index - 1, self.slots[index]
end

function State:command(now)
    self:tick(now)
    while #self.pending > 0 do
        local command = self.pending[1]
        local _, speak = permission(self, command.stream, command.target)
        if command.expires <= now then
            self.seen[command.id] = "expired"
            table.remove(self.pending, 1)
        elseif not self.live or not speak or command.attachment ~= self.attachment or command.revision ~= self.revision then
            self.seen[command.id] = "rejected"
            table.remove(self.pending, 1)
        else return command end
    end
    return nil
end

function State:consume(id, now)
    local command = self:command(now)
    if not command or command.id ~= id then return nil, "rejected" end
    table.remove(self.pending, 1)
    self.seen[id] = "outcome_unknown"
    return command
end

function State:complete(id, status)
    if not statuses[status] or status == "queued" or self.seen[id] ~= "outcome_unknown" then return nil, "invalid_outcome" end
    self.seen[id] = status
    return true
end

function State:reject(id)
    if self.pending[1] and self.pending[1].id == id then table.remove(self.pending, 1) end
    if self.seen[id] == "queued" then self.seen[id] = "rejected" end
end

function State:control(now)
    self:tick(now)
    if self.controlGeneration >= State.LIMITS.counter then stop(self, "control_sequence_exhausted"); return nil end
    self.controlGeneration = self.controlGeneration + 1
    local records = { { "hello", self.server, self.account, self.challenge, self.live and self.attachment or "", self.revision } }
    for index = 1, #self.selectionRecords do records[#records + 1] = self.selectionRecords[index] end
    records[#records + 1] = { "drops", tostring(self.dropped) }
    local ids = {}
    for id in pairs(self.presentCommands) do ids[#ids + 1] = id end
    table.sort(ids)
    for index = 1, #ids do
        local status = self.seen[ids[index]]
        if status then records[#records + 1] = { "result", ids[index], status } end
    end
    return { attachment = self.incarnation, generation = self.controlGeneration, firstSequence = 1, records = records }
end

function State:status()
    return { state = self.reason, active = self.live, dropped = self.dropped,
        queuedObservations = #self.observations, queuedCommands = #self.pending }
end

function State:invalidate(reason)
    stop(self, reason or "stopped")
end

return State
