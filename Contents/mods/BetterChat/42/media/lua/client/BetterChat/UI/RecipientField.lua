-- The recipient segment of the whisper composer. The name lives in its own
-- box, so clearing the message never clears who it is for. The name reads
-- plainly in the whisper colour (quoting is only how it goes on the wire).
-- While typing, the best completion shows as faint ghost text: when no name
-- starts with what was typed, the best name in which it starts a word is
-- suggested instead (typing "zat" suggests "Luca Zat"). The typed letters are
-- never replaced; only Tab or Right at the end accepts a suggestion, and the
-- caret button opens the searchable picker.
require("ISUI/ISPanel")
require("ISUI/ISTextEntryBox")
local Theme = require("BetterChat/UI/Theme")
local Draw = require("BetterChat/UI/Draw")
local Port = require("BetterChat/UI/Port")
local RecipientPicker = require("BetterChat/UI/RecipientPicker")

local RecipientField = ISPanel:derive("BCRecipientField")

local PAD = 4
local BUTTON_W = 18
-- The clear button (x) inside the name box, shown on hover or focus.
local CLEAR_W = 14
-- Layout.row decides the width; this is only the width before the first layout.
local MIN_W = 90
-- How long "Player offline" stands in the emptied box.
local OFFLINE_MS = 3000

-- hooks: onSubmit() moves focus to the message, onBack() (Shift+Tab) goes to
-- the previous stream, onEscape() returns to the message without closing the chat, onActivate() makes the chat take the
-- keyboard, onBeforePicker() releases every other box before the picker's
-- search takes the keyboard.
function RecipientField:new(x, y, h, hooks)
	local o = ISPanel.new(self, x, y, MIN_W, h)
	o.hooks = hooks or {}
	o.background = false
	o.ghost = nil
	o.ghostLoose = false
	-- Counts every change of the suggestion; shownSerial is the one last drawn in full.
	o.ghostSerial = 0
	o.picker = nil
	return o
end

function RecipientField:createChildren()
	local font = self:font()
	local entry = ISTextEntryBox:new("", PAD, 0, self.width - PAD - BUTTON_W - CLEAR_W, self.height)
	entry.font = font
	entry:initialise()
	entry:instantiate()
	entry:setHasFrame(false)
	entry:setPlaceholderText("name")
	-- A left click anywhere unfocuses every text box except those whose UI
	-- name contains "chat text entry" (see ISChat.textEntryName), which would
	-- otherwise hand the next keystrokes to the game.
	entry:setUIName("chat text entry (BetterChat recipient)")
	entry.backgroundColor = { r = 0, g = 0, b = 0, a = 0 }
	entry.borderColor = { r = 0, g = 0, b = 0, a = 0 }
	local field = self
	entry.onTextChange = function()
		if field.settingText then
			return
		end
		Port.resetCompletion()
		field:endWarning()
		field:updateGhost()
		field:commitText()
	end
	entry.onCommandEntered = function()
		-- A held Enter repeats; only the press itself moves on.
		if field.hooks.freshEnter and not field.hooks.freshEnter() then
			return
		end
		-- Enter keeps exactly what was typed: the ghost is only a suggestion,
		-- and the account it names may not be the one meant. Tab takes it.
		field.ghost = nil
		if field.hooks.onSubmit then
			field.hooks.onSubmit()
		end
	end
	entry.onOtherKey = function(_, key)
		if key == Keyboard.KEY_TAB then
			field:tab(Keyboard.isKeyDown(Keyboard.KEY_LSHIFT) or Keyboard.isKeyDown(Keyboard.KEY_RSHIFT))
		elseif key == Keyboard.KEY_ESCAPE then
			-- Escape keeps whatever is typed and only returns to the message.
			if field.hooks.onEscape then
				field.hooks.onEscape()
			end
		end
	end
	entry.onPressUp = function() end
	entry.onPressDown = function() end
	self:addChild(entry)
	self.entry = entry
	self:layoutEntry(font)
end

-- The font of the chat's own font-size setting, not the theme's.
function RecipientField:font()
	return Draw.rowFont(Theme.get().font)
end

