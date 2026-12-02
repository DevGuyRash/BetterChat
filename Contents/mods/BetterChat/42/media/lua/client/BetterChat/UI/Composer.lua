-- The composer: the input row of the chat window, rebuilt as segments.
--
--   segmented  [Whisper v] ["Bob Smith" v] [message .................. 37/200]
--   chip       [Say v] [message ...............................................]
--   classic    the vanilla single line, untouched
--
-- Vanilla's own text entry stays the message segment, so everything the game
-- and the engine attach to it keeps working; the composer only adds segments
-- to its left, moves it over, and routes keys to whatever popup is open.
local Theme = require("BetterChat/UI/Theme")
local Port = require("BetterChat/UI/Port")
local StreamChip = require("BetterChat/UI/StreamChip")
local RecipientField = require("BetterChat/UI/RecipientField")
local ListPopup = require("BetterChat/UI/ListPopup")
local Draw = require("BetterChat/UI/Draw")

local Composer = {}

local GAP = 3
-- Widest message preview in the whisper chooser, so it fits small screens.
local PREVIEW_W = 260

-- Placeholder text that says where the message will go.
local PLACEHOLDERS = {
	say = "Say something nearby",
	yell = "Shout, heard far away",
	whisper = "Whisper",
	faction = "Message your faction",
	safehouse = "Message your safehouse",
	general = "Message everyone on the server",
	admin = "Message the admins",
}

local state = nil
local listening = false

-- Vanilla's unfocus makes the message entry non-editable, so every path that
-- puts the keyboard into the composer goes through the chat's own focus first.
local function ensureChatFocus()
	if not ISChat.focused and ISChat.instance then
		ISChat.instance:focus()
	end
end

local function setIfChanged(el, x, w)
	if el:getX() ~= x then
		el:setX(x)
	end
	if w and el:getWidth() ~= w then
		el:setWidth(w)
	end
end

-- Which layout applies right now. The setting picks the style; whisper is
-- the only stream with a recipient segment.
function Composer.layout()
	return state and state.mode or "classic"
end

local function wantsRecipient()
	return state.mode == "segmented" and Port.composition().stream == "whisper"
end

local function chatAlpha(chat)
	-- Match vanilla's own fade of the text entry (ISChat:makeFade).
	if not chat.fade then
		return 1
	end
	return chat:calcAlpha(ISChat.minTextEntryOpaque, ISChat.maxTextEntryOpaque, chat.fade:fraction())
end

function Composer.placeholder()
	local comp = Port.composition()
	if comp.stream == "whisper" then
		if comp.recipient and comp.recipient ~= "" then
			return 'Whisper to "' .. comp.recipient .. '"'
		end
		return "Whisper"
	end
	return PLACEHOLDERS[comp.stream] or ""
end

-- Reflow the row. Called every frame from the chat's prerender; only touches
-- the Java side when something actually moved.
function Composer.reflow()
	local s = state
	if not s then
		return
	end
	local chat, entry = s.chat, s.chat.textEntry
	if not entry then
		return
	end
	local inset = chat.inset or 2
	local y, h = entry:getY(), entry:getHeight()
	local right = chat:getWidth() - inset
	local x = inset
	local showChip = s.mode ~= "classic"
	s.chip:setVisible(showChip)
	if showChip then
		if s.chip:getY() ~= y then
			s.chip:setY(y)
		end
		if s.chip:getHeight() ~= h then
			s.chip:setHeight(h)
		end
		local cw = math.floor(s.chip:preferredWidth())
		setIfChanged(s.chip, x, cw)
		x = x + cw + GAP
	end
	local showRecipient = showChip and wantsRecipient()
	s.recipient:setVisible(showRecipient)
	if showRecipient then
		if s.recipient:getY() ~= y then
			s.recipient:setY(y)
		end
		if s.recipient:getHeight() ~= h then
			s.recipient:setHeight(h)
		end
		local rw = math.floor(s.recipient:preferredWidth())
		setIfChanged(s.recipient, x, rw)
		x = x + rw + GAP
	end
	local entryW = math.max(40, right - x)
	if entry:getWidth() ~= entryW then
		-- UITextBox2 draws its frame as a separate UINineGrid child sized when
		-- the box was created; it does not follow setWidth, so size it too.
		local frame = entry.javaObject and entry.javaObject:getFrame()
		if frame then
			frame:setWidth(entryW)
		end
	end
	setIfChanged(entry, x, entryW)
	local alpha = chatAlpha(chat)
	s.chip.bcAlpha = alpha
	s.recipient.bcAlpha = alpha
	local ph = s.mode ~= "classic" and Composer.placeholder() or ""
	if ph ~= s.placeholder then
		s.placeholder = ph
		entry:setPlaceholderText(ph)
	end
