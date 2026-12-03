BetterChatRoster = {}
local R = BetterChatRoster

-- The game's first-pivot quicksort takes quadratic time on an ordered roster.
local function mergeSort(rows, left, right, before, scratch)
	if left >= right then
		return
	end
	local mid = math.floor((left + right) / 2)
	mergeSort(rows, left, mid, before, scratch)
	mergeSort(rows, mid + 1, right, before, scratch)
	if not before(rows[mid + 1], rows[mid]) then
		return
	end
	for i = left, mid do
		scratch[i] = rows[i]
	end
	local a, b = left, mid + 1
	for i = left, right do
		if a > mid then
			break
		end
		if b <= right and before(rows[b], scratch[a]) then
			rows[i] = rows[b]
			b = b + 1
		else
			rows[i] = scratch[a]
			a = a + 1
		end
	end
end

-- A scoreboard reply vouches for who is online for its refresh interval (30 s)
-- plus a margin; after that a name seen only there is not known to be online.
R.SCOREBOARD_FRESH_MS = 45000
-- The most names the client keeps from one scoreboard reply (BetterChatClient).
R.SCOREBOARD_CAP = 256

-- Whether a roster row, given its `sources` (source name to observation time)
-- and the current time, is confirmed online: in the nearby list (replaced on
-- every refresh, so presence means now) or in a scoreboard reply that is fresh.
function R.confirmedOnline(sources, now)
	if not sources then
		return false
	end
	if sources.nearby then
		return true
	end
	local at = sources.scoreboard
	return at ~= nil and now - at <= R.SCOREBOARD_FRESH_MS
end

-- Whether `name` is online at `now`, ignoring case: "online" when the nearby list
-- or a fresh scoreboard reply has it, "offline" only when a fresh scoreboard reply
-- (the whole server) lacks it, otherwise "unknown" (the nearby list alone, a stale
-- or withheld scoreboard, never proves anyone gone). A reply stamps every name
-- with the moment it arrived, so any one stamp dates the reply.
function R.presence(sources, name, now)
	local folded = string.lower(name or "")
	for n in pairs(sources.nearby or {}) do
		if string.lower(n) == folded then
			return "online"
		end
	end
	local count = 0
	for n, at in pairs(sources.scoreboard or {}) do
		if now - at > R.SCOREBOARD_FRESH_MS then
			return "unknown"
		end
		count = count + 1
		if string.lower(n) == folded then
			return "online"
		end
	end
	-- One name may be the player alone (all a server with DisableScoreboard tells an
	-- ordinary player), and a reply at the cap may have lost names: neither is the
	-- whole server. (Someone who joined since the reply, or an admin the server
	-- hides, still reads as offline until the next reply.)
	if count < 2 or count >= R.SCOREBOARD_CAP then
		return "unknown"
	end
	return "offline"
end

-- Whether `fragment` (already lower-cased) starts a word of `folded`: it
-- matches at the start of the name or right after a character that is not a
-- letter or digit. Bytes from 128 up are treated as letters so UTF-8 names do
-- not split mid-character.
function R.startsWord(folded, fragment)
	if fragment == "" then
		return false
	end
	local from = 1
	while true do
		local first = string.find(folded, fragment, from, true)
		if not first then
			return false
		end
		if first == 1 or not string.find(string.sub(folded, first - 1, first - 1), "[%w\128-\255]") then
			return true
		end
		from = first + 1
	end
end

-- The most recent whisper partner, only when they are confirmed online.
-- `outgoing` are send attempts { recipient, at, outcome }; `incoming` are
-- observed messages { author, at, classification }; `online` is a set of exact
-- usernames. Only outgoing lines the game accepted and incoming lines the
-- engine classified as whispers count. The newest partner wins; when they are
-- not online the answer is nil, never an older partner.
function R.lastPartner(outgoing, incoming, online)
	local best, bestAt
	local function consider(name, at)
		if type(name) == "string" and name ~= "" and (not bestAt or at >= bestAt) then
			best, bestAt = name, at
		end
	end
	for _, h in ipairs(outgoing or {}) do
		if h.outcome == "handed-to-game" then
			consider(h.recipient, h.at or 0)
		end
	end
	for _, m in ipairs(incoming or {}) do
		if m.classification == "whisper" and not m.serverAlert and not m.serverAuthor and not m.fromDiscord then
			consider(m.author, m.at or 0)
		end
	end
	if best and online and online[best] then
		return best
	end
	return nil
end

-- Timestamp maps retain evidence independently. Each snapshot replaces one source.
-- With `loose`, a name in which the fragment starts a later word also matches,
-- ranked after every name that starts with it.
function R.search(sources, fragment, order, partners, loose)
	local result, seen = {}, {}
	local typed = fragment
	fragment = string.lower(fragment or "")
	for source, names in pairs(sources) do
		for name, at in pairs(names) do
			local folded = string.lower(name)
			local prefix = string.sub(folded, 1, #fragment) == fragment
			if prefix or (loose and R.startsWord(folded, fragment)) then
				local row = seen[name]
				if not row then
					row = { name = name, folded = folded, sources = {}, lastSeen = at, loose = not prefix }
					seen[name] = row
					result[#result + 1] = row
				end
				row.sources[source] = at
				row.lastSeen = math.max(at, row.lastSeen)
			end
		end
	end
	mergeSort(result, 1, #result, function(a, b)
		if a.loose ~= b.loose then
			return b.loose == true
		end
		if partners then
			if (a.name == typed) ~= (b.name == typed) then
				return a.name == typed
			end
			if (a.folded == fragment) ~= (b.folded == fragment) then
				return a.folded == fragment
			end
		end
		if partners and partners[a.name] ~= partners[b.name] then
			return (partners[a.name] or 0) > (partners[b.name] or 0)
		end
		if order == "recent" and a.lastSeen ~= b.lastSeen then
			return a.lastSeen > b.lastSeen
		end
		local left, right = a.folded, b.folded
		if left == right then
			return a.name < b.name
		end
		return left < right
	end, {})
	return result
end
return R
