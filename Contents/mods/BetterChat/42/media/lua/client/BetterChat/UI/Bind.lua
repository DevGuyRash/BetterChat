-- Binds the UI port to the engine's public API (the global BetterChat, see
-- docs/engine.md). All translation between the engine's vocabulary and the
-- UI's lives here: stream names to labels, reason codes to sentences, roster
-- sources to sections.
local Port = require("BetterChat/UI/Port")

local Bind = {}

local LABELS = {
	say = "Say",
	yell = "Shout",
	whisper = "Whisper",
	faction = "Faction",
	safehouse = "Safehouse",
	general = "All",
	admin = "Admin",
}

local REASONS = {
	disconnected = "Not connected to a server",
	["unknown-stream"] = "Not a chat stream",
	["stream-unavailable"] = "Not available to you right now",
	["wrong-tab"] = "Lives on another chat tab",
	["empty-message"] = "Type a message",
	["invalid-recipient"] = "This name can't be whispered",
	["multiline-whisper"] = "Whispers must be one line",
	["character-limit"] = "Too long for this server",
	["slow-mode"] = "Slow mode",
	["parser-rejected"] = "The game couldn't read that name",
	["invalid-intent"] = "Couldn't send that",
	["invalid-command"] = "Commands must be one line",
	["ambiguous-recipient"] = "Choose who the whisper is for",
	["outcome-unknown"] = "Not sure it was sent; check before sending again",
	["permission-revoked"] = "Relaying that was switched off",
}

function Bind.reason(code)
	if not code then
		return nil
	end
	-- An empty name box is not a bad name: say what to do instead.
	if code == "invalid-recipient" and BetterChat.composition().recipient == "" then
		return "Choose who to whisper"
	end
	return REASONS[code] or code
end

local function commandFor(name)
	for _, s in ipairs(ISChat.allChatStreams) do
		if s.name == name then
			return string.gsub(s.shortCommand or s.command, "%s+$", "")
		end
	end
	return nil
end

-- The roster section for a name: the freshest observation's source.
function Bind.sourceOf(row, now)
	local best, at = "author", -1
	for source, t in pairs(row.sources or {}) do
		if t > at then
			best, at = source, t
		end
	end
	if best == "author" then
		return "seen"
	end
	-- A scoreboard reply that has gone stale no longer says the name is online.
	-- The name falls back to its remaining evidence: seen in chat, or, when the
	-- scoreboard was the only evidence, listed earlier.
	if not BetterChatRoster.confirmedOnline(row.sources, now) then
		return row.sources and row.sources.author and "seen" or "listed"
	end
	return best
end

local pinned, pinCount = {}, 0
local MAX_PINS = 32

-- Widgets ask for streams and the composition several times a frame. Stream
-- availability changes rarely, so it is cached briefly; the composition is
-- cached until the engine reports a change.
local STREAM_TTL_MS = 250
local streamCache, streamCacheAt = nil, -1
local compCache = nil
local convCache = nil

