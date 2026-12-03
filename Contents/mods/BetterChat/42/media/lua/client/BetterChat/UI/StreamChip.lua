-- The stream chip: the first segment of the composer. It shows where the
-- message will go, in that stream's colour, and opens a menu of the streams
-- this player can use. Unavailable streams stay listed, greyed, with the
-- reason on hover, so nothing silently disappears.
require("ISUI/ISPanel")
require("ISUI/ISTextEntryBox")
local Theme = require("BetterChat/UI/Theme")
local Draw = require("BetterChat/UI/Draw")
local ListPopup = require("BetterChat/UI/ListPopup")
local Port = require("BetterChat/UI/Port")
local Navigation = require("BetterChat/Navigation")

local StreamChip = ISPanel:derive("BCStreamChip")

local PAD = 7
local CARET = 3

-- onPicked(streamId) lets the composer move focus after a choice. keys is
-- called with the action ("next", "escape", "tab", "back") for keys that
-- leave the stream box; "next" is Enter or Right.
function StreamChip:new(x, y, h, onPicked, keys)
	local o = ISPanel.new(self, x, y, 40, h)
	o.onPicked = onPicked
	o.keys = keys
	o.background = false
	o.menu = nil
	o.closedAt = 0
	return o
end

local function streamById(id)
	local list = Port.streams()
	for i = 1, #list do
		if list[i].id == id then
			return list[i]
		end
	end
	return nil
end

-- The stream box takes the keyboard through a small hidden text entry: the
-- game only delivers keys to a focused text entry. It is never drawn, so it
-- shows no caret; whatever it receives is read as a stream key and cleared.
function StreamChip:createChildren()
	local chip = self
	local sink = ISTextEntryBox:new("", 0, 0, 4, 4)
	sink:initialise()
	sink:instantiate()
	sink:setHasFrame(false)
	sink:setUIName("chat text entry (BetterChat stream)")
	sink:setVisible(false)
	sink.onTextChange = function()
		local text = sink:getInternalText() or ""
		if text == "" then
			return
		end
		sink:setText("")
		chip:letter(string.sub(text, 1, 1))
	end
	-- An open drop-down takes the arrows, Enter and Escape first.
	sink.onPressUp = function()
		if not chip:menuKey("up") then
			chip:move(-1)
		end
	end
	sink.onPressDown = function()
		if not chip:menuKey("down") then
			chip:move(1)
		end
	end
	sink.onCommandEntered = function()
		-- A held Enter repeats; only the press itself acts.
		if chip.freshEnter and not chip.freshEnter() then
			return
		end
		if not chip:menuKey("enter") then
			chip:leave("next")
		end
	end
	sink.onOtherKey = function(_, key)
		if key == Keyboard.KEY_ESCAPE then
			if not chip:menuKey("escape") then
				chip:leave("escape")
			end
		elseif key == Keyboard.KEY_TAB then
			chip:leave(
				(Keyboard.isKeyDown(Keyboard.KEY_LSHIFT) or Keyboard.isKeyDown(Keyboard.KEY_RSHIFT)) and "back" or "tab"
			)
		end
	end
	self:addChild(sink)
	self.sink = sink
end

function StreamChip:leave(action)
	if self.keys then
		self.keys(action)
	end
end

-- Whether the stream box has the keyboard.
function StreamChip:isFocused()
	return self.sink ~= nil and self.sink:isFocused()
end

function StreamChip:focus()
	self.sink:focus()
end

function StreamChip:unfocus()
	if self.sink and self.sink:isFocused() then
		self.sink:unfocus()
	end
end

-- Up and Down move through the available streams.
function StreamChip:move(dir)
	local id = Navigation.step(Port.streams(), Port.composition().stream, dir)
	if id then
		self:choose(id)
	end
end

-- Tab in the stream box cycles through the available streams, wrapping.
function StreamChip:cycleStream(dir)
	local streams, current = Port.cycleStreams(), Port.composition().stream
	self:choose(Navigation.step(streams, current, dir) or Navigation.step(streams, "", dir))
end

-- A typed letter selects the next available stream starting with it.
function StreamChip:letter(char)
	if self:isMenuOpen() then
		return
	end
	local id = Navigation.letter(Port.streams(), Port.composition().stream, char)
	if id then
		self:choose(id)
	end
end

function StreamChip:choose(id)
	if id and id ~= Port.composition().stream then
		Port.setStream(id)
	end
end

function StreamChip:currentStream()
	local comp = Port.composition()
	return streamById(comp.stream)
end

-- The label shown: the stream's name, or its first few letters when the row is
-- too narrow for the whole word (see Layout.row): LETTERS[level] letters.
local LETTERS = { 3, 1 }
function StreamChip:label()
	local s = self:currentStream()
	local label = s and s.label or "..."
	local letters = self.level and LETTERS[self.level]
	if letters then
		return string.sub(label, 1, letters)
	end
	return label
end

