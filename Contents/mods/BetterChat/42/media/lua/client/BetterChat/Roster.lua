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

-- Timestamp maps retain evidence independently. Each snapshot replaces one source.
function R.search(sources, fragment, order, partners)
	local result, seen = {}, {}
	local typed = fragment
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
	mergeSort(result, 1, #result, function(a, b)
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
