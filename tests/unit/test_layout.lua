local L = require("BetterChat/Layout")

-- Wide row: full stream label, the name box a third of what is left.
-- 496 - 97 - 3 = 396 left; 34 % of it is 134; the message gets 396 - 134 - 3 = 259.
local wide = L.row(496, 97, 51, true)
assert(not wide.short and wide.chip == 97 and wide.name == 134 and wide.message == 259)

-- No name box: the message takes everything after the stream box.
local plain = L.row(496, 97, 51, false)
assert(plain.name == 0 and plain.message == 496 - 97 - 3 and not plain.short)

-- 360 px chat (356 inside): 356 - 97 - 3 = 256; a third is 87, raised to the 90 minimum.
local narrow = L.row(356, 97, 51, true)
assert(not narrow.short and narrow.name == 90 and narrow.message == 256 - 90 - 3)

-- 200 px chat (196 inside), the stream box 117 wide with its widest label: it
-- shrinks to the 51 px short label so the name box keeps its 90 px and the
-- message box what is left, rather than the name box being squeezed to nothing.
local tight = L.row(196, 117, 51, true)
assert(tight.short and tight.chip == 51 and tight.name == 90 and tight.message == 196 - 51 - 3 - 90 - 3)

-- A row so narrow that nothing fits keeps the name box and leaves the message box its floor.
local tiny = L.row(120, 117, 51, true)
assert(tiny.short and tiny.name == 90 and tiny.message == 20)

-- The name box never goes under its minimum or over its maximum.
for inner = 150, 900, 10 do
	local r = L.row(inner, 100, 50, true)
	assert(r.name >= 90 and r.name <= 220, inner)
end
