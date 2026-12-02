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
local mentionWords = {}
local streams = {}

local function copyDraft(d)
	local copy = { stream = d.stream, recipient = d.recipient, message = d.message }
	if d.recipientSplits then
		copy.recipientSplits = {}
		for i, name in ipairs(d.recipientSplits) do
			copy.recipientSplits[i] = name
		end
	end
	return copy
end

function B.composition()
	return copyDraft(draft)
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

local function sameSplits(a, b)
	if a == b then
		return true
	end
	if not a or not b or #a ~= #b then
		return false
	end
	for i, name in ipairs(a) do
		if name ~= b[i] then
			return false
		end
	end
	return true
end

local function setDraft(d, focus)
	assert(
		type(d.stream) == "string" and type(d.recipient) == "string" and type(d.message) == "string",
		"invalid composition"
	)
	if
		not focus
		and draft.stream == d.stream
		and draft.recipient == d.recipient
		and draft.message == d.message
		and sameSplits(draft.recipientSplits, d.recipientSplits)
	then
		return
	end
	draft = copyDraft(d)
	for fn in pairs(listeners) do
		fn(B.composition(), focus)
	end
end

function B.setComposition(d, focus)
	if d.recipientSplits and d.stream ~= "whisper" then
		return false, "ambiguous-recipient"
	end
	for _, stream in ipairs(streams) do
		if stream.name == d.stream then
			setDraft(d, focus)
			return true
		end
	end
	return false, "unknown-stream"
end

function B.chooseRecipient(raw, name)
	if draft.recipientSplits and draft.message == raw then
		for _, choice in ipairs(draft.recipientSplits) do
			if choice == name and (raw == name or raw:sub(1, #name + 1) == name .. " ") then
				setDraft({ stream = "whisper", recipient = name, message = raw:sub(#name + 2) })
				return true
			end
		end
	end
	return false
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
	setDraft({ stream = "say", recipient = "", message = "" })
end

local function matches(prefix)
	local refresh = prefix ~= cycle.prefix or #cycle.rows == 0
	if not refresh and cursor == 0 and cycle.rows[1].name ~= prefix then
		for _, names in pairs(sources) do
			if names[prefix] then
				refresh = true
				break
			end
		end
	end
	if refresh then
		local partners, attemptedAt = {}, {}
		for i, attempt in ipairs(histories.whisper or {}) do
			if attempt.outcome == "handed-to-game" then
				partners[attempt.recipient] = i
				attemptedAt[attempt.recipient] = attempt.at
			end
		end
		B.refreshRoster()
		local completionSources =
			{ nearby = sources.nearby, scoreboard = sources.scoreboard, author = sources.author, partner = attemptedAt }
		cycle = { prefix = prefix, rows = BetterChatRoster.search(completionSources, prefix, "recent", partners) }
		cursor = 0
	end
	return cycle.rows
end

function B.candidates(prefix)
	local names = {}
	for i, row in ipairs(matches(prefix or "")) do
		names[i] = row.name
	end
	return names, names[1] ~= nil and names[1] == prefix
end

function B.cycle(prefix, step)
	local rows = matches(prefix or "")
	if #rows == 0 then
		return nil
	end
	local index
	if cursor == 0 and (step ~= -1 or rows[1].folded == (prefix or ""):lower()) then
		index = 1
	elseif step == -1 then
		index = cursor <= 1 and #rows or cursor - 1
	else
		index = cursor % #rows + 1
	end
	if step ~= 0 then
		cursor = index
	end
	return rows[index].name, rows[index].name == prefix
end

local function append(list, item, cap)
	if #list == cap then
		table.remove(list, 1)
	end
	list[#list + 1] = item
end

function B.setMentionWords(words)
	mentionWords = {}
	for i = 1, math.min(#words, 32) do
		local word = words[i]
		if type(word) == "string" and #word > 0 and #word <= 128 then
			mentionWords[#mentionWords + 1] = word:lower()
		end
	end
end

local function mentions(text, term)
	if not term or term == "" then
		return false
	end
	local start = 1
	while true do
		local first, last = text:find(term, start, true)
		if not first then
			return false
		end
		if
			(first == 1 or not text:sub(first - 1, first - 1):match("[%w_]"))
			and not text:sub(last + 1, last + 1):match("[%w_]")
		then
			return true
		end
		start = first + 1
	end
end

-- Whether `message` mentions the player: their username, their character's
-- name or a registered word, literal, case-insensitive and whole-word.
function B.mentionsPlayer(message, username, character)
	local text = (message or ""):lower()
	if mentions(text, username and username:lower()) or mentions(text, character and character:lower()) then
		return true
	end
	for _, term in ipairs(mentionWords) do
		if mentions(text, term) then
			return true
		end
	end
	return false
end

function B.observe(record, username, character)
	record.mention = B.mentionsPlayer(record.message, username, character)
	observationId = observationId + 1
	record.id = observationId
	record.classification = confirmedTypes[record.rawType] or "unknown"
	append(observed, record, 200)
	-- Only players can be whispered: server announcements, server-authored
	-- lines and Discord-bridged authors never enter the roster.
	local name = record.author
	if name and name ~= "" and not record.serverAlert and not record.serverAuthor and not record.fromDiscord then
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

function B.bindSend(chatStreams, policyFor, dispatch, now, onLocalSend)
	assert(not B.send, "send gate already installed")
	streams = chatStreams
	function B.canSend()
		local wire, reason = C.payload(draft, policyFor(draft.stream))
		return wire ~= nil, reason
	end

	local function send(d, permit)
		local policy = policyFor(d.stream)
		local wire, reason, body = C.payload(d, policy)
		if not wire then
			return false, reason
		end
		d.at = now()
		if permit and not permit() then
			return false, "permission-revoked"
		end
		local ok, result = pcall(dispatch, d.stream, wire, policy)
		if not ok then
			return false, "outcome-unknown"
		end
		if d.stream == "whisper" and result ~= d.recipient then
			return false, "parser-rejected"
		end
		return true, "handed-to-game", body
	end

	function B.sendRelay(intent, permit)
		if type(permit) ~= "function" or intent.origin ~= "companion" then
			return false, "invalid-intent"
		end
		-- Group dispatch requires a verified group identity at the send point.
		if intent.stream == "faction" or intent.stream == "safehouse" or intent.stream == "yell" then
			return false, "unknown-stream"
		end
		if intent.stream ~= "whisper" and intent.target ~= "" then
			return false, "invalid-recipient"
		end
		local stream = intent.stream == "shout" and "yell" or intent.stream
		local ok, reason = send({ stream = stream, recipient = intent.target, message = intent.body }, permit)
		return ok, reason == "slow-mode" and "deferred" or reason
	end

	function B.send()
		local d = B.composition()
		local ok, outcome, body = send(d)
		if not d.at then
			return false, outcome
		end
		d.outcome = outcome
		sequence = sequence + 1
		local id = sequence
		d.id = id
		histories[d.stream] = histories[d.stream] or {}
		append(histories[d.stream], d, 50)
		if ok then
			if onLocalSend then
				pcall(onLocalSend, d, body)
			end
			B.setComposition({ stream = d.stream, recipient = d.recipient, message = "" })
			return true, d.outcome, id
		end
		return false, d.outcome, id
	end
end
return B
