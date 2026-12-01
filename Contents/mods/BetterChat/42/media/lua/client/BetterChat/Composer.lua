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

function C.resolveUnquoted(parsed, raw, rows)
	local folded = raw:lower()
	local longest
	for _, row in ipairs(rows) do
		local name = row.name
		if row.folded:sub(1, #folded) == folded then
			parsed.recipient, parsed.message, parsed.editing = raw, "", true
			return
		end
		if folded:sub(1, #row.folded + 1) == row.folded .. " " and (not longest or #name > #longest) then
			longest = raw:sub(1, #name)
		end
	end
	if longest then
		parsed.recipient, parsed.message = longest, raw:sub(#longest + 2)
	end
end

function C.render(d, streams)
	for _, s in ipairs(streams) do
		if s.name == d.stream then
			local prefix = s.shortCommand or s.command
			if d.stream == "whisper" then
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