-- level: nil for the whole label, 1 for three letters, 2 for one.
function StreamChip:setLevel(level)
	self.level = level
end

-- The font of the chat's own font-size setting, not the theme's.
function StreamChip:font()
	return Draw.rowFont(Theme.get().font)
end

-- The box's width with the widest whole label, with the widest three letters
-- and with the widest first letter. Cached until the labels or the font change.
function StreamChip:widths()
	local font = self:font()
	local list = Port.streams()
	local labels = self.widthLabels
	local same = labels ~= nil and font == self.widthFont and #labels == #list
	if same then
		for i = 1, #list do
			if labels[i] ~= list[i].label then
				same = false
				break
			end
		end
	end
	if not same then
		labels = {}
		local widest, mid, small = 0, 0, 0
		local tm = getTextManager()
		for i = 1, #list do
			local label = list[i].label
			labels[i] = label
			widest = math.max(widest, tm:MeasureStringX(font, label))
			mid = math.max(mid, tm:MeasureStringX(font, string.sub(label, 1, LETTERS[1])))
			small = math.max(small, tm:MeasureStringX(font, string.sub(label, 1, LETTERS[2])))
		end
		self.widthLabels, self.widthFont = labels, font
		local extra = PAD * 2 + CARET * 2 + 4
		self.widthFull, self.widthMid, self.widthSmall = widest + extra, mid + extra, small + extra
	end
	return self.widthFull or 40, self.widthMid or 40, self.widthSmall or 30
end

function StreamChip:prerender()
	local t = Theme.get()
	local s = self:currentStream()
	local accent = s and Theme.stream(s.id) or t.dim
	local focused = self:isFocused()
	local hot = self:isMouseOver() or (self.menu and self.menu:isOpen()) or focused
	-- The fill takes the real chat box's alpha (bcAlpha) as it fades.
	Draw.fill(self, 0, 0, self.width, self.height, t.input, 1)
	if hot then
		Draw.fill(self, 0, 0, self.width, self.height, t.hover)
	end
	-- The accent bar ties the chip to the stream colour even in themes where
	-- the label colour is close to the text colour.
	Draw.fill(self, 0, 0, 2, self.height, accent)
	Draw.frame(self, 0, 0, self.width, self.height, hot and t.inputFocus or t.inputBorder)
	local font = self:font()
	local fh = getTextManager():getFontHeight(font)
	Draw.text(self, self:label(), PAD, math.floor((self.height - fh) / 2), accent, font)
	local open = self.menu and self.menu:isOpen()
	Draw.caret(
		self,
		self.width - PAD - CARET + 1,
		math.floor(self.height / 2) - 1,
		CARET,
		t.dim,
		open and self.menu.openedUp
	)
end

function StreamChip:onMouseDown(_x, _y)
	-- A click that closed the menu (mouse-down outside it, on the chip) must
	-- not reopen it in the same gesture.
	if getTimestampMs() - self.closedAt < 150 then
		return true
	end
	-- Clicking also gives the stream box the keyboard, for Up, Down and letters.
	self:leave("click")
	self:toggleMenu()
	return true
end

function StreamChip:buildRows()
	local rows = {}
	local list = Port.streams()
	local current = Port.composition().stream
	for i = 1, #list do
		local s = list[i]
		rows[#rows + 1] = {
			key = s.id,
			id = s.id,
			label = s.label,
			hint = s.command,
			color = Theme.stream(s.id),
			disabled = not s.available,
			reason = s.reason,
		}
		if s.id == current then
			rows.current = #rows
		end
	end
	return rows
end

function StreamChip:openMenu()
	local rows = self:buildRows()
	local chip = self
	self.menu = ListPopup:new({
		rows = rows,
		minWidth = self.width,
		onPick = function(row)
			Port.setStream(row.id)
			if chip.onPicked then
				chip.onPicked(row.id)
			end
		end,
		onClose = function()
			chip.closedAt = getTimestampMs()
		end,
	})
	self.menu:initialise()
	self.menu:instantiate()
	if rows.current then
		self.menu.selected = rows.current
	end
	-- The chat usually sits at the bottom of the screen, so prefer opening up.
	self.menu:openAt(self:getAbsoluteX(), self:getAbsoluteY(), self.width, self.height, true)
end

function StreamChip:toggleMenu()
	if self.menu and self.menu:isOpen() then
		self.menu:close()
	else
		self:openMenu()
	end
end

function StreamChip:isMenuOpen()
	return self.menu ~= nil and self.menu:isOpen()
end

-- Keyboard routing from the focused entry while the menu is open.
function StreamChip:menuKey(action)
	if not self:isMenuOpen() then
		return false
	end
	if action == "up" then
		self.menu:move(-1)
	elseif action == "down" then
		self.menu:move(1)
	elseif action == "enter" then
		self.menu:activate()
	elseif action == "escape" then
		self.menu:close()
	else
		return false
	end
	return true
end

return StreamChip
