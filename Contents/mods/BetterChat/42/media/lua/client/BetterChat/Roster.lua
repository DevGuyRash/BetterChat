BetterChatRoster = {}
local R = BetterChatRoster

-- Timestamp maps retain evidence independently. Each snapshot replaces one source.
function R.search(sources, fragment, order, partners)
	local result, seen = {}, {}
	fragment = string.lower(fragment or "")
	for source, names in pairs(sources) do
		for name, at in pairs(names) do
			local folded = string.lower(name)
			if string.sub(folded, 1, #fragment) == fragment then
				local row = seen[name]
				if not row then
					row = { name = name, folded = folded, sources = {}, lastSeen = at }
					seen[name] = row
					result[#result + 1] = row
				end
				row.sources[source] = at
				row.lastSeen = math.max(at, row.lastSeen)
			end
		end
	end
	table.sort(result, function(a, b)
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
	end)
	return result
end
return R