local function recentRecipients()
	local seen, order = {}, {}
	local list = BetterChat.history("whisper")
	for i = #list, 1, -1 do
		local r = list[i].recipient
		if r and r ~= "" and not seen[r] then
			seen[r] = true
			order[#order + 1] = r
		end
	end
	return seen
end

local function compose(changes)
	local d = BetterChat.composition()
	for k, v in pairs(changes) do
		d[k] = v
	end
	BetterChat.setComposition(d)
end

-- The words a typed letter may start for a stream, built once per stream.
local namesFor = {}
local function streamNames(name)
	local names = namesFor[name]
	if not names then
		names = { name, (string.gsub(commandFor(name) or "", "^/", "")) }
		namesFor[name] = names
	end
	return names
end

local api = {}

function api.streams()
	local now = getTimestampMs()
	if streamCache and now - streamCacheAt < STREAM_TTL_MS then
		return streamCache
	end
	local rows = {}
	for _, s in ipairs(BetterChat.streams()) do
		if LABELS[s.name] then
			rows[#rows + 1] = {
				id = s.name,
				label = LABELS[s.name],
				command = commandFor(s.name),
				-- Other words a typed letter may start: the stream's id and
				-- command word ("yell" for the stream labelled "Shout").
				names = streamNames(s.name),
				available = s.available,
				reason = Bind.reason(s.reason),
			}
		end
	end
	streamCache, streamCacheAt = rows, now
	return rows
end

function api.composition()
	if not compCache then
		local d = BetterChat.composition()
		compCache = {
			stream = d.stream,
			recipient = d.recipient ~= "" and d.recipient or nil,
			text = d.message,
			-- Set while a pasted or recalled /w line could name more than
			-- one account; the player has to choose.
			splits = d.recipientSplits,
		}
	end
	return compCache
end

function api.setStream(id)
	-- The engine pre-fills the last whisper partner when this becomes a whisper.
	return BetterChat.selectStream(id)
end
function api.setRecipient(name)
	local d = BetterChat.composition()
	d.recipient = name or ""
	-- Naming the recipient settles a pending split: the whole pasted text
	-- stays as the message, shown in the message box, and goes to that name.
	d.recipientSplits = nil
	BetterChat.setComposition(d)
end
function api.chooseRecipient(raw, name)
	return BetterChat.chooseRecipient(raw, name)
end

function api.setText(text)
	compose({ message = text or "" })
end

function api.complete(fragment, step, seed)
	if not fragment or fragment == "" then
		return nil
	end
	-- The engine ranks candidates once; step 0 previews exactly what the next
	-- Tab will pick without moving the cycle.
	return BetterChat.cycle(fragment, step, seed)
end

-- The name to show as a suggestion for what was typed, and whether it only
-- matches the start of a later word (so it does not extend the typed text).
function api.suggest(fragment)
	return BetterChat.suggest(fragment)
end

-- Candidates for a fragment and whether the first is exactly the fragment.
function api.candidates(fragment)
	return BetterChat.candidates(fragment)
end

-- Poll the game for who is online (the engine throttles the work) and say
-- whether the set of known names changed since `seen`; returns the new version.
function api.rosterTick()
	if BetterChat.refreshRoster then
		BetterChat.refreshRoster()
	end
	return BetterChat.rosterVersion()
end

function api.confirmedCount()
	return BetterChat.confirmedCount(getTimestampMs())
end

function api.resetCompletion()
	BetterChat.resetCycle()
end

function api.roster(query)
	local recent = recentRecipients()
	local rows = {}
	local now = getTimestampMs()
	for _, r in ipairs(BetterChat.roster(query, "recent")) do
		rows[#rows + 1] = {
			username = r.name,
			source = Bind.sourceOf(r, now),
			seenAgo = r.lastSeen and math.max(0, math.floor((now - r.lastSeen) / 1000)) or nil,
			pinned = pinned[r.name] == true,
			recent = recent[r.name] == true,
		}
	end
	-- Pinned names stay listed even when no source has seen them lately.
	for name in pairs(pinned) do
		local found = false
		for i = 1, #rows do
			if rows[i].username == name then
				found = true
				break
			end
		end
		local q = string.lower(query or "")
		if not found and string.sub(string.lower(name), 1, #q) == q then
			rows[#rows + 1] = { username = name, source = "pinned", pinned = true }
		end
	end
	return rows
end

function api.setPinned(name, on)
	if on and not pinned[name] then
		if pinCount >= MAX_PINS then
			return false
		end
		pinCount = pinCount + 1
		pinned[name] = true
	elseif not on and pinned[name] then
		pinCount = pinCount - 1
		pinned[name] = nil
	end
	return true
end

function api.canSend()
	local ok, reason = BetterChat.canSend()
	return ok, Bind.reason(reason)
end

function api.send()
	local ok, outcome = BetterChat.send()
	return ok, Bind.reason(outcome)
end

function api.slowModeRemainingMs()
	local chat = ISChat.instance
	if not chat or not chat.timerMessageSlowMode then
		return 0
	end
	return math.max(0, chat.timerMessageSlowMode - getTimestampMs())
end

function api.characterLimit()
	local options = getServerOptions and getServerOptions()
	return options and options:getInteger("ChatMessageCharacterLimit") or nil
end

-- Mirrors the engine's own wire rule (BetterChatComposer.payload).
function api.recipientProblem(name)
	if not name or name == "" then
		return nil
	end
	if string.find(name, '[%c"]') then
		return "This name can't be whispered"
	end
	return nil
end

local readUpTo = 0

-- Rebuilt at most twice a second; between rebuilds the window reads the
-- cached rows, so an open conversations window costs nothing per frame.
local CONV_TTL_MS = 500
local convAt = -1

function api.conversations()
	local now = getTimestampMs()
	if convCache and now - convAt < CONV_TTL_MS then
		return convCache
	end
	convAt = now
	local byPartner, order = {}, {}
	local function touch(partner, at, text, outgoing)
		local row = byPartner[partner]
		if not row then
			row = { partner = partner, unread = 0 }
			byPartner[partner] = row
			order[#order + 1] = row
		end
		if not row.at or at >= row.at then
			row.at, row.last, row.outgoing = at, text, outgoing
		end
		return row
	end
	for _, h in ipairs(BetterChat.history("whisper")) do
		-- Only attempts the game accepted; rejected or uncertain ones are not
		-- a conversation line.
		if h.recipient ~= "" and h.outcome == "handed-to-game" then
			touch(h.recipient, h.at or 0, h.message, true)
		end
	end
	for _, m in ipairs(BetterChat.messages()) do
		-- Only whispers the engine has classified count; unknown stays out.
		if m.classification == "whisper" and m.author then
			local row = touch(m.author, m.at or 0, m.message, false)
			if m.id > readUpTo then
				row.unread = row.unread + 1
			end
		end
	end
	table.sort(order, function(a, b)
		return (a.at or 0) > (b.at or 0)
	end)
	convCache = order
	return order
end

function api.markConversationsRead()
	local all = BetterChat.messages()
	if #all > 0 then
		readUpTo = all[#all].id
	end
	convCache = nil
end

function api.whisperTo(name)
	-- Keep whatever the player had typed; only the destination changes.
	compose({ stream = "whisper", recipient = name })
	if ISChat.instance then
		ISChat.instance:focus()
	end
	Port.changed("composition")
end

function Bind.install()
	if Bind.done then
		return
	end
	Bind.done = true
	Port.bind(api)
	-- The engine's halo note for a rejected send uses the same sentences.
	BetterChat.reasonText = Bind.reason
	-- The engine passes focus == "recipient" when a typed /w still needs a
	-- name, so the recipient box can take the cursor.
	BetterChat.subscribe(function(_, focus)
		compCache = nil
		Port.changed("composition")
		if focus == "recipient" then
			Port.changed("wants-recipient")
		end
	end)
end

-- Forget per-server state when the connection ends.
function Bind.reset()
	pinned, pinCount = {}, 0
	streamCache, compCache, convCache = nil, nil, nil
	readUpTo = 0
end

return Bind
