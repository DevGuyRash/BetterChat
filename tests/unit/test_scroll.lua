-- Scrolling arithmetic. Every expected value is worked out by hand from the
-- game's convention (ISUIElement:setYScroll): 0 at the oldest line, and
-- -(scrollHeight - areaHeight) at the newest.
local N = require("BetterChat/UI/ScrollNav")

-- A 1000 px text in a 200 px area scrolls 800 px; a page is 200 - 14 = 186.
assert(N.target("top", -300, 1000, 200, 14) == 0)
assert(N.target("bottom", -300, 1000, 200, 14) == -800)
assert(N.target("pageUp", -300, 1000, 200, 14) == -114)
assert(N.target("pageDown", -300, 1000, 200, 14) == -486)
assert(N.target("pageUp", -100, 1000, 200, 14) == 0, "a page up clamps at the oldest line")
assert(N.target("pageDown", -700, 1000, 200, 14) == -800, "a page down clamps at the newest line")
assert(N.target("bottom", 0, 150, 200, 14) == 0, "text that fits has nowhere to scroll")
assert(N.target("pageDown", 0, 150, 200, 14) == 0)
assert(N.target("pageUp", -50, 1000, 10, 14) == -36, "a page is never less than one line")

assert(N.atTop(0) and N.atTop(-1) and not N.atTop(-2))
assert(N.atBottom(-800, 1000, 200) and N.atBottom(-799, 1000, 200) and not N.atBottom(-798, 1000, 200))
assert(N.atBottom(0, 150, 200), "text that fits is at its bottom")
assert(N.scrollable(1000, 200) and not N.scrollable(200, 200))

-- Layouts for a 480 x 150 text area at (0, 40), whose right edge (480) is the
-- chat's inner right edge: one 16 px column for the buttons and the bar, at
-- x = 480 - 16 = 464, buttons 2 px apart. Top 40, bottom 190.
local text = { x = 0, y = 40, w = 480, h = 150 }
local function at(p)
	return p.x .. "," .. p.y
end
local function rect(r)
	return r.x .. "," .. r.y .. "," .. r.w .. "," .. r.h
end
local ends = N.layout("ends", true, text, nil)
-- down at 190 - 16 = 174; the bar from 40 + 16 + 2 = 58 to 174 - 2 = 172.
assert(at(ends.up) == "464,40" and at(ends.down) == "464,174" and ends.reserve == 17)
assert(rect(ends.track) == "464,58,16,114", "the track runs between the buttons")
assert(ends.up.x + ends.size == 480 and ends.track.x + ends.track.w == 480, "the column ends at the inner right edge")
-- Top: down at 40 + 18 = 58, the bar from 58 + 18 = 76 to 190.
local top = N.layout("top", true, text, nil)
assert(at(top.up) == "464,40" and at(top.down) == "464,58" and rect(top.track) == "464,76,16,114")
-- Bottom: down at 174, up at 174 - 18 = 156, the bar from 40 to the up button's top less the
-- gap, 156 - 2 = 154.
local bottom = N.layout("bottom", true, text, nil)
assert(at(bottom.up) == "464,156" and at(bottom.down) == "464,174" and rect(bottom.track) == "464,40,16,114")
assert(N.layout("off", false, text, nil) == nil and N.layout(nil, false, text, nil) == nil)
local barOnly = N.layout("off", true, text, nil)
assert(barOnly.up == nil and barOnly.down == nil and rect(barOnly.track) == "464,40,16,150" and barOnly.reserve == 17)

-- The bar off: the buttons stay where they were, and no bar is drawn between them.
for _, mode in ipairs({ "ends", "top", "bottom" }) do
	local on, off = N.layout(mode, true, text, nil), N.layout(mode, false, text, nil)
	assert(off.track == nil, mode .. " without the bar draws no bar")
	assert(at(off.up) == at(on.up) and at(off.down) == at(on.down), mode .. " keeps the buttons in place")
	assert(off.reserve == 17, mode .. " still keeps the text clear of the buttons")
end

