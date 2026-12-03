-- The stream-tabs layout as pure functions over plain tables: which tabs the
-- strip shows, which view a line belongs in, how the active tab follows the
-- composition's stream, where each tab sits, which tabs have unseen lines, and
-- which whisper partners to offer. The widgets and the game live in
-- UI/StreamTabs.lua and UI/View.lua; nothing here calls the game.
--
-- A tab is { id, label }. id is "all" (Everything: every line, today's view)
-- or an engine stream name (say, yell, whisper, faction, safehouse, general,
-- admin). The tab is the box: picking a stream tab makes that stream the
-- composition's stream, and the composition's stream decides the active tab.
local Tabs = {}

Tabs.ALL = "all"
Tabs.ALL_LABEL = "Everything"

-- The type strings the game's own chat types spell for each stream (the enum
-- zombie.network.chat.ChatType has no toString override, so the string is its
-- name; say, shout, general and whisper were also seen arriving in a real
-- game, faction, safehouse and admin come from the game's code alone). This is
-- only for choosing the view a line is shown in. It is deliberately not the
-- engine's classification, which gates the relay and the toasts and still
-- treats whispers, faction, safehouse and admin lines as unknown. Anything
-- else (radio, server, notDefined, no chat object) belongs to no stream tab
-- and shows under Everything only.
local STREAM_OF_TYPE = {
	say = "say",
	shout = "yell",
	whisper = "whisper",
	faction = "faction",
	safehouse = "safehouse",
	general = "general",
	admin = "admin",
}

-- The stream a raw chat type string belongs to, or nil.
function Tabs.streamOf(raw)
	if type(raw) ~= "string" then
		return nil
	end
	return STREAM_OF_TYPE[raw]
end

-- Whether the view `id` shows a line of raw chat type `raw`.
function Tabs.shows(id, raw)
	if id == Tabs.ALL then
		return true
	end
	return Tabs.streamOf(raw) == id
end

function Tabs.has(list, id)
	for i = 1, #list do
		if list[i].id == id then
			return true
		end
	end
	return false
end

-- The tabs to show, left to right. `streams` is the engine's list in its own
-- order ({ id, label, available }), so the strip reads in the order Tab cycles.
-- `enabled` maps an id (or "all") to false for a tab the player turned off;
-- a missing id is on. Unavailable streams have no tab. Everything is shown
-- when it is on, and also whenever the composition's stream `current` has no
-- tab, since a destination the tabs cannot show is only reachable from there
-- (it is never swapped for another one). The list is never empty.
function Tabs.list(streams, enabled, current)
	enabled = enabled or {}
	local tabs, hasCurrent = {}, false
	for i = 1, #streams do
		local s = streams[i]
		if s.available and enabled[s.id] ~= false then
			tabs[#tabs + 1] = { id = s.id, label = s.label }
			if s.id == current then
				hasCurrent = true
			end
		end
	end
	if enabled[Tabs.ALL] ~= false or not hasCurrent then
		table.insert(tabs, 1, { id = Tabs.ALL, label = Tabs.ALL_LABEL })
	end
	return tabs
end

-- Where the active tab goes when the composition's stream becomes `stream`.
-- On a stream tab the tab always follows (to Everything when the new stream
-- has no tab); on Everything it follows only when `follow` is on.
function Tabs.after(active, stream, follow, list)
	if active ~= Tabs.ALL or follow then
		if Tabs.has(list, stream) then
			return stream
		end
		return Tabs.ALL
	end
	return active
end

-- A tab that is no longer in the list gives way to the current stream's tab,
-- else to the first tab. Never changes a tab that is still there.
function Tabs.reconcile(active, list, current)
	if Tabs.has(list, active) then
		return active
	end
	if Tabs.has(list, current) then
		return current
	end
	return list[1].id
end

-- Unseen lines -----------------------------------------------------------
-- Counted per stream (and one slot for lines in no stream) for each vanilla
-- tab. Everything's count is the sum of those, so opening a stream tab can
-- never hide lines of another stream, whatever the counts have saturated at.

Tabs.UNREAD_MAX = 99
local SLOTS_MAX = 64
local NONE = "none"

function Tabs.unread()
	return { byTab = {}, count = 0 }
end

local function slotOf(u, tabID, key, create)
	local per = u.byTab[tabID]
	if not per then
		if not create then
			return nil
		end
		per = {}
		u.byTab[tabID] = per
	end
	local slot = per[key]
	if not slot and create and u.count < SLOTS_MAX then
		slot = { n = 0, m = 0 }
		per[key] = slot
		u.count = u.count + 1
	end
	return slot
end

-- A line of `stream` (nil when it belongs to none) arrived for vanilla tab
-- `tabID`. `shown` is the id of the view on show in that tab, or nil when the
-- chat is hidden or shows another vanilla tab. A line the shown view shows
-- is seen: Everything shows every line, a stream tab its own stream's.
function Tabs.note(u, tabID, stream, mention, shown)
	if shown == Tabs.ALL or (shown ~= nil and shown == stream) then
		return
	end
	local slot = slotOf(u, tabID, stream or NONE, true)
	if slot then
		slot.n = math.min(Tabs.UNREAD_MAX, slot.n + 1)
		slot.m = math.min(Tabs.UNREAD_MAX, slot.m + (mention and 1 or 0))
	end
end

-- The view `key` of vanilla tab `tabID` is on show. Everything clears every
-- stream of that vanilla tab (the lines were there to read); a stream tab
-- clears itself.
function Tabs.seen(u, tabID, key)
	local per = u.byTab[tabID]
	if not per then
		return
	end
	if key == Tabs.ALL then
		for _, slot in pairs(per) do
			slot.n, slot.m = 0, 0
		end
		return
	end
	local own = per[key]
	if own then
		own.n, own.m = 0, 0
	end
end

-- How many unseen lines (at most UNREAD_MAX shown), and whether any mentions
-- you, for a view.
function Tabs.unseen(u, tabID, key)
	local per = u.byTab[tabID]
	if not per then
		return 0, false
	end
	if key ~= Tabs.ALL then
		local slot = per[key]
		if not slot then
			return 0, false
		end
		return slot.n, slot.m > 0
	end
	local n, m = 0, 0
	for _, slot in pairs(per) do
		n, m = n + slot.n, m + slot.m
	end
	return math.min(n, Tabs.UNREAD_MAX), m > 0
end

-- Strip geometry ---------------------------------------------------------

Tabs.MIN_WIDTH = 34

-- Where each tab goes in a strip `avail` wide with `gap` between tabs, given
-- each tab's natural width (the label plus its padding). When they all fit
-- they keep their widths. Otherwise the widest shrink to a common cap, never
-- below MIN_WIDTH; when even that does not fit, they are MIN_WIDTH wide and
-- the strip is shifted so the `active` tab (an index) shows in full.
-- Returns { { x, w }... } and whether the strip is shifted.
function Tabs.place(widths, avail, gap, active)
	local n = #widths
	local out = {}
	local function total(cap)
		local sum = gap * math.max(0, n - 1)
		for i = 1, n do
			sum = sum + math.min(widths[i], cap)
		end
		return sum
	end
	local widest = 0
	for i = 1, n do
		widest = math.max(widest, widths[i])
	end
	local cap = widest
	while cap > Tabs.MIN_WIDTH and total(cap) > avail do
		cap = cap - 1
	end
	cap = math.max(cap, Tabs.MIN_WIDTH)
	local x = 0
	for i = 1, n do
		local w = math.min(widths[i], cap)
		out[i] = { x = x, w = w }
		x = x + w + gap
	end
	local used = x - gap
	if n == 0 or used <= avail then
		return out, false
	end
	local shift = 0
	local a = out[active or 1] or out[1]
	if a.x + a.w > avail then
		shift = math.min(used - avail, a.x + a.w - avail)
	end
	if a.x - shift < 0 then
		shift = a.x
	end
	for i = 1, n do
		out[i].x = out[i].x - shift
	end
	return out, true
end

-- Whisper partners -------------------------------------------------------

Tabs.PARTNERS_MAX = 16

function Tabs.partners()
	return { list = {} }
end

-- A whisper from `name` arrived at `at`. `seen` is true when the Whisper tab
-- was on show, so nothing is waiting. The list keeps the most recent
-- PARTNERS_MAX names, newest last.
function Tabs.heardFrom(p, name, at, seen, text)
	local list = p.list
	local row
	for i = 1, #list do
		if list[i].name == name then
			row = table.remove(list, i)
			break
		end
	end
	row = row or { name = name }
	row.at, row.unseen, row.text = at, not seen, text
	list[#list + 1] = row
	if #list > Tabs.PARTNERS_MAX then
		table.remove(list, 1)
	end
end

-- The Whisper tab is on show or a partner was picked: nothing waits.
function Tabs.heardAll(p, name)
	for i = 1, #p.list do
		if name == nil or p.list[i].name == name then
			p.list[i].unseen = false
		end
	end
end

-- One list of the people to offer, newest first: those you whispered
-- (`sent`, { partner, at, unread }) and those who whispered you (`p`), one
-- row per name. A name's time is the later of the two; `unseen` is set when
-- they whispered you and it has not been looked at.
function Tabs.conversations(sent, p)
	local byName, rows = {}, {}
	local function row(name)
		local r = byName[name]
		if not r then
			r = { partner = name, at = 0, unseen = false }
			byName[name] = r
			rows[#rows + 1] = r
		end
		return r
	end
	for i = 1, #sent do
		local r = row(sent[i].partner)
		if (sent[i].at or 0) >= r.at then
			r.last, r.outgoing = sent[i].last, sent[i].outgoing
		end
		r.at = math.max(r.at, sent[i].at or 0)
		r.unseen = r.unseen or (sent[i].unread or 0) > 0
	end
	for i = 1, #p.list do
		local r = row(p.list[i].name)
		if (p.list[i].at or 0) >= r.at then
			r.last, r.outgoing = p.list[i].text, false
		end
		r.at = math.max(r.at, p.list[i].at or 0)
		r.unseen = r.unseen or p.list[i].unseen == true
	end
	for _, r in ipairs(rows) do
		r.unread = r.unseen and 1 or 0
	end
	table.sort(rows, function(a, b)
		if a.at ~= b.at then
			return a.at > b.at
		end
		return a.partner < b.partner
	end)
	return rows
end

-- Which of the conversations fit in a row `avail` wide, given each chip's
-- width, the gap between chips and the width of the "more" chip. Newest
-- first; the partner `current` (the composition's recipient) is always shown,
-- taking the last place when it would not fit. Returns the indices into
-- `rows` in display order, and whether some rows are not shown.
function Tabs.chips(rows, widths, avail, gap, moreWidth, current)
	local n = #rows
	local placed, used = {}, 0
	for i = 1, n do
		local reserve = (i < n) and (gap + moreWidth) or 0
		local extra = #placed > 0 and gap or 0
		if used + extra + widths[i] + reserve > avail then
			break
		end
		placed[#placed + 1] = i
		used = used + extra + widths[i]
	end
	if #placed == n then
		return placed, false
	end
	local at
	for i = 1, n do
		if rows[i].partner == current then
			at = i
		end
	end
	if at then
		local shown = false
		for _, i in ipairs(placed) do
			shown = shown or i == at
		end
		if not shown then
			-- Make room beside the "more" chip by dropping the oldest shown chips.
			local function width()
				local sum = widths[at] + gap + moreWidth
				for _, i in ipairs(placed) do
					sum = sum + gap + widths[i]
				end
				return sum
			end
			while #placed > 0 and width() > avail do
				table.remove(placed)
			end
			placed[#placed + 1] = at
		end
	end
	return placed, true
end

return Tabs
