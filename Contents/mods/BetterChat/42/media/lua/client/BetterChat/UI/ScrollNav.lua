-- Pure arithmetic for scrolling the chat: where a jump or a page lands, where
-- the scroll bar, its thumb and the jump buttons sit, and when a held key
-- repeats. Plain numbers in, plain numbers out; nothing here calls the game.
--
-- Scroll offsets follow the game's convention: 0 is the oldest line at the
-- top and -(scrollHeight - areaHeight) is the newest at the bottom.
local ScrollNav = {}

-- Where the jump buttons go. Index order is the settings order.
ScrollNav.MODES = { "off", "ends", "bottom", "top", "tabs" }

-- The buttons and the scroll bar share one column at the right of the text,
-- as wide as a button, so the bar and the buttons line up on both sides.
ScrollNav.SIZE = 16
ScrollNav.GAP = 2
ScrollNav.TRACK_WIDTH = ScrollNav.SIZE
ScrollNav.MIN_THUMB = 14

local function range(scrollH, areaH)
	local r = scrollH - areaH
	if r < 0 then
		return 0
	end
	return r
end

function ScrollNav.scrollable(scrollH, areaH)
	return scrollH > areaH
end

function ScrollNav.atTop(y)
	return y >= -1
end

function ScrollNav.atBottom(y, scrollH, areaH)
	return scrollH <= areaH or y <= -range(scrollH, areaH) + 1
end

-- The offset an action leads to. Actions: "top", "bottom", "pageUp",
-- "pageDown". A page is the visible height less one line, so the line at the
-- edge stays in view.
function ScrollNav.target(action, y, scrollH, areaH, lineH)
	local low = -range(scrollH, areaH)
	local page = areaH - lineH
	if page < lineH then
		page = lineH
	end
	local to = y
	if action == "top" then
		to = 0
	elseif action == "bottom" then
		to = low
	elseif action == "pageUp" then
		to = y + page
	elseif action == "pageDown" then
		to = y - page
	end
	if to > 0 then
		to = 0
	end
	if to < low then
		to = low
	end
	return to
end

-- The scroll bar's thumb in a track `trackH` tall: its top and height. The
-- thumb is as tall as the visible share of the text, never thinner than
-- MIN_THUMB, and sits where the offset is within the scrollable range.
function ScrollNav.thumb(trackH, scrollH, areaH, y)
	local span = range(scrollH, areaH)
	if span == 0 or trackH <= 0 then
		return 0, trackH
	end
	local h = math.floor(trackH * areaH / scrollH)
	if h < ScrollNav.MIN_THUMB then
		h = ScrollNav.MIN_THUMB
	end
	if h > trackH then
		h = trackH
	end
	local top = math.floor((trackH - h) * (-y / span) + 0.5)
	return top, h
end

-- The offset for a thumb dragged so its top is at `top` in the track.
function ScrollNav.offsetFromThumb(top, trackH, thumbH, scrollH, areaH)
	local free = trackH - thumbH
	if free <= 0 then
		return 0
	end
	local share = top / free
	if share < 0 then
		share = 0
	elseif share > 1 then
		share = 1
	end
	return -share * range(scrollH, areaH)
end

-- Where the pieces go, in the chat window's own coordinates.
-- `mode` is where the jump buttons sit (MODES) and `bar` whether the scroll
-- bar is shown; the two are independent (the buttons placed at the bar's ends
-- sit there whether or not the bar is drawn between them). `text` is the text
-- area { x, y, w, h }, whose right edge is the chat's inner right edge, where
-- the column ends; `tabBar` is the tab bar { x, y, w, h, used } (`used` is the
-- right edge of the last tab), or nil when the chat has a single tab and so no
-- bar.
--
-- Returns nil when nothing is drawn, else { up = {x, y}|nil, down = {x, y}|nil,
-- track = {x, y, w, h}|nil, size, reserve }, where `reserve` is the width at
-- the right of the text kept free so nothing covers a letter.
function ScrollNav.layout(mode, bar, text, tabBar)
	mode = mode or "off"
	local size, gap = ScrollNav.SIZE, ScrollNav.GAP
	local right = text.x + text.w - size
	local out = { size = size, reserve = size + 1 }
	local function track(from, to)
		if bar and to - from >= ScrollNav.MIN_THUMB then
			out.track = { x = right, y = from, w = ScrollNav.TRACK_WIDTH, h = to - from }
		end
	end
	local top, bottom = text.y, text.y + text.h
	if mode == "tabs" then
		if tabBar then
			local up = right - size - gap
			-- Buttons that would sit on a tab are not drawn.
			if tabBar.h >= size and up - gap >= tabBar.used then
				local y = tabBar.y + math.floor((tabBar.h - size) / 2)
				out.up, out.down = { x = up, y = y }, { x = right, y = y }
			end
			track(top, bottom)
			if not bar then
				out.reserve = 0
			end
			if not (bar or out.up) then
				return nil
			end
			return out
		end
		-- A single tab has no bar to sit in: use the top of the text instead.
		mode = "top"
	end
	if mode == "ends" then
		out.up = { x = right, y = top }
		out.down = { x = right, y = bottom - size }
		track(top + size + gap, bottom - size - gap)
	elseif mode == "top" then
		out.up = { x = right, y = top }
		out.down = { x = right, y = top + size + gap }
		track(top + 2 * size + 2 * gap, bottom)
	elseif mode == "bottom" then
		local down = bottom - size
		out.up = { x = right, y = down - size - gap }
		out.down = { x = right, y = down }
		track(top, down - size - 2 * gap)
	elseif bar then
		track(top, bottom)
	else
		return nil
	end
	return out
end

ScrollNav.REPEAT_DELAY_MS = 400
ScrollNav.REPEAT_EVERY_MS = 90

-- Press-and-hold for a key polled once a frame. It acts once on the frame that
-- sees it go down. While it stays down, and only when `repeats` is true, it
-- acts again once REPEAT_DELAY_MS have passed and then at most once every
-- REPEAT_EVERY_MS, however many frames that is (a slow frame acts once, not
-- once per missed interval). `state` is one table per key, `{}` at first.
function ScrollNav.keyStep(state, down, now, repeats)
	if not down then
		state.down = false
		return false
	end
	if not state.down then
		state.down = true
		state.next = now + ScrollNav.REPEAT_DELAY_MS
		return true
	end
	if repeats and now >= state.next then
		state.next = now + ScrollNav.REPEAT_EVERY_MS
		return true
	end
	return false
end

-- Which action a polled key means: Page Up and Page Down scroll a page, and
-- with Ctrl jump to the oldest and newest line. The game moves the caret for
-- Home and End even with Ctrl held, so those keys are left alone.
function ScrollNav.keyAction(key, ctrl)
	if key == "pageUp" then
		return ctrl and "top" or "pageUp"
	end
	if key == "pageDown" then
		return ctrl and "bottom" or "pageDown"
	end
	return nil
end

return ScrollNav