-- Beside the tabs: right-aligned at the inner edge, centred in the bar's height
-- (22 + (20 - 16) / 2 = 24), and nothing is drawn over a tab.
local tabBar = { x = 0, y = 22, w = 480, h = 20, used = 100 }
local tabs = N.layout("tabs", false, text, tabBar)
assert(at(tabs.up) == "446,24" and at(tabs.down) == "464,24" and tabs.reserve == 0 and tabs.track == nil)
local tabsBar = N.layout("tabs", true, text, tabBar)
assert(at(tabsBar.up) == "446,24" and rect(tabsBar.track) == "464,40,16,150" and tabsBar.reserve == 17)
local full = { x = 0, y = 22, w = 480, h = 20, used = 450 }
assert(N.layout("tabs", false, text, full) == nil, "tabs fill the bar")
assert(N.layout("tabs", true, text, full).up == nil and N.layout("tabs", true, text, full).track, "bar only")
assert(N.layout("tabs", false, text, { x = 0, y = 22, w = 480, h = 10, used = 100 }) == nil, "bar too short")
local single = N.layout("tabs", false, text, nil)
assert(at(single.up) == at(top.up) and at(single.down) == at(top.down), "no tab bar: the top of the text")
assert(single.track == nil and single.reserve == 17, "and no scroll bar unless asked for")
assert(rect(N.layout("tabs", true, text, nil).track) == "464,76,16,114")

-- The thumb in a 110 px track for 1000 px of text in a 200 px area: 110 * 200 / 1000 = 22 px tall,
-- at 0 for the oldest line, 88 (the free 110 - 22) for the newest, half way for half way.
local function thumb(y, scrollH)
	local t, h = N.thumb(110, scrollH or 1000, 200, y)
	return t .. "," .. h
end
assert(thumb(0) == "0,22" and thumb(-800) == "88,22" and thumb(-400) == "44,22")
assert(thumb(0, 100000) == "0,14", "a thumb is never thinner than 14 px")
assert(thumb(0, 150) == "0,110", "text that fits fills the track")
assert(N.offsetFromThumb(44, 110, 22, 1000, 200) == -400)
assert(N.offsetFromThumb(-5, 110, 22, 1000, 200) == 0 and N.offsetFromThumb(200, 110, 22, 1000, 200) == -800)
assert(N.offsetFromThumb(10, 22, 22, 1000, 200) == 0)

-- Press, hold, repeat: acts on the press, again after 400 ms, then at most every 90 ms,
-- whatever the frame rate; a jump (no repeat) acts once.
local function pages(frameMs, heldMs, repeats)
	local s, n = {}, 0
	local t = 0
	-- Frames at 0, frameMs, 2 * frameMs ... with the key down until heldMs.
	while t <= heldMs + frameMs do
		if N.keyStep(s, t < heldMs, t, repeats) then
			n = n + 1
		end
		t = t + frameMs
	end
	return n
end
-- 60 fps as 16 ms frames, held 500 ms: acts at 0; the first frame at or after 400 is 400 (25 x 16),
-- next due at 490, first frame after is 496 (31 x 16), next due 586: a frame at 500 finds the key up. 3 pages.
assert(pages(16, 500, true) == 3)
-- Held 300 ms (under the delay): one page, not one per frame.
assert(pages(16, 300, true) == 1)
-- Held 1000 ms: 0, 400, 496, then every first frame at or after +90: 592 (37 x 16), 688, 784, 880, 976 = 8 pages.
assert(pages(16, 1000, true) == 8)
-- 2 fps (500 ms frames), held 700 ms: acts at 0, and at 500 (past the 400 delay); at 1000 the key is up. 2 pages.
assert(pages(500, 700, true) == 2)
-- 2 fps, held 1200 ms: 0, 500, 1000 (each frame is past its due time): 3 pages, one per frame, never several in one.
assert(pages(500, 1200, true) == 3)
-- A key released between frames at 2 fps is never seen: 0 pages.
local missed = {}
assert(N.keyStep(missed, false, 0, true) == false and N.keyStep(missed, false, 500, true) == false)
-- A jump does not repeat: one action however long it is held, at either rate.
assert(pages(16, 500, false) == 1 and pages(16, 2000, false) == 1 and pages(500, 1200, false) == 1)
-- A new press after a release acts at once.
local again = {}
assert(N.keyStep(again, true, 0, true) and N.keyStep(again, false, 20, true) == false)
assert(N.keyStep(again, true, 40, true) == true)

assert(N.keyAction("pageUp", false) == "pageUp" and N.keyAction("pageDown", false) == "pageDown")
assert(N.keyAction("pageUp", true) == "top" and N.keyAction("pageDown", true) == "bottom")
assert(N.keyAction("home", true) == nil and N.keyAction("end", true) == nil, "the game moves the caret for Home and End")
