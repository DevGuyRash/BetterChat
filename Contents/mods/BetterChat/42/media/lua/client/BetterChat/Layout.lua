-- How the composer row's width is shared between its boxes, as a pure function
-- over plain numbers. The name box is never starved and the row never overflows:
-- when the row is narrow the stream box shrinks (to three letters, then to one)
-- before the name box gives up room, and the message box takes only what is left.
local L = {}

L.GAP = 3
-- The name box: a share of the room right of the stream box, within limits.
L.SHARE = 0.34
L.MAX_NAME = 220
-- The message box gets at least this when the name box is showing and the
-- stream box still has its full label; narrower than that, the stream box
-- shrinks.
L.MIN_MESSAGE = 120
L.MIN_MESSAGE_NARROW = 40

-- inner: the row's width. chips: the stream box's width with its whole label,
-- three letters and one letter. minName: the narrowest the name box may be (the
-- start of a name must show in the font). withName: whether the name box shows.
-- Returns { level, chip, name, message }: level is nil, 1 or 2 (how far the
-- stream label shrank); name is 0 when not shown; the three always add up to no
-- more than `inner` with their gaps (the message box may be 0 when nothing fits).
function L.row(inner, chips, minName, withName)
	local level = nil
	local chip = chips[1]
	if withName then
		for i = 1, 3 do
			chip = chips[i]
			level = i > 1 and i - 1 or nil
			if inner - chip - 2 * L.GAP - minName >= L.MIN_MESSAGE_NARROW then
				break
			end
		end
	end
	local room = inner - chip - L.GAP
	if not withName then
		return { level = level, chip = chip, name = 0, message = math.max(0, room) }
	end
	local name =
		math.max(minName, math.min(math.min(L.MAX_NAME, math.floor(room * L.SHARE)), room - L.GAP - L.MIN_MESSAGE))
	local message = room - name - L.GAP
	if message < 0 then
		name, message = math.max(0, room - L.GAP), 0
	end
	return { level = level, chip = chip, name = name, message = message }
end

return L
