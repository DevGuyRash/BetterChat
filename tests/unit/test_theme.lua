-- Every theme's text is legible: at least 4.5:1 (WCAG AA for body text)
-- against each background it is drawn on. Backgrounds are composited the way
-- the widgets draw them: the chat panel at full opacity (the chat's own
-- opacity setting can only lower it, as it does vanilla's), the boxes, menus
-- and highlights over it.
UIFont = UIFont or { Small = 1, Medium = 2, Code = 3, Large = 4 }
local Theme = require("BetterChat/UI/Theme")

-- WCAG 2 relative luminance and contrast ratio.
local function channel(c)
	if c <= 0.03928 then
		return c / 12.92
	end
	return ((c + 0.055) / 1.055) ^ 2.4
end
local function luminance(c)
	return 0.2126 * channel(c.r) + 0.7152 * channel(c.g) + 0.0722 * channel(c.b)
end
local function ratio(a, b)
	local la, lb = luminance(a), luminance(b)
	if la < lb then
		la, lb = lb, la
	end
	return (la + 0.05) / (lb + 0.05)
end
local function over(top, under)
	local a = top.a or 1
	return {
		r = top.r * a + under.r * (1 - a),
		g = top.g * a + under.g * (1 - a),
		b = top.b * a + under.b * (1 - a),
		a = 1,
	}
end

-- The formula against values worked out by hand: white on black is
-- (1 + 0.05) / (0 + 0.05) = 21; #777777 (0.4667) has luminance
-- ((0.4667 + 0.055) / 1.055) ^ 2.4 = 0.1845, so on white 1.05 / 0.2345 = 4.48.
local white, black = { r = 1, g = 1, b = 1 }, { r = 0, g = 0, b = 0 }
assert(math.abs(ratio(white, black) - 21) < 1e-9)
local grey = { r = 119 / 255, g = 119 / 255, b = 119 / 255 }
assert(math.abs(ratio(grey, white) - 4.48) < 0.01)
-- Half-transparent white over black is 0.5 grey.
assert(over({ r = 1, g = 1, b = 1, a = 0.5 }, black).r == 0.5)

local MIN = 4.5
local STREAMS = { "say", "shout", "whisper", "faction", "safehouse", "general", "admin", "radio", "server" }
local failures, report = {}, {}

for _, id in ipairs(Theme.order) do
	local t = Theme.themes[id]
	local panel = { r = t.panel.r, g = t.panel.g, b = t.panel.b, a = 1 }
	local menu = over(t.menu, panel)
	local backgrounds = {
		panel = panel,
		input = over(t.input, panel),
		menu = menu,
		selected = over(t.selected, menu),
		hover = over(t.hover, menu),
		tab = over(t.selected, panel),
	}
	-- Menus float over the game's scene at their own alpha: the worst case is a
	-- bright one (white), with the row highlights on top.
	local menuBright = over(t.menu, white)
	backgrounds.menuBright = menuBright
	backgrounds.selectedBright = over(t.selected, menuBright)
	backgrounds.hoverBright = over(t.hover, menuBright)
	-- What is drawn on what (names of theme tokens; "streams" is every stream accent).
	local pairsToCheck = {
		panel = { "text", "dim", "faint", "accent", "streams" },
		input = { "text", "dim", "faint", "warn", "bad", "good", "streams" },
		menu = { "text", "dim", "faint", "streams" },
		selected = { "text", "streams" },
		hover = { "text", "streams" },
		tab = { "text", "streams" },
		-- Menu labels, headings and hints; a highlighted row's hint is drawn dim.
		menuBright = { "text", "dim", "faint" },
		selectedBright = { "text", "dim" },
		hoverBright = { "text", "dim" },
	}
	local worst, worstName = math.huge, ""
	for bgName, names in pairs(pairsToCheck) do
		local bg = backgrounds[bgName]
		for _, name in ipairs(names) do
			local list = {}
			if name == "streams" then
				for _, s in ipairs(STREAMS) do
					list[#list + 1] = { "stream " .. s, t.streams[s] }
				end
			else
				list[1] = { name, t[name] }
			end
			for _, entry in ipairs(list) do
				local r = ratio(entry[2], bg)
				if r < worst then
					worst, worstName = r, entry[1] .. " on " .. bgName
				end
				if r < MIN then
					failures[#failures + 1] = string.format("%s: %s on %s is %.2f", id, entry[1], bgName, r)
				end
			end
		end
	end
	report[#report + 1] = string.format("%s lowest %.2f (%s)", id, worst, worstName)
end

print(table.concat(report, "\n"))
assert(#failures == 0, "below " .. MIN .. ":1\n" .. table.concat(failures, "\n"))
