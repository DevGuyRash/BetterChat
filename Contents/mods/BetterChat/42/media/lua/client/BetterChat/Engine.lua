require("BetterChat/Composer")
require("BetterChat/Roster")
BetterChat = BetterChat or {}
local B, C = BetterChat, BetterChatComposer
local draft = { stream = "say", recipient = "", message = "" }
local listeners, histories, observed = {}, {}, {}
local sources = { nearby = {}, scoreboard = {}, author = {} }
local authorOrder = {}
local observationId = 0
local confirmedTypes = { say = "say", shout = "shout", general = "general" }
local sequence, cycle, cursor = 0, {}, 0
local defaults = {}

function B.composition()
	return { stream = draft.stream, recipient = draft.recipient, message = draft.message }
end

function B.subscribe(fn)
	if not listeners[fn] then
		local count = 0
		for _ in pairs(listeners) do
			count = count + 1
		end
		assert(count < 64, "listener limit")
		listeners[fn] = true
	end
	return function()
		listeners[fn] = nil
	end
end

function B.setComposition(d)
	assert(
		type(d.stream) == "string" and type(d.recipient) == "string" and type(d.message) == "string",
		"invalid composition"
	)
	if draft.stream == d.stream and draft.recipient == d.recipient and draft.message == d.message then
		return
	end
	draft = { stream = d.stream, recipient = d.recipient, message = d.message }
	for fn in pairs(listeners) do
		fn(B.composition())
	end
end

function B.snapshot(source, names)
	sources[source] = names
end

function B.roster(prefix, order)
	B.refreshRoster()
	return BetterChatRoster.search(sources, prefix, order)
end

function B.resetCycle()
	cycle, cursor = {}, 0
end

function B.resetSession()
	sources = { nearby = {}, scoreboard = {}, author = {} }
	histories, observed, authorOrder = {}, {}, {}
	B.resetCycle()
	B.setComposition({ stream = "say", recipient = "", message = "" })
end

function B.cycle(prefix)
	prefix = prefix or ""
	if prefix ~= cycle.prefix or #cycle.rows == 0 then
		cycle = { prefix = prefix, rows = B.roster(prefix) }
		cursor = 0
	end
	if #cycle.rows == 0 then
		return nil
	end
	cursor = cursor % #cycle.rows + 1
	return cycle.rows[cursor].name
end

local function append(list, item, cap)
	if #list == cap then
		table.remove(list, 1)
	end
	list[#list + 1] = item
end

function B.observe(record)
	observationId = observationId + 1
	record.id = observationId
	record.classification = confirmedTypes[record.rawType] or "unknown"
	append(observed, record, 200)
	local name = record.author
	if name and name ~= "" then
		if not sources.author[name] then
			if #authorOrder == 128 then
				sources.author[table.remove(authorOrder, 1)] = nil
			end
			authorOrder[#authorOrder + 1] = name
		end
		sources.author[name] = record.at
	end
end

local function records(list, after)
	local rows = {}
	for _, r in ipairs(list or {}) do
		if not after or r.id > after then
			local copy = {}
			for k, v in pairs(r) do
				copy[k] = v
			end
			rows[#rows + 1] = copy
		end
	end
	return rows
end

function B.messages(after)
	if after and after >= observationId then
		return {}
	end
	return records(observed, after)
end
function B.history(stream)
	return records(histories[stream])
end

function B.canSend()
	local wire, reason = C.payload(draft, B.policy(draft.stream))
	return wire ~= nil, reason
end

function B.send()
	local d = B.composition()
	local policy = B.policy(d.stream)
	local wire, reason = C.payload(d, policy)
	if not wire then
		return false, reason
	end
	sequence = sequence + 1
	local id = sequence
	local ok, result = pcall(B.dispatch, d.stream, wire, policy)
	d.id = id
	d.outcome = ok and "handed-to-game" or "outcome-unknown"
	if ok and d.stream == "whisper" and result ~= d.recipient then
		d.outcome = "parser-rejected"
	end
	histories[d.stream] = histories[d.stream] or {}
	append(histories[d.stream], d, 50)
	if d.outcome == "handed-to-game" then
		B.setComposition({ stream = d.stream, recipient = d.recipient, message = "" })
		return true, d.outcome, id
	end
	return false, d.outcome, id
end

function B.registerSetting(key, default)
	assert(type(key) == "string" and #key <= 64 and #key > 0, "invalid setting key")
	assert(
		type(default) == "boolean" or type(default) == "number" or type(default) == "string",
		"invalid setting default"
	)
	if defaults[key] == nil then
		local count = 0
		for _ in pairs(defaults) do
			count = count + 1
		end
		assert(count < 128, "setting limit")
	end
	defaults[key] = default
end

function B.setting(key)
	local data = B.settingsData()
	local value = data and data[key]
	if type(value) == type(defaults[key]) then
		return value
	end
	return defaults[key]
end

function B.setSetting(key, value)
	if defaults[key] == nil or type(value) ~= type(defaults[key]) or (type(value) == "string" and #value > 1024) then
		return false
	end
	local data = B.settingsData()
	if not data then
		return false
	end
	data[key] = value
	return true
end
return B
