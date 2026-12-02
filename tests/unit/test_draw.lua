-- Draw.fit cuts text to a width with an ellipsis and never splits a UTF-8 character.
local measure = {
	MeasureStringX = function(_, _, text)
		return #text * 7
	end,
}
getTextManager = function()
	return measure
end
local Draw = require("BetterChat/UI/Draw")

assert(Draw.fit(1, "short", 100) == "short")
-- 5 bytes plus "..." is 56 px; 6 would be 63 px.
assert(Draw.fit(1, "abcdefghij", 60) == "abcde...")
-- Eight two-byte letters at 60 px would keep 5 bytes, which ends mid-character:
-- the cut steps back to 4 bytes (two whole letters).
local wide = string.rep(string.char(195, 128), 8)
assert(Draw.fit(1, wide, 60) == string.rep(string.char(195, 128), 2) .. "...")
assert(Draw.fit(1, wide, 1) == "...")
