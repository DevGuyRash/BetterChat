local L = require("BetterChat/Layout")

local function total(r)
	return r.chip + r.name + r.message + (r.name > 0 and 2 or 1) * L.GAP
end

-- Wide row: full stream label, the name box a third of what is left.
-- 496 - 97 - 3 = 396 left; 34 % of it is 134; the message gets 396 - 134 - 3 = 259.
local chips = { 97, 51, 31 }
local wide = L.row(496, chips, 90, true)
assert(not wide.level and wide.chip == 97 and wide.name == 134 and wide.message == 259)

-- No name box: the message takes everything after the stream box.
local plain = L.row(496, chips, 90, false)
assert(plain.name == 0 and plain.message == 496 - 97 - 3 and not plain.level)

-- 360 px chat (356 inside): 356 - 97 - 3 = 256; a third is 87, raised to the 90 minimum.
local narrow = L.row(356, chips, 90, true)
assert(not narrow.level and narrow.name == 90 and narrow.message == 256 - 90 - 3)

-- 200 px chat (196 inside), the stream box 117 wide with its widest label: it
-- shrinks to the short label so the name box keeps its 90 px.
local tight = L.row(196, { 117, 51, 31 }, 90, true)
assert(tight.level == 1 and tight.chip == 51 and tight.name == 90 and tight.message == 196 - 51 - 3 - 90 - 3)

-- A row too narrow even then: the stream box shrinks to one letter, the name
-- box keeps its minimum, and nothing runs past the row.
local tiny = L.row(160, { 117, 51, 31 }, 90, true)
assert(tiny.level == 2 and tiny.chip == 31 and tiny.name == 90 and tiny.message == 160 - 31 - 3 - 90 - 3)
assert(total(tiny) <= 160)

-- The installed Large font's measures at 200 px: a name box that needs 159 px to
-- show three letters and an ellipsis, a one-letter stream box 42 px wide. Nothing
-- fits, so the name box takes what is left and the message box none: the row ends
-- exactly at the edge instead of running past it.
local large = { 9 * 18 + 24, 3 * 18 + 24, 18 + 24 }
local big = L.row(196, large, 159, true)
assert(big.level == 2 and big.chip == 42 and big.message == 0 and big.name == 196 - 42 - 3 - 3, big.name)
assert(total(big) == 196)
-- With room for it, the minimum holds (112 px: three letters in a smaller font).
local fits = L.row(300, large, 112, true)
assert(fits.name >= 112 and total(fits) <= 300)

-- The name box never goes under its minimum or over its maximum while there is room for it.
for inner = 250, 900, 10 do
	local r = L.row(inner, { 100, 50, 30 }, 90, true)
	assert(r.name >= 90 and r.name <= 220 and total(r) <= inner, inner)
end