-- The game's text box draws its text at the top, `inset` below its edge, not
-- centred. So the entry is one line tall and placed where a centred line
-- starts, and the suggestion is drawn on that same line.
function RecipientField:layoutEntry(font)
	local entry = self.entry
	if not entry then
		return
	end
	local inset = entry.javaObject and entry.javaObject:getInset() or 2
	local fh = getTextManager():getFontHeight(font)
	local top = math.max(0, math.floor((self.height - fh) / 2) - inset)
	entry:setY(top)
	entry:setHeight(fh + inset * 2)
	self.textY = top + inset
	self.inset = inset
	self.laidFont, self.laidHeight = font, self.height
end

-- Draw.fit's answer, remembered for the same text, room and font so a clipped
-- name or suggestion costs nothing on the frames in between.
function RecipientField:fitted(slot, font, text, room)
	local c = self[slot]
	if c and c.font == font and c.text == text and c.room == room then
		return c.out
	end
	local out = Draw.fit(font, text, room)
	self[slot] = { font = font, text = text, room = room, out = out }
	return out
end

-- Width of the room the name has inside the box.
function RecipientField:textWidth()
	return self.width - PAD - BUTTON_W - CLEAR_W - (self.inset or 2) * 2
end

-- The narrowest this box may be for the start of a name to show in the current
-- font: three wide letters and an ellipsis, plus the box's own padding and buttons.
-- (Layout.row never gives the box less.)
function RecipientField:minWidth()
	local font = self:font()
	if self.minFont ~= font then
		self.minFont = font
		local text = getTextManager():MeasureStringX(font, "WWW...")
		self.minW = math.max(MIN_W, PAD + BUTTON_W + CLEAR_W + (self.inset or 2) * 2 + text + 2)
	end
	return self.minW
end

-- The name as drawn when it is cut to the box (what the lab checks shows its start).
function RecipientField:visibleName()
	local name = self.entry:getInternalText() or ""
	return self:fitted("nameFit", self:font(), name, self:textWidth())
end

function RecipientField:setWidth(w)
	ISPanel.setWidth(self, w)
	if self.entry then
		self.entry:setWidth(w - PAD - BUTTON_W - CLEAR_W)
	end
end

function RecipientField:setHeight(h)
	ISPanel.setHeight(self, h)
	self:layoutEntry(self:font())
end

-- Show the engine's recipient without re-triggering our own change handler.
function RecipientField:syncFromComposition()
	local r = Port.composition().recipient or ""
	if self.entry and self.entry:getInternalText() ~= r then
		-- A name chosen elsewhere (conversations, a toast, a pre-fill)
		-- replaces what was typed.
		self.settingText = true
		self.entry:setText(r)
		self.settingText = false
		self.ghost = nil
	end
end

function RecipientField:commitText()
	local typed = self.entry:getInternalText() or ""
	Port.setRecipient(typed ~= "" and typed or nil)
end