end

-- Status drawn inside the message segment's right edge: slow-mode countdown,
-- or the character count once it gets close to the limit, or the reason the
-- composition cannot be sent.
function Composer.renderStatus()
	local s = state
	if not s or s.mode == "classic" then
		return
	end
	local chat, entry = s.chat, s.chat.textEntry
	local t = Theme.get()
	local font = UIFont.Small
	local fh = getTextManager():getFontHeight(font)
	local y = entry:getY() + math.floor((entry:getHeight() - fh) / 2)
	local x = entry:getX() + entry:getWidth() - 6
	local alpha = chatAlpha(chat)
	local slow = Port.slowModeRemainingMs()
	local text, color
	if slow and slow > 0 then
		text, color = math.ceil(slow / 1000) .. "s", t.warn
	else
		local limit = Port.characterLimit()
		local len = #(entry:getInternalText() or "")
		-- The server's limit covers a whisper's recipient too, as it goes on
		-- the wire: quoted when it contains a space, then one separating space.
		local recipient = wantsRecipient() and Port.composition().recipient
		if recipient and recipient ~= "" then
			len = len + #recipient + 1 + (string.find(recipient, " ", 1, true) and 2 or 0)
		end
		if limit and limit > 0 and len >= math.floor(limit * 0.8) then
			text = len .. "/" .. limit
			color = len >= limit and t.bad or t.dim
		elseif wantsRecipient() and ISChat.focused then
			local problem = s.recipient:problem()
			if problem and len > 0 then
				text, color = problem, t.warn
			end
		end
	end
	if text then
		chat:drawTextRight(text, x, y, color.r, color.g, color.b, alpha, font)
	end
end

-- Keys arriving at the message entry go to an open popup first.
-- The chooser for an ambiguous /w line ("Bob" or "Bob meet"?). It follows
-- the engine: open while the composition lists splits, closed otherwise.
local function closeSplits()
	local popup = state and state.splits
	if popup then
		state.splits = nil
		popup:close()
	end
end

