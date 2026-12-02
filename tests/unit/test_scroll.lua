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

-- Layouts for a 480 x 150 text area at (0, 40), 18 px buttons, 2 px apart.
local text = { x = 0, y = 40, w = 480, h = 150 }
local function at(p)
	return p.x .. "," .. p.y
end
local ends = N.layout("ends", text, nil)
assert(at(ends.up) == "462,40" and at(ends.down) == "462,172" and ends.reserve == 19)
local top = N.layout("top", text, nil)
assert(at(top.up) == "462,40" and at(top.down) == "462,60" and top.reserve == 19)
local bottom = N.layout("bottom", text, nil)
assert(at(bottom.up) == "462,152" and at(bottom.down) == "462,172" and bottom.reserve == 19)
assert(N.layout("off", text, nil) == nil and N.layout(nil, text, nil) == nil)

-- Beside the tabs: right-aligned in the bar, centred in its height, and
-- nothing is drawn over a tab.
local bar = { x = 0, y = 22, w = 480, h = 20, used = 100 }
local tabs = N.layout("tabs", text, bar)
assert(at(tabs.up) == "441,23" and at(tabs.down) == "461,23" and tabs.reserve == 0)
assert(N.layout("tabs", text, { x = 0, y = 22, w = 480, h = 20, used = 450 }) == nil, "tabs fill the bar")
assert(N.layout("tabs", text, { x = 0, y = 22, w = 480, h = 10, used = 100 }) == nil, "bar too short")
local single = N.layout("tabs", text, nil)
assert(at(single.up) == at(top.up) and at(single.down) == at(top.down), "no bar: the top of the text")

-- Press, hold, repeat: fires on the press, again after 400 ms, then every 90.
local s = {}
assert(N.keyStep(s, true, 0) == true)
assert(N.keyStep(s, true, 100) == false)
assert(N.keyStep(s, true, 399) == false)
assert(N.keyStep(s, true, 400) == true)
assert(N.keyStep(s, true, 489) == false)
assert(N.keyStep(s, true, 490) == true)
assert(N.keyStep(s, false, 500) == false)
assert(N.keyStep(s, true, 501) == true, "a new press fires at once")

assert(N.keyAction("pageUp", false) == "pageUp" and N.keyAction("pageDown", true) == "pageDown")
assert(N.keyAction("home", false) == nil and N.keyAction("end", false) == nil, "plain Home and End stay with the text box")
assert(N.keyAction("home", true) == "top" and N.keyAction("end", true) == "bottom")
