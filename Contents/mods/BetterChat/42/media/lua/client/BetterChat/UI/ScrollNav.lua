-- Pure arithmetic for scrolling the chat: where a jump or a page lands, where
-- the jump buttons sit, and when a held key repeats. Plain numbers in, plain
-- numbers out; nothing here calls the game.
--
-- Scroll offsets follow the game's convention: 0 is the oldest line at the
-- top and -(scrollHeight - areaHeight) is the newest at the bottom.
local ScrollNav = {}

-- Where the jump buttons go. Index order is the settings order.
ScrollNav.MODES = { "off", "ends", "bottom", "top", "tabs" }

ScrollNav.SIZE = 18
ScrollNav.GAP = 2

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

-- Where the two buttons go, in the chat window's own coordinates.
-- `text` is the text area { x, y, w, h }; `bar` is the tab bar
-- { x, y, w, h, used } (`used` is the right edge of the last tab), or nil
-- when the chat has a single tab and so no bar. Returns nil for "off" or when
-- the buttons would not fit, else { up = { x, y }, down = { x, y }, size,
-- reserve } where `reserve` is the width at the right of the text kept free
-- so the buttons never cover a letter.
function ScrollNav.layout(mode, text, bar)
	if mode == "off" or mode == nil then
		return nil
	end
	local size, gap = ScrollNav.SIZE, ScrollNav.GAP
	local right = text.x + text.w - size
	if mode == "tabs" then
		if bar then
			local down = bar.x + bar.w - size - 1
			local up = down - size - gap
			-- Buttons that would sit on a tab are not drawn.
			if bar.h < size or up - gap < bar.used then
				return nil
			end
			local y = bar.y + math.floor((bar.h - size) / 2)
			return { up = { x = up, y = y }, down = { x = down, y = y }, size = size, reserve = 0 }
		end
		-- A single tab has no bar to sit in: use the top of the text instead.
		mode = "top"
	end
	local reserve = size + 1
	if mode == "ends" then
		return {
			up = { x = right, y = text.y },
			down = { x = right, y = text.y + text.h - size },
			size = size,
			reserve = reserve,
		}
	elseif mode == "top" then
		return {
			up = { x = right, y = text.y },
			down = { x = right, y = text.y + size + gap },
			size = size,
			reserve = reserve,
		}
	elseif mode == "bottom" then
		local down = text.y + text.h - size
		return {
			up = { x = right, y = down - size - gap },
			down = { x = right, y = down },
			size = size,
			reserve = reserve,
		}
	end
	return nil
end

local REPEAT_DELAY_MS, REPEAT_EVERY_MS = 400, 90

-- Press-and-hold for a key polled once a frame: fires on the press, then
-- repeats after a delay. `state` is one table per key, `{}` at first.
function ScrollNav.keyStep(state, down, now)
	if not down then
		state.down = false
		return false
	end
	if not state.down then
		state.down = true
		state.next = now + REPEAT_DELAY_MS
		return true
	end
	if now >= state.next then
		state.next = now + REPEAT_EVERY_MS
		return true
	end
	return false
end

-- Which action a polled key means: Page Up, Page Down, and Ctrl+Home or
-- Ctrl+End for the oldest and newest line. Plain Home and End stay with the
-- text box.
function ScrollNav.keyAction(key, ctrl)
	if key == "pageUp" or key == "pageDown" then
		return key
	end
	if ctrl and key == "home" then
		return "top"
	end
	if ctrl and key == "end" then
		return "bottom"
	end
	return nil
end

return ScrollNav
