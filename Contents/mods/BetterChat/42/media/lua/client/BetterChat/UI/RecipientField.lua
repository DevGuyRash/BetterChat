-- The recipient segment of the whisper composer. The name lives in its own
-- box, so clearing the message never clears who it is for. Names always read
-- quoted; the engine decides how they go on the wire. While typing, the best
-- completion shows as faint ghost text; Tab takes it (and cycles), and the
-- caret button opens the searchable picker.
require("ISUI/ISPanel")
require("ISUI/ISTextEntryBox")
local Theme = require("BetterChat/UI/Theme")
local Draw = require("BetterChat/UI/Draw")
local Port = require("BetterChat/UI/Port")
local RecipientPicker = require("BetterChat/UI/RecipientPicker")

local RecipientField = ISPanel:derive("BCRecipientField")

local QUOTE_W = 6
local BUTTON_W = 18
local MIN_W = 90
local MAX_W = 200

-- hooks: onSubmit() moves focus to the message, onKey(key) for shared keys.
function RecipientField:new(x, y, h, hooks)
	local o = ISPanel.new(self, x, y, MIN_W, h)
	o.hooks = hooks or {}
	o.background = false
	o.ghost = nil
	o.picker = nil
	return o
end

function RecipientField:createChildren()
	local t = Theme.get()
	local entry = ISTextEntryBox:new("", QUOTE_W, 0, self.width - QUOTE_W * 2 - BUTTON_W, self.height)
	entry.font = t.font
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
		-- What the player typed is the completion prefix until they type
		-- again; names Tab inserts never become the new prefix.
		field.fragment = field.entry:getInternalText() or ""
		field:updateGhost()
		field:commitText()
	end
	entry.onCommandEntered = function()
		-- Enter keeps exactly what was typed: the ghost is only a suggestion,
		-- and the account it names may not be the one meant. Tab takes it.
		field.ghost = nil
		if field.hooks.onSubmit then
			field.hooks.onSubmit()
		end
	end
	entry.onOtherKey = function(_, key)
		if key == Keyboard.KEY_TAB then
			field:cycle(isKeyDown(Keyboard.KEY_LSHIFT) or isKeyDown(Keyboard.KEY_RSHIFT))
		elseif field.hooks.onKey then
			field.hooks.onKey(key)
		end
	end
	entry.onPressUp = function()
		if field.hooks.onKey then
			field.hooks.onKey(Keyboard.KEY_UP)
		end
	end
	entry.onPressDown = function()
		if field.hooks.onKey then
			field.hooks.onKey(Keyboard.KEY_DOWN)
		end
	end
	self:addChild(entry)
	self.entry = entry
	self:layoutEntry(t.font)
end

-- The game's text box draws its text at the top, `inset` below its edge, not
-- centred. So the entry is one line tall and placed where a centred line
-- starts, and the quotes and the suggestion are drawn on that same line.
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
	self.laidFont, self.laidHeight = font, self.height
end

-- Width the field wants: the name plus quotes and the button, within limits.
function RecipientField:preferredWidth()
	local font = Theme.get().font
	local name = self.entry and self.entry:getInternalText() or ""
	local w = getTextManager():MeasureStringX(font, name ~= "" and name or "name") + QUOTE_W * 2 + BUTTON_W + 14
	return math.max(MIN_W, math.min(MAX_W, w))
end

function RecipientField:setWidth(w)
	ISPanel.setWidth(self, w)
	if self.entry then
		self.entry:setWidth(w - QUOTE_W * 2 - BUTTON_W)
	end
end

function RecipientField:setHeight(h)
	ISPanel.setHeight(self, h)
	self:layoutEntry(Theme.get().font)
end

-- Show the engine's recipient without re-triggering our own change handler.
function RecipientField:syncFromComposition()
	local r = Port.composition().recipient or ""
	if self.entry and self.entry:getInternalText() ~= r then
		-- A name chosen elsewhere (conversations, a toast) replaces what was
		-- typed, so the old fragment must not drive the next Tab.
		self.fragment = nil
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
	self.ghost = nil
	if typed == "" then
		return
	end
	local best = Port.complete(typed, 0)
	-- Ghost text only when the best match extends what was typed, case-
	-- insensitively; otherwise it would contradict the visible letters.
	if best and #best > #typed and string.lower(string.sub(best, 1, #typed)) == string.lower(typed) then
		self.ghost = best
	end
end

function RecipientField:acceptGhost()
	if self.ghost then
		self:setName(self.ghost)
	end
end

function RecipientField:setName(name)
	self.fragment = nil
	self.settingText = true
	self.entry:setText(name or "")
	self.settingText = false
	self.ghost = nil
	Port.setRecipient(name)
end

function RecipientField:cycle(backwards)
	local prefix = self.fragment or self.entry:getInternalText() or ""
	local pick = Port.complete(prefix, backwards and -1 or 1)
	if pick then
		-- Keep the completion session alive: our own setText must not look
		-- like typing, or the next Tab would start a new session.
		self.settingText = true
		self.entry:setText(pick)
		self.settingText = false
		self.ghost = nil
		Port.setRecipient(pick)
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
	self.picker = RecipientPicker.open(self, "", function(username)
		field:setName(username)
		if field.hooks.onSubmit then
			field.hooks.onSubmit()
		end
	end, function()
		field.pickerClosedAt = getTimestampMs()
		-- Give the keyboard back to the name box rather than the game.
		if ISChat.focused then
			field:focus()
		end
	end)
end

function RecipientField:isPickerOpen()
	return self.picker ~= nil and self.picker:isOpen()
end

function RecipientField:onMouseDown(x, _y)
	if x >= self.width - BUTTON_W then
		if self:isPickerOpen() then
			self.picker:close()
		elseif getTimestampMs() - (self.pickerClosedAt or 0) > 150 then
			self:openPicker()
		end
		return true
	end
	self:focus()
	return true
end

function RecipientField:prerender()
	local t = Theme.get()
	if self.entry.font ~= t.font then
		self.entry:setFont(t.font)
	end
	local accent = Theme.stream("whisper")
	local focused = self:isFocused()
	Draw.fill(self, 0, 0, self.width, self.height, t.input)
	Draw.frame(self, 0, 0, self.width, self.height, focused and t.inputFocus or t.inputBorder)
	local font = t.font
	if self.laidFont ~= font or self.laidHeight ~= self.height then
		self:layoutEntry(font)
	end
	local ty = self.textY
	local name = self.entry:getInternalText() or ""
	local inset = self.entry.javaObject and self.entry.javaObject:getInset() or 2
	local qc = name ~= "" and accent or t.faint
	Draw.text(self, '"', 2, ty, qc, font)
	local nameW = getTextManager():MeasureStringX(font, name)
	local endX = QUOTE_W + inset + nameW
	if self.ghost then
		local rest = string.sub(self.ghost, #name + 1)
		local restW = getTextManager():MeasureStringX(font, rest)
		if endX + restW < self.width - BUTTON_W - QUOTE_W then
			Draw.text(self, rest, endX, ty, t.faint, font)
			endX = endX + restW
		end
	end
	if name ~= "" then
		Draw.text(self, '"', math.min(endX + 1, self.width - BUTTON_W - QUOTE_W), ty, qc, font)
	end
	-- Picker button.
	local bx = self.width - BUTTON_W
	if self:isMouseOver() and self:getMouseX() >= bx then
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
