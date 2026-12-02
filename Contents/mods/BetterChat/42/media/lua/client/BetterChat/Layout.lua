-- How the composer row's width is shared between its boxes, as a pure function
-- over plain numbers. The name box is never starved: when the row is narrow the
-- stream box shrinks to a short label before the name box gives up room, so the
-- start of the recipient's name is always readable.
local L = {}

L.GAP = 3
-- The name box: a share of the room right of the stream box, within limits.
L.SHARE = 0.34
L.MIN_NAME = 90
L.MAX_NAME = 220
-- The message box gets at least this when the name box is showing and the
-- stream box still has its full label; narrower than that, the stream box
-- shrinks. In the narrowest rows the message box takes what is left (20 at least).
L.MIN_MESSAGE = 120
L.MIN_MESSAGE_NARROW = 60

-- inner: the row's width; chipFull and chipShort: the stream box's width with
-- its widest label and with a short one; withName: whether the name box shows.
-- Returns { short, chip, name, message } (widths; name is 0 when not shown).
function L.row(inner, chipFull, chipShort, withName)
	local short = false
	local chip = chipFull
	if withName and inner - chipFull - 2 * L.GAP - L.MIN_NAME < L.MIN_MESSAGE_NARROW then
		short, chip = true, chipShort
	end
	local room = inner - chip - L.GAP
	if not withName then
		return { short = short, chip = chip, name = 0, message = math.max(20, room) }
	end
	local name =
		math.max(L.MIN_NAME, math.min(math.min(L.MAX_NAME, math.floor(room * L.SHARE)), room - L.GAP - L.MIN_MESSAGE))
	return { short = short, chip = chip, name = name, message = math.max(20, room - name - L.GAP) }
end

return L
