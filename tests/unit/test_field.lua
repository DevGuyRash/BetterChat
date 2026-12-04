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
local clockMs = 0
getTimestampMs = function()
	return clockMs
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
function Base:setPlaceholderText(text)
	self.placeholder = text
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
local suggestions, chosen = {}, nil
local listed, online = { "Bob Able", "Bob Baker" }, {}
Port.bind({
	suggest = function(fragment)
		local s = suggestions[fragment]
		if s then
			return s[1], s[2]
		end
		return nil, false
	end,
	resetCompletion = function() end,
	candidates = function()
		return listed, false
	end,
	presence = function(name)
		return online[name] or "unknown"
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

-- Tab in the name box (the owner's rules): a partial name fills its suggestion and
-- stays; a complete or empty name moves on to the message; a name that is known to be
-- offline is cleared and "Player offline" stands in the box until typing or 3 s pass;
-- a name nobody can vouch for either way is kept and moves on.
local function tabField(hooks)
	local f = RecipientField:new(0, 0, 33, hooks)
	f:instantiate()
	f:setWidth(300)
	f.entry.focusedFlag = true
	return f
end
local submitted, backed = 0, 0
local hooks = {
	onSubmit = function()
		submitted = submitted + 1
	end,
	onBack = function()
		backed = backed + 1
	end,
}

-- The first Tab takes the suggestion that was last drawn, not the one an edit made
-- since (which nobody has seen): Backspace, b, Tab before the next draw. It stays.
suggestions["Bob"] = { "Bob Baker", false }
suggestions["Bo"] = { "Bob Baker", false }
local tabbed = tabField(hooks)
type_(tabbed, "Bob")
tabbed:prerender()
suggestions["Bob"] = { "Bob Able", false }
type_(tabbed, "Bo")
type_(tabbed, "Bob")
assert(tabbed.ghost == "Bob Able")
submitted, chosen = 0, nil
tabbed:tab()
assert(chosen == "Bob Baker" and tabbed.entry.text == "Bob Baker" and submitted == 0, "Tab did not fill the drawn name")
-- The drawn suggestion still extends "Bob B" though the edit left no suggestion.
local diverged = tabField(hooks)
suggestions["Bob"] = { "Bob Baker", false }
type_(diverged, "Bob")
diverged:prerender()
type_(diverged, "Bob B")
chosen = nil
diverged:tab()
assert(chosen == "Bob Baker" and submitted == 0)
-- A word-start suggestion fills in the same way.
suggestions["Zat"] = { "Luca Zat", true }
local loose = tabField(hooks)
type_(loose, "Zat")
loose:tab()
assert(loose.entry.text == "Luca Zat" and submitted == 0)

-- Complete (no suggestion), online: on to the message, name kept.
online["Bob Baker"] = "online"
diverged:tab()
assert(submitted == 1 and diverged.entry.text == "Bob Baker", "a complete name did not move on")
-- Empty: on to the message.
local empty = tabField(hooks)
empty:tab()
assert(submitted == 2)
-- Typed in another case: the listed spelling, then on.
local cased = tabField(hooks)
type_(cased, "bob able")
chosen = nil
cased:tab()
assert(chosen == "Bob Able" and cased.entry.text == "Bob Able" and submitted == 3)
-- Unknown either way: kept, on to the message.
local unknown = tabField(hooks)
type_(unknown, "Zed Farway")
unknown:tab()
assert(unknown.entry.text == "Zed Farway" and submitted == 4)

-- Offline: cleared, keyboard stays, "Player offline" until 3 s pass.
online["Gone Guy"] = "offline"
local gone = tabField(hooks)
type_(gone, "Gone Guy")
chosen = "x"
clockMs = 1000
gone:tab()
assert(gone.entry.text == "" and chosen == nil and submitted == 4 and gone:isFocused())
assert(gone.note == "Player offline", tostring(gone.note))
-- Drawn in the box while it has the keyboard (the game hides a focused box's placeholder).
local drawn = {}
gone.drawText = function(_, text)
	drawn[text] = true
end
clockMs = 3999
gone:prerender()
assert(gone.note == "Player offline" and drawn["Player offline"], "the note was not drawn")
clockMs = 4000
drawn = {}
gone:prerender()
assert(gone.note == nil and not drawn["Player offline"], "the note did not end after 3 s")
-- ... or as soon as the player types.
type_(gone, "Gone Guy")
gone:tab()
assert(gone.note == "Player offline")
type_(gone, "B")
assert(gone.note == nil, "the note did not end on typing")

-- Shift+Tab goes back a stream, whatever is typed.
gone:tab(true)
assert(backed == 1 and submitted == 4 and gone.entry.text == "B")

-- Review fixes. A complete listed name wins over a suggestion drawn for fewer
-- letters: with Bob and Bobby online, "Bo" drew Bobby; "b" and Tab before a repaint
-- keeps Bob and moves on.
listed = { "Bob", "Bobby" }
suggestions["Bo"] = { "Bobby", false }
local exact = tabField(hooks)
type_(exact, "Bo")
exact:prerender()
type_(exact, "Bob")
local before = submitted
exact:tab()
assert(exact.entry.text == "Bob" and submitted == before + 1, "a stale drawn Bobby replaced the complete Bob")
listed = { "Bob Able", "Bob Baker" }

-- The note is drawn only while the box has the keyboard (unfocused, the game draws
-- its own "name" placeholder there), and filling a name ends it.
online["Gone Guy"] = "offline"
local away = tabField(hooks)
type_(away, "Gone Guy")
away:tab()
assert(away.note == "Player offline")
local seen = {}
away.drawText = function(_, text)
	seen[text] = true
end
away.entry.focusedFlag = false
away:prerender()
assert(not seen["Player offline"], "the note was drawn over the unfocused placeholder")
away:setName("Bob Able")
assert(away.note == nil, "a filled name kept the note")
