-- The recipient picker: a search box over the roster, grouped by how we know
-- each name. The roster is not an "online" oracle, so each row says where the
-- name came from and how fresh it is instead of pretending to know.
require("ISUI/ISTextEntryBox")
local Theme = require("BetterChat/UI/Theme")
local ListPopup = require("BetterChat/UI/ListPopup")
local Port = require("BetterChat/UI/Port")
local Draw = require("BetterChat/UI/Draw")

local RecipientPicker = {}

-- Section order and titles. Sources come from the engine's roster.
local SECTIONS = {
	{ id = "pinned", title = "Pinned" },
	{ id = "recent", title = "Recent" },
	{ id = "online", title = "Online" },
	{ id = "nearby", title = "Nearby" },
	{ id = "seen", title = "Seen in chat" },
	{ id = "listed", title = "Listed earlier" },
}

local function sectionOf(entry)
	if entry.pinned then
		return "pinned"
	end
	if entry.recent then
		return "recent"
	end
	if entry.source == "scoreboard" then
		return "online"
	end
	if entry.source == "nearby" then
		return "nearby"
	end
	if entry.source == "listed" then
		return "listed"
	end
	return "seen"
end

local function ago(seconds)
	if not seconds then
		return nil
	end
	if seconds < 60 then
		return "now"
	end
	if seconds < 3600 then
		return math.floor(seconds / 60) .. "m"
	end
	return math.floor(seconds / 3600) .. "h"
end

local function hintFor(entry)
	local parts = {}
	if entry.displayName and entry.displayName ~= entry.username then
		parts[#parts + 1] = entry.displayName
	end
	local a = ago(entry.seenAgo)
	if a and sectionOf(entry) ~= "online" then
		parts[#parts + 1] = a
	end
	if #parts == 0 then
		return nil
	end
	return table.concat(parts, "  ")
end

local function buildRows(query, picker)
	local entries = Port.roster(query)
	local bySection = {}
	for i = 1, #entries do
		local e = entries[i]
		local s = sectionOf(e)
		bySection[s] = bySection[s] or {}
		bySection[s][#bySection[s] + 1] = e
	end
	local rows = {}
	for _, sec in ipairs(SECTIONS) do
		local list = bySection[sec.id]
		if list and #list > 0 then
			-- Headers only help when the list is browsed, not while searching.
			if query == "" then
				rows[#rows + 1] = { section = true, label = sec.title }
			end
			for i = 1, #list do
				local e = list[i]
				local problem = Port.recipientProblem(e.username)
				rows[#rows + 1] = {
					key = e.username,
					username = e.username,
					label = e.username,
					hint = hintFor(e),
					disabled = problem ~= nil,
					reason = problem,
					onSecondary = function(_row)
						Port.setPinned(e.username, not e.pinned)
						picker:refresh()
					end,
				}
			end
		end
	end
	if #rows == 0 then
		rows[1] = {
			section = true,
			label = query == "" and "No players known yet" or "No match. Press Enter to use it as typed.",
		}
	end
	return rows
end

-- Open a picker anchored to `anchor` (an ISUIElement). `onPick(username)`
-- receives the choice; typing a name nobody knows and pressing Enter uses it
-- as typed, because the roster can be incomplete.
function RecipientPicker.open(anchor, initialQuery, onPick, onClose, freshEnter)
	local t = Theme.get()
	local font = Draw.rowFont(t.font)
	local fh = getTextManager():getFontHeight(font)
	local searchH = fh + 10
	local picker = {}

	local search = ISTextEntryBox:new(initialQuery or "", 0, 0, 200, searchH)
	search.font = font
	search:initialise()
	search:instantiate()
	search:setPlaceholderText("Search players")
	search:setUIName("chat text entry (BetterChat search)")
	search.backgroundColor = { r = t.input.r, g = t.input.g, b = t.input.b, a = t.input.a }
	search.borderColor = { r = t.inputBorder.r, g = t.inputBorder.g, b = t.inputBorder.b, a = t.inputBorder.a }

	local popup = ListPopup:new({
		rows = buildRows(initialQuery or "", picker),
		minWidth = math.max(220, anchor.width),
		maxVisible = 9,
		header = search,
		headerHeight = searchH + 2,
		onPick = function(row)
			onPick(row.username)
		end,
		onClose = function()
			if search:isFocused() then
				search:unfocus()
			end
			if onClose then
				onClose()
			end
		end,
	})
	popup:initialise()
	popup:instantiate()

	-- Exposed so the lab can read the rows and the search box's focus.
	picker.popup, picker.search = popup, search

	function picker:refresh()
		popup:setRows(buildRows(search:getInternalText() or "", picker))
	end

	function picker:close()
		popup:close()
	end

	function picker:isOpen()
		return popup:isOpen()
	end

	search.onTextChange = function()
		picker:refresh()
	end
	search.onPressUp = function()
		popup:move(-1)
	end
	search.onPressDown = function()
		popup:move(1)
	end
	search.onCommandEntered = function()
		-- A held Enter repeats; only the press itself picks.
		if freshEnter and not freshEnter() then
			return
		end
		if not popup:activate() then
			local typed = search:getInternalText()
			if typed and typed ~= "" and not Port.recipientProblem(typed) then
				popup:close()
				onPick(typed)
			end
		end
	end
	search.onOtherKey = function(_, key)
		if key == Keyboard.KEY_ESCAPE then
			search:unfocus()
			popup:close()
		end
	end

	popup:openAt(anchor:getAbsoluteX(), anchor:getAbsoluteY(), anchor.width, anchor.height, true)
	search:focus()
	return picker
end

return RecipientPicker
