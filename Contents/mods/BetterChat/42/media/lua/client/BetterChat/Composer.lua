BetterChatComposer = {}
local C = BetterChatComposer

function C.quote(name)
	return '"' .. name .. '"'
end

function C.parse(line, streams, fallback)
	local token, rest = line:match("^(/[^ ]*) (.*)$")
	if not token and line:sub(1, 1) == "/" then
		token, rest = line, ""
	end
	local stream = fallback
	if token then
		stream = nil
		for _, s in ipairs(streams) do
			if token .. " " == s.command or token .. " " == s.shortCommand then
				stream = s.name
			end
		end
		if not stream then
			return { stream = "command", recipient = "", message = line }
		end
	else
		rest = line
	end
	local name, editing = "", false
	if stream == "whisper" then
		if rest:sub(1, 1) == '"' then
			local close = rest:find('"', 2, true)
			if not close then
				name, rest, editing = rest:sub(2), "", true
			elseif close == #rest or rest:sub(close + 1, close + 1) == " " then
				name, rest, editing = rest:sub(2, close - 1), rest:sub(close + 2), close == #rest
			else
				return { stream = stream, recipient = rest, message = "", editing = true }
			end
		else
			local split = rest:find(" ", 1, true)
			if split then
				name, rest = rest:sub(1, split - 1), rest:sub(split + 1)
			else
				name, rest, editing = rest, "", true
			end
		end
	end
	return { stream = stream, recipient = name, message = rest, editing = editing }
end

function C.resolveUnquoted(parsed, raw, rows, previousSplits)
	local folded = raw:lower()
	local partial, splits, wholeFirst
	local first = #parsed.recipient:lower()
	local longest = 0
	local function consider(candidate)
		local n = #candidate
		if n == first and candidate == folded:sub(1, first) then
			wholeFirst = true
		end
		if #folded < n and candidate:sub(1, #folded) == folded then
			partial = true
		elseif n > first and folded:sub(1, n) == candidate and (n == #folded or folded:sub(n + 1, n + 1) == " ") then
			splits = splits or {}
			splits[n] = true
			longest = math.max(longest, n)
		end
	end
	for _, row in ipairs(rows) do
		consider(row.folded)
	end
	if previousSplits then
		for _, name in ipairs(previousSplits) do
			consider(name:lower())
		end
	end
	if splits then
		local names = { parsed.recipient }
		-- Case folding can change length. Pair the delimiters to keep the original spelling.
		local rawSpace, foldedSpace = #parsed.recipient + 1, first + 1
		while foldedSpace <= longest do
			rawSpace = raw:find(" ", rawSpace + 1, true) or #raw + 1
			foldedSpace = folded:find(" ", foldedSpace + 1, true) or #folded + 1
			if splits[foldedSpace - 1] then
				names[#names + 1] = raw:sub(1, rawSpace - 1)
			end
		end
		parsed.recipient, parsed.message, parsed.recipientSplits = "", raw, names
	elseif partial then
		parsed.editing = true
		if not (wholeFirst and raw == parsed.recipient .. " ") then
			parsed.recipient, parsed.message = raw, ""
		end
	end
end

function C.render(d, streams)
	for _, s in ipairs(streams) do
		if s.name == d.stream then
			local prefix = s.shortCommand or s.command
			if d.stream == "whisper" then
				if d.recipientSplits then
					return prefix .. d.message
				end
				if d.recipient == "" and d.message == "" then
					return prefix
				end
				prefix = prefix .. C.quote(d.recipient) .. " "
			end
			return prefix .. d.message
		end
	end
	return d.message
end

function C.payload(d, policy)
	if d.recipientSplits then
		return nil, "ambiguous-recipient"
	end
	if policy.reason then
		return nil, policy.reason
	end
	if not d.message:find("%S") then
		return nil, "empty-message"
	end
	local body = d.message
	if not policy.emptyLines then
		body = body:gsub("[\r\n]", " ")
	end
	local wire = body
	if d.stream == "whisper" then
		local name = d.recipient
		if name == "" or name:find('[%c"]') then
			return nil, "invalid-recipient"
		end
		if body:find("[\r\n]") then
			return nil, "multiline-whisper"
		end
		wire = (name:find(" ", 1, true) and C.quote(name) or name) .. " " .. body
	end
	if #wire > policy.limit then
		return nil, "character-limit"
	end
	if policy.cooling then
		return nil, "slow-mode"
	end
	return wire, nil, body
end
return C