local function splitRows(names, raw)
	local rows = { { section = true, label = "Who is this whisper for? (Up/Down, then Enter)" } }
	for _, name in ipairs(names) do
		-- A long message is cut to a preview with an ellipsis; the first 80
		-- bytes are plenty to measure and keep each keystroke cheap.
		local body = string.sub(raw, #name + 2, #name + 81)
		rows[#rows + 1] = {
			key = name,
			label = '"' .. name .. '"',
			hint = body ~= "" and Draw.fit(Theme.get().font, body, PREVIEW_W) or "(no message)",
		}
	end
	return rows
end

-- force reopens a chooser the player closed (Enter on a still-ambiguous line).
local function syncSplits(force)
	local s = state
	local comp = Port.composition()
	local names = comp.splits
	if not names or #names == 0 then
		closeSplits()
		return
	end
	local raw = comp.text or ""
	local open = s.splits and s.splits:isOpen()
	if open then
		-- Same chooser, new text: keep it (and any selection) in place.
		if s.splitsFor ~= raw then
			s.splitsFor = raw
			s.splits:setRows(splitRows(names, raw))
		end
		return
	end
	-- Closed by the player for this text: stay closed until asked again.
	if s.splits and s.splitsFor == raw and not force then
		return
	end
	closeSplits()
	local popup
	popup = ListPopup:new({
		rows = splitRows(names, raw),
		minWidth = 220,
		-- Nothing preselected: Enter must not pick the shortest name by habit.
		noDefault = true,
		onPick = function(row)
			if state then
				Port.chooseRecipient(state.splitsFor, row.key)
			end
		end,
	})
	popup:initialise()
	popup:instantiate()
	local entry = s.chat.textEntry
	popup:openAt(entry:getAbsoluteX(), entry:getAbsoluteY(), entry:getWidth(), entry:getHeight(), true)
	s.splits, s.splitsFor = popup, raw
end

local function routeKey(action)
	local s = state
	if s.chip:menuKey(action) then
		return true
	end
	local popup = s.splits
	if action == "enter" and not (popup and popup:isOpen()) then
		local splits = Port.composition().splits
		if splits and #splits > 0 then
			syncSplits(true)
			return true
		end
	end
	if popup and popup:isOpen() then
		if action == "up" then
			popup:move(-1)
		elseif action == "down" then
			popup:move(1)
		elseif action == "enter" then
			popup:activate()
		elseif action == "escape" then
			-- Leave the line as typed; it still can't be sent until chosen.
			popup:close()
		else
			return false
		end
		return true
	end
	return false
end

local function wrap(entry, name, action)
	local previous = entry[name]
	entry[name] = function(self, ...)
		if routeKey(action) then
			return
		end
		if previous then
			return previous(self, ...)
		end
	end
end

local function wrapOtherKey(entry)
	local previous = entry.onOtherKey
	entry.onOtherKey = function(self, key, ...)
		if key == Keyboard.KEY_ESCAPE and routeKey("escape") then
			return
		end
		if previous then
			return previous(self, key, ...)
		end
	end
end

-- Focus the segment that needs input next: the recipient when a whisper has
-- none, otherwise the message.
function Composer.focusNext()
	local s = state
	ensureChatFocus()
	if wantsRecipient() and not Port.composition().recipient then
		s.recipient:focus()
	else
		s.chat.textEntry:focus()
	end
end

function Composer.recipientFocused()
	return state ~= nil and state.recipient:isVisible() and state.recipient:isFocused()
end

-- Attach to a chat window. Safe to call again: a second call only updates
-- the mode.
function Composer.attach(chat, mode)
	if state and state.chat == chat then
		Composer.setMode(mode)
		return
	end
	local entry = chat.textEntry
	local h = entry:getHeight()
	-- The game unfocuses the chat (a click in the world, Escape) through
	-- ISChat:unfocus, which only releases its own entry. Release ours too, or
	-- a faded chat would keep taking keystrokes in the recipient or search box.
	local unfocus = chat.unfocus
	chat.unfocus = function(self, ...)
		unfocus(self, ...)
		if state and state.chat == self then
			state.recipient:unfocus()
			Composer.closePopups()
		end
	end
	local chip = StreamChip:new(0, entry:getY(), h, function()
		Composer.focusNext()
	end)
	chip:initialise()
	chip:instantiate()
	chip:setAnchorTop(false)
	chip:setAnchorBottom(true)
	chat:addChild(chip)

	local recipient = RecipientField:new(0, entry:getY(), h, {
		onSubmit = function()
			ensureChatFocus()
			chat.textEntry:focus()
		end,
		onActivate = ensureChatFocus,
		onKey = function(key)
			if key == Keyboard.KEY_ESCAPE then
				if not routeKey("escape") then
					-- The chat's unfocus only releases its own entry; release ours.
					state.recipient:unfocus()
					ISChat.instance:unfocus()
				end
			end
		end,
	})
	recipient:initialise()
	recipient:instantiate()
	recipient:setAnchorTop(false)
	recipient:setAnchorBottom(true)
	chat:addChild(recipient)

	state = { chat = chat, chip = chip, recipient = recipient, mode = mode or "segmented" }

	wrap(entry, "onPressUp", "up")
	wrap(entry, "onPressDown", "down")
	wrap(entry, "onCommandEntered", "enter")
	wrapOtherKey(entry)

	local prerender = chat.prerender
	chat.prerender = function(self)
		prerender(self)
		Composer.reflow()
	end
	local render = chat.render
	chat.render = function(self)
		render(self)
		Composer.renderStatus()
	end

	if not listening then
		listening = true
		Port.onChange(function(what)
			if not state then
				return
			end
			if what == "composition" or what == "stream" then
				state.recipient:syncFromComposition()
				syncSplits()
			elseif what == "wants-recipient" then
				-- Lay out first: the recipient box only shows for whispers.
				Composer.reflow()
				if state.recipient:isVisible() then
					state.recipient:focus()
				end
			end
		end)
	end
	entry:bringToTop()
	Composer.reflow()
end

function Composer.setMode(mode)
	if not state then
		return
	end
	state.mode = mode or "segmented"
	state.placeholder = nil
	if state.mode == "classic" then
		state.chat.textEntry:setPlaceholderText("")
	end
	Composer.reflow()
end

function Composer.closePopups()
	if not state then
		return
	end
	if state.chip:isMenuOpen() then
		state.chip.menu:close()
	end
	if state.recipient:isPickerOpen() then
		state.recipient.picker:close()
	end
	closeSplits()
end

return Composer