function RecipientField:updateGhost()
	local typed = self.entry:getInternalText() or ""
	self.ghost, self.ghostLoose, self.ghostRest = nil, false, nil
	self.ghostSerial, self.shownSerial = self.ghostSerial + 1, nil
	if typed == "" then
		return
	end
	local best, loose = Port.suggest(typed)
	-- A prefix suggestion shows only when it extends what was typed (case-
	-- insensitively), or it would contradict the visible letters; a word-start
	-- suggestion is shown after them, as a separate hint.
	if best and best ~= typed then
		if loose or (#best > #typed and string.lower(string.sub(best, 1, #typed)) == string.lower(typed)) then
			self.ghost, self.ghostLoose = best, loose == true
			-- What is drawn after the typed letters, built once per change.
			self.ghostRest = self.ghostLoose and ("  (" .. best .. ")") or string.sub(best, #typed + 1)
		end
	end
end

-- The caret position and text length, for the arrow keys at the box's edges.
function RecipientField:caret()
	return self.entry:getCursorPos(), #(self.entry:getInternalText() or "")
end

-- Put the caret at the start or the end of the name.
function RecipientField:placeCaret(atEnd)
	self.entry:setCursorPos(atEnd and #(self.entry:getInternalText() or "") or 0)
end

-- Select the whole name, so the first typed character replaces it (like a
-- browser's address bar). UITextBox2.selectAll puts the caret at the end and
-- the selection anchor at the start.
function RecipientField:selectAll()
	self.entry.javaObject:selectAll()
end

-- Clear the name and keep the keyboard here.
function RecipientField:clear()
	if self.hooks.onClick then
		self.hooks.onClick()
	end
	self:setName(nil)
	Port.resetCompletion()
end

-- Take the suggestion, but only one that is drawn in full, as it stands now:
-- Right must never accept a name the player could not see (an ellipsis is not
-- the name) or one that changed since it was drawn. (Tab passes `any`.)
function RecipientField:acceptGhost(any)
	if self.ghost and (any or self.shownSerial == self.ghostSerial) then
		self:setName(self.ghost)
		return true
	end
	return false
end

function RecipientField:setName(name)
	-- Any name put in (a pick, a fill, the x) ends an offline note.
	self:endWarning()
	self.settingText = true
	self.entry:setText(name or "")
	self.settingText = false
	self.ghost = nil
	self.entry:setCursorPos(#(name or ""))
	Port.setRecipient(name)
end

-- Empty the box for a name that is not online, and say so in the box until the
-- player types or OFFLINE_MS pass. (It is drawn here: the game shows a box's
-- placeholder only while the box does not have the keyboard, and this one keeps it.)
function RecipientField:warnOffline()
	self:setName(nil)
	self.note = "Player offline"
	self.warnUntil = getTimestampMs() + OFFLINE_MS
end

function RecipientField:endWarning()
	self.note, self.warnUntil = nil, nil
end

-- Tab in the name box: a suggestion on show fills in and stays; an empty box,
-- or a name that is online or cannot be checked, moves on to the message (the
-- send gate flags what it must); a name a fresh full roster lacks is cleared
-- with a note. Shift+Tab goes back a stream.
function RecipientField:tab(backwards)
	if backwards then
		if self.hooks.onBack then
			self.hooks.onBack()
		end
		return
	end
	local text = self.entry:getInternalText() or ""
	-- A listed name typed whole (in any case) is complete: no suggestion, even one
	-- drawn for fewer letters, replaces it.
	local names = text ~= "" and Port.candidates(text)
	local listed = names and names[1] and string.lower(names[1]) == string.lower(text) and names[1]
	-- The suggestion last drawn, while it still extends what is typed (an edit
	-- since may have changed it unseen), otherwise the current one.
	local pick = self.drawnGhost
	if not pick or #pick <= #text or string.lower(string.sub(pick, 1, #text)) ~= string.lower(text) then
		pick = self.ghost
	end
	if text ~= "" and pick and not listed then
		self:setName(pick)
		return
	end
	if text ~= "" and Port.presence(text) == "offline" then
		self:warnOffline()
		return
	end
	-- A listed name typed in another case takes its exact spelling.
	if listed and listed ~= text then
		self:setName(listed)
	end
	self.ghost = nil
	if self.hooks.onSubmit then
		self.hooks.onSubmit()
	end
end

function RecipientField:focus()
	if self.hooks.onActivate then
		self.hooks.onActivate()
	end
	self.entry:focus()
end

function RecipientField:unfocus()
	if self.entry and self.entry:isFocused() then
		self.entry:unfocus()
	end
end

function RecipientField:isFocused()
	return self.entry and self.entry:isFocused()
end

function RecipientField:openPicker()
	local field = self
	if self.hooks.onBeforePicker then
		self.hooks.onBeforePicker()
	end
	self.picker = RecipientPicker.open(self, "", function(username)
		-- A picked name goes in and the keyboard moves on to the message.
		field:setName(username)
		if field.hooks.onSubmit then
			field.hooks.onSubmit()
		end
	end, function()
		field.pickerClosedAt = getTimestampMs()
		-- Closing gives the keyboard back to the name box rather than the
		-- game; a pick then moves it on to the message in the same frame.
		if ISChat.focused then
			field:focus()
		end
	end, self.hooks.freshEnter)
end

function RecipientField:isPickerOpen()
	return self.picker ~= nil and self.picker:isOpen()
end

function RecipientField:onMouseDown(x, _y)
	-- The x clears only when it is drawn (focused, or the pointer over the box);
	-- a click the faded row's catcher forwards lands on no x.
	if x >= self.width - BUTTON_W - CLEAR_W and x < self.width - BUTTON_W then
		if (self:isFocused() or self:isMouseOver()) and (self.entry:getInternalText() or "") ~= "" then
			self:clear()
			return true
		end
	end
	if x >= self.width - BUTTON_W then
		if self:isPickerOpen() then
			self.picker:close()
		elseif getTimestampMs() - (self.pickerClosedAt or 0) > 150 then
			self:openPicker()
		end
		return true
	end
	if self.hooks.onClick then
		self.hooks.onClick()
	else
		self:focus()
	end
	return true
end

function RecipientField:prerender()
	if self.note and getTimestampMs() >= self.warnUntil then
		self:endWarning()
	end
	local t = Theme.get()
	local font = self:font()
	if self.entry.font ~= font then
		self.entry:setFont(font)
	end
	if self.laidFont ~= font or self.laidHeight ~= self.height then
		self:layoutEntry(font)
	end
	local accent = Theme.stream("whisper")
	local focused = self:isFocused()
	-- The fill takes the real chat box's alpha (bcAlpha) as it fades.
	Draw.fill(self, 0, 0, self.width, self.height, t.input, 1)
	Draw.frame(self, 0, 0, self.width, self.height, focused and t.inputFocus or t.inputBorder)
	local ty = self.textY
	local name = self.entry:getInternalText() or ""
	local room = self:textWidth()
	if name ~= self.measuredName or font ~= self.measuredFont then
		self.measuredName, self.measuredFont = name, font
		self.nameW = getTextManager():MeasureStringX(font, name)
	end
	local nameW = self.nameW
	local over = self:isMouseOver()
	-- A name too long for the box is shown cut with an ellipsis until the box
	-- is focused; focused, the real entry scrolls with the caret.
	local cut = not focused and nameW > room
	if cut ~= self.cut then
		self.cut = cut
		self.entry:setVisible(not cut)
	end
	if cut then
		Draw.text(self, self:fitted("nameFit", font, name, room), PAD + self.inset, ty, accent, font)
	end
	local endX = PAD + self.inset + nameW
	if self.ghost and focused and self.ghostRest then
		local avail = PAD + self.inset + room - endX
		if avail > 8 then
			local shown = self:fitted("ghostFit", font, self.ghostRest, avail)
			Draw.text(self, shown, endX, ty, t.faint, font)
			-- Only a suggestion drawn whole counts as seen.
			self.shownSerial = shown == self.ghostRest and self.ghostSerial or nil
			self.drawnGhost = not self.ghostLoose and self.ghost or nil
		else
			self.shownSerial, self.drawnGhost = nil, nil
		end
	else
		self.drawnGhost = nil
	end
	-- Only while focused: without the keyboard the game draws its own "name" there.
	if self.note and focused and name == "" then
		Draw.text(self, self:fitted("noteFit", font, self.note, room), PAD + self.inset, ty, t.dim, font)
	end
	-- Clear button: only when there is a name to clear, and only when the
	-- pointer is over the box or it has the keyboard.
	if name ~= "" and (focused or over) then
		local cx = self.width - BUTTON_W - CLEAR_W
		local onX = over and self:getMouseX() >= cx and self:getMouseX() < cx + CLEAR_W
		if onX then
			Draw.fill(self, cx, 1, CLEAR_W, self.height - 2, t.hover)
		end
		if font ~= self.xFont then
			self.xFont = font
			self.xWidth = getTextManager():MeasureStringX(font, "x")
		end
		Draw.text(self, "x", cx + math.floor((CLEAR_W - self.xWidth) / 2), ty, onX and t.text or t.dim, font)
	end
	-- Picker button.
	local bx = self.width - BUTTON_W
	if over and self:getMouseX() >= bx then
		Draw.fill(self, bx, 1, BUTTON_W - 1, self.height - 2, t.hover)
	end
	Draw.fill(self, bx, 3, 1, self.height - 6, t.inputBorder)
	Draw.caret(self, bx + math.floor(BUTTON_W / 2), math.floor(self.height / 2) - 1, 3, t.dim, self:isPickerOpen())
	-- Entry text colour follows the whisper accent so the name reads as a name.
	self.entry:setTextRGBA(accent.r, accent.g, accent.b, self.bcAlpha or 1)
end

-- Problem (if any) with the current name, for the composer's status line.
function RecipientField:problem()
	local name = self.entry:getInternalText() or ""
	if name == "" then
		return "Choose who to whisper"
	end
	return Port.recipientProblem(name)
end

return RecipientField
