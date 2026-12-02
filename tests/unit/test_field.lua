-- The recipient box's suggestion: Right may take it only when it was drawn in full,
-- as it stands now. Game classes are replaced by the smallest stand-ins.
package.loaded["ISUI/ISPanel"] = true
package.loaded["ISUI/ISTextEntryBox"] = true
UIFont = { Small = 1, Medium = 2, Code = 3, Large = 4 }
Keyboard = { KEY_TAB = 15, KEY_ESCAPE = 1, KEY_LSHIFT = 42, KEY_RSHIFT = 54, isKeyDown = function() return false end }
local measure = {
	MeasureStringX = function(_, _, text)
		return #text * 7
	end,
	getFontHeight = function()
		return 14
	end,
}
getTextManager = function()
	return measure
end
getTimestampMs = function()
	return 0
end

local Base = {}
Base.__index = Base
function Base:derive()
	local class = {}
	class.__index = class
	return setmetatable(class, { __index = self })
end
function Base:new(x, y, w, h)
	return setmetatable({ x = x, y = y, width = w, height = h, children = {}, visible = true }, self)
end
function Base:instantiate()
	if self.createChildren then
		self:createChildren()
	end
end
function Base:addChild(child)
	self.children[#self.children + 1] = child
end
for _, name in ipairs({
	"initialise",
	"setHasFrame",
	"setUIName",
	"setPlaceholderText",
	"setTextRGBA",
	"drawRect",
	"drawRectBorder",
	"drawText",
	"setX",
	"setY",
	"setVisible",
	"setFont",
}) do
	Base[name] = function() end
end
function Base:setWidth(w)
	self.width = w
end
function Base:setHeight(h)
	self.height = h
end
function Base:isMouseOver()
	return false
end
function Base:isFocused()
	return self.focusedFlag == true
end
function Base:focus()
	self.focusedFlag = true
end
function Base:unfocus()
	self.focusedFlag = false
end
function Base:getInternalText()
	return self.text
end
function Base:setText(text)
	self.text = text
end
function Base:getCursorPos()
	return #self.text
end
function Base:setCursorPos() end
ISPanel = Base:derive()
ISTextEntryBox = Base:derive()
function ISTextEntryBox:new(text, x, y, w, h)
	local box = Base.new(self, x, y, w, h)
	box.text = text
	return box
end

local Port = require("BetterChat/UI/Port")
local suggestions, chosen, completed = {}, nil, nil
Port.bind({
	suggest = function(fragment)
		local s = suggestions[fragment]
		if s then
			return s[1], s[2]
		end
		return nil, false
	end,
	resetCompletion = function() end,
	candidates = function(fragment)
		return { "Bob Able", "Bob Baker" }, false
	end,
	complete = function(fragment, step, seed)
		completed = { fragment, step, seed }
		return seed or "Bob Able"
	end,
	setRecipient = function(name)
		chosen = name
	end,
	composition = function()
		return { stream = "whisper" }
	end,
})
local RecipientField = require("BetterChat/UI/RecipientField")

local function field(width)
	local f = RecipientField:new(0, 0, 33, {})
	f:instantiate()
	f:setWidth(width)
	f.entry.focusedFlag = true
	return f
end
local function type_(f, text)
	f.entry:setText(text)
	f.entry.onTextChange()
end

-- A word-start suggestion that only fits as an ellipsis is not "seen": Right does not take it.
-- (A 100 px box leaves 11 px after "Letters"; the hint "  (Wilbur Letters)" shows as "...".)
suggestions["Letters"] = { "Wilbur Letters", true }
local narrow = field(100)
type_(narrow, "Letters")
narrow:prerender()
assert(narrow.ghost == "Wilbur Letters" and narrow.shownSerial == nil, "drawn as an ellipsis is not drawn")
chosen = nil
assert(not narrow:acceptGhost() and chosen == nil, "Right took a suggestion drawn as an ellipsis")
assert(narrow:acceptGhost(true) and chosen == "Wilbur Letters", "Tab still takes it")

-- Wide enough to draw it whole: Right takes it.
local wide = field(300)
type_(wide, "Letters")
wide:prerender()
assert(wide.shownSerial == wide.ghostSerial)
chosen = nil
assert(wide:acceptGhost() and chosen == "Wilbur Letters")

-- A suggestion that changes between frames (Right then Backspace in one frame): the
-- new one was never drawn, so it cannot be taken until it has been.
suggestions["Letters"] = { "Letters Vanessa", false }
suggestions["Letter"] = { "Letterbox Frank", false }
local typing = field(300)
type_(typing, "Letters")
typing:prerender()
assert(typing:acceptGhost() == true and chosen == "Letters Vanessa")
local drawnFor = typing.ghostSerial
type_(typing, "Letters")
typing:prerender()
type_(typing, "Letter")
assert(typing.ghostSerial ~= drawnFor and typing.shownSerial == nil)
chosen = nil
assert(not typing:acceptGhost() and chosen == nil, "took a suggestion that was never drawn")
typing:prerender()
assert(typing:acceptGhost() and chosen == "Letterbox Frank")

-- The narrowest the box may be shows the start of a name: three wide letters and
-- an ellipsis (at 7 px a letter that is 4 + 18 + 14 + 4 + 42 + 2 = 84, so the 90 floor
-- holds); wide letters push it past the floor.
local f = field(100)
assert(f:minWidth() == 90)
local wideMeasure = getTextManager()
getTextManager = function()
	return {
		MeasureStringX = function(_, _, text)
			return #text * 18
		end,
		getFontHeight = wideMeasure.getFontHeight,
	}
end
local big = field(100)
assert(big:minWidth() == 4 + 18 + 14 + 4 + 6 * 18 + 2, big:minWidth())
-- Even there, the start of a long name is drawn rather than only an ellipsis.
big:setWidth(big:minWidth())
big.entry:setText("WWWWHISPER")
local shown = big:visibleName()
assert(#shown > 3 and shown:sub(1, 2) == "WW", shown)

-- The first Tab takes the suggestion that was last drawn, not the one an edit made
-- since (which nobody has seen): Backspace, b, Tab before the next draw.
suggestions["Bob"] = { "Bob Baker", false }
suggestions["Bo"] = { "Bob Baker", false }
local tabbed = field(300)
type_(tabbed, "Bob")
tabbed:prerender()
assert(tabbed.drawnGhost == "Bob Baker")
suggestions["Bob"] = { "Bob Able", false }
type_(tabbed, "Bo")
type_(tabbed, "Bob")
assert(tabbed.ghost == "Bob Able" and tabbed.drawnGhost == "Bob Baker")
completed = nil
tabbed:tab()
assert(completed and completed[3] == "Bob Baker", "Tab did not take the drawn suggestion")
-- A drawn suggestion that no longer extends what is typed is not a seed.
local diverged = field(300)
suggestions["Bob"] = { "Bob Baker", false }
type_(diverged, "Bob")
diverged:prerender()
type_(diverged, "Bob B")
completed = nil
diverged:tab()
assert(completed and completed[3] == "Bob Baker", "Bob B is still a prefix of Bob Baker")
type_(diverged, "Bx")
completed = nil
diverged:tab()
assert(completed and completed[3] == nil, "a suggestion for another fragment seeded Tab")
