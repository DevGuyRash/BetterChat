-- The composer: the input row of the chat window, rebuilt as segments.
--
--   segmented  [Whisper v] ["Bob Smith" v] [message .................. 37/200]
--   chip       [Say v] [message ...............................................]
--   classic    the vanilla single line, untouched
--   tabs       as segmented, but the stream tabs (UI/StreamTabs.lua) are the
--              stream box: the chip shows only on the Everything tab
--
-- Vanilla's own text entry stays the message segment, so everything the game
-- and the engine attach to it keeps working; the composer only adds segments
-- to its left, moves it over, and routes keys to whatever popup is open.
local Theme = require("BetterChat/UI/Theme")
local Port = require("BetterChat/UI/Port")
local StreamChip = require("BetterChat/UI/StreamChip")
local RecipientField = require("BetterChat/UI/RecipientField")
local ListPopup = require("BetterChat/UI/ListPopup")
local WordKeys = require("BetterChat/UI/WordKeys")
local Toast = require("BetterChat/UI/Toast")
local Conversations = require("BetterChat/UI/Conversations")
local Press = require("BetterChat/UI/Press")
local Draw = require("BetterChat/UI/Draw")
local Navigation = require("BetterChat/Navigation")
local Layout = require("BetterChat/Layout")

local Composer = {}

local GAP = 3
-- How often, while a box shows names, to ask who is online (the engine
-- throttles the real work further).
local ROSTER_MS = 1000
-- A box must have had the caret at its edge for this many frames before an
-- arrow key at that edge moves on, so the key press that brought the caret
-- there does not also move focus.
local EDGE_FRAMES = 3
-- Enter events closer together than this are a held key repeating.
local ENTER_QUIET_MS = 60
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
local quietSlowMode

-- The status at the message box's right edge (slow-mode countdown, character
-- count, a problem with the name): its font and its gap to the box's edge.
local STATUS_FONT = UIFont.Small
local STATUS_PAD = 6

-- The slow-mode countdown as shown ("12s"), or nil when it is not running.
local function slowText()
	local slow = Port.slowModeRemainingMs()
	if slow and slow > 0 then
		return math.ceil(slow / 1000) .. "s"
	end
	return nil
end

-- Whether a status fits in the message box with its gap on both sides.
local function statusFits(entry, text)
	return getTextManager():MeasureStringX(STATUS_FONT, text) + STATUS_PAD * 2 <= entry:getWidth()
end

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

-- The stream chip is on show in every layout but classic, and in the tabs
-- layout only while the stream tabs leave the stream to it (Everything).
local function chipShown()
	return state.mode ~= "classic" and not (state.mode == "tabs" and state.chipHidden)
end

local function wantsRecipient()
	return (state.mode == "segmented" or state.mode == "tabs") and Port.composition().stream == "whisper"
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
			return "Whisper to " .. comp.recipient
		end
		return "Whisper"
	end
	return PLACEHOLDERS[comp.stream] or ""
end

-- The boxes the keyboard can move between, left to right.
local function boxList()
	if state.mode == "classic" then
		return { "message" }
	end
	local chip = chipShown()
	if wantsRecipient() then
		return chip and { "stream", "name", "message" } or { "name", "message" }
	end
	return chip and { "stream", "message" } or { "message" }
end

-- Which box has the keyboard: "stream", "name", "message", or nil.
function Composer.focusedBox()
	local s = state
	if not s then
		return nil
	end
	if s.chip:isFocused() then
		return "stream"
	end
	if s.recipient:isFocused() then
		return "name"
	end
	if s.chat.textEntry:isFocused() then
		return "message"
	end
	return nil
end

-- Give the keyboard to exactly one box. Focusing a text entry from Lua does
-- not release the one that had it (only a mouse click does), and every entry
-- that still believes it has the keyboard draws a caret, so the others are
-- released here first. `caret` ("start" or "end") places the caret; "all" (the
-- name box, entered from the keyboard) selects the name so typing replaces it.
function Composer.focusBox(which, caret)
	local s = state
	s.pendingMove = nil
	ensureChatFocus()
	-- An open picker's search box holds the keyboard; asking for a box closes it.
	if s.recipient:isPickerOpen() then
		s.recipient.picker:close()
	end
	local entry = s.chat.textEntry
	if which ~= "stream" then
		s.chip:unfocus()
	end
	if which ~= "name" then
		s.recipient:unfocus()
	end
	if which ~= "message" and entry:isFocused() then
		entry:unfocus()
	end
	if which == "stream" then
		s.chip:focus()
	elseif which == "name" then
		s.recipient:focus()
		if caret == "all" then
			s.recipient:selectAll()
		elseif caret then
			s.recipient:placeCaret(caret == "end")
		end
	else
		entry:focus()
		if caret then
			entry:setCursorPos(caret == "start" and 0 or #(entry:getInternalText() or ""))
		end
	end
	s.seenStream, s.seenName, s.seenMessage = s.chip:isFocused(), s.recipient:isFocused(), entry:isFocused()
end

-- Move to the next (dir > 0) or previous box. Right at the end of a name
-- first takes a suggestion, if there is one.
local function stepBox(which, dir)
	local s = state
	if which == "name" and dir > 0 and s.recipient:acceptGhost() then
		return
	end
	local target = Navigation.neighbour(boxList(), which, dir)
	if target then
		Composer.focusBox(target, target == "name" and "all" or (dir > 0 and "start" or "end"))
	end
end

-- Left at the start of a box and Right at its end move between boxes. The
-- game gives Lua no hook for those keys, so they are read as key-down edges,
-- and only while the caret has rested at that edge (see EDGE_FRAMES).
local function pollArrows(s, which)
	local entry = s.chat.textEntry
	local pos, len
	if which == "stream" then
		pos, len = 0, 0
	elseif which == "name" then
		pos, len = s.recipient:caret()
	else
		pos, len = entry:getCursorPos(), #(entry:getInternalText() or "")
	end
	if which ~= s.arrowBox then
		s.arrowBox, s.startFrames, s.endFrames = which, 0, 0
	end
	s.startFrames = pos == 0 and s.startFrames + 1 or 0
	s.endFrames = pos >= len and s.endFrames + 1 or 0
	local left, right = Keyboard.isKeyDown(Keyboard.KEY_LEFT), Keyboard.isKeyDown(Keyboard.KEY_RIGHT)
	local shift = Keyboard.isKeyDown(Keyboard.KEY_LSHIFT) or Keyboard.isKeyDown(Keyboard.KEY_RSHIFT)
	-- Ctrl+Left and Ctrl+Right are word moves inside a text box (see WordKeys), never a hop;
	-- the stream box has no text, so they hop from it as before.
	local ctrl = which ~= "stream"
		and (Keyboard.isKeyDown(Keyboard.KEY_LCONTROL) or Keyboard.isKeyDown(Keyboard.KEY_RCONTROL))
	if not shift and not ctrl then
		-- The key press is still queued for the box that has the keyboard (the game
		-- delivers it after this frame is drawn), so the move waits for the next
		-- frame: otherwise the same press would also act in the box it moves to.
		if left and not s.leftDown and s.startFrames >= EDGE_FRAMES then
			s.pendingMove, s.pendingFrom = -1, which
		elseif right and not s.rightDown and s.endFrames >= EDGE_FRAMES then
			s.pendingMove, s.pendingFrom = 1, which
			-- Right at the end of a name means the suggestion as it stands now.
			s.pendingSerial = s.recipient.ghostSerial
		end
	end
	s.leftDown, s.rightDown = left, right
end

-- Whether an Enter that just arrived is a new press. The first Enter of a press
-- acts and marks the key held; the repeats of a held key are refused until it is
-- released (see reflow), so one held press can never also send.
function Composer.freshEnter()
	local s = state
	if not s then
		return false
	end
	-- Every Enter event, repeats included, counts as the key still being active.
	s.enterAt = getTimestampMs()
	if s.enterHeld then
		return false
	end
	s.enterHeld = true
	return true
end

-- Called once per rendered frame: once Enter has been seen up in two frames in a row, or up
-- and quiet for a moment since the last Enter event, the next Enter is a new press. One frame up is not
-- enough alone, because a held key's repeats can read as a brief release on some
-- systems; two in a row is a real release, so a quick second press right after
-- it still counts. (A lab step that sends two Enters in one instant passes
-- `released`.)
function Composer.sampleEnter(released)
	local s = state
	if not s or not s.enterHeld then
		return
	end
	local up = not Keyboard.isKeyDown(Keyboard.KEY_RETURN) and not Keyboard.isKeyDown(Keyboard.KEY_NUMPADENTER)
	s.enterUpFrames = up and (s.enterUpFrames or 0) + 1 or 0
	if released or (up and (s.enterUpFrames >= 2 or getTimestampMs() - (s.enterAt or 0) > ENTER_QUIET_MS)) then
		s.enterHeld = false
		s.enterUpFrames = 0
	end
end

-- Let go of every BetterChat box so the keyboard returns to the game.
local function releaseBoxes()
	local s = state
	if not s then
		return
	end
	if s.recipient:isPickerOpen() then
		s.recipient.picker:close()
	end
	s.pendingMove = nil
	s.chip:unfocus()
	s.recipient:unfocus()
end

-- Only one box may hold the keyboard. When the game or another mod focuses a
-- box behind our back, the newcomer wins and the rest are released.
local function enforceOneCaret(s)
	local entry = s.chat.textEntry
	local a, b, c = s.chip:isFocused(), s.recipient:isFocused(), entry:isFocused()
	-- The picker's search box owns the keyboard while it is open. A box focused
	-- behind its back (the chat reopened, a click) closes it.
	if c and s.recipient:isPickerOpen() then
		Composer.focusBox("message")
		return
	end
	local count = (a and 1 or 0) + (b and 1 or 0) + (c and 1 or 0)
	if count > 1 then
		local keep
		if a and not s.seenStream then
			keep = "stream"
		elseif b and not s.seenName then
			keep = "name"
		else
			keep = "message"
		end
		Composer.focusBox(keep)
		return
	end
	s.seenStream, s.seenName, s.seenMessage = a, b, c
end

-- While names are on show (the name box has the keyboard, or the picker is
-- open) follow players joining and leaving: ask who is online about once a
-- second and, when the set of names changed, redo the suggestion and the
-- picker's rows.
local function followRoster(s, now)
	if now - (s.rosterAt or 0) < ROSTER_MS then
		return
	end
	s.rosterAt = now
	local version = Port.rosterTick()
	-- An open picker also follows time: a name stops being confirmed online when
	-- its scoreboard reply gets old, with no new roster to say so.
	local confirmed = s.recipient:isPickerOpen() and Port.confirmedCount() or nil
	if version == s.rosterSeen and (confirmed == nil or confirmed == s.confirmedSeen) then
		s.confirmedSeen = confirmed
		return
	end
	s.rosterSeen = version
	s.confirmedSeen = confirmed
	if s.recipient:isFocused() then
		s.recipient:updateGhost()
	end
	if s.recipient:isPickerOpen() then
		s.recipient.picker:refresh()
	end
end

-- When the chat is locked (vanilla flips ISChat.focused without unfocusing) or
-- hidden (Close hides the window and leaves the game's own box focused), no box
-- may keep the keyboard: the game's keys would go to a box nobody can see, and
-- Enter would send the draft from a chat nobody can see. Unfocusing keeps the
-- draft text.
function Composer.guard()
	local s = state
	if not s or (ISChat.focused and s.chat:getIsVisible()) then
		return
	end
	local native = s.chat.textEntry
	if s.chip:isFocused() or s.recipient:isFocused() or s.recipient:isPickerOpen() or native:isFocused() then
		releaseBoxes()
		if native:isFocused() then
			native:unfocus()
		end
	end
end

-- A left click outside the chat hands the keyboard back to the game, wherever it
-- lands (see Navigation.releasesOnClick). Called on every update of the chat,
-- where the game handles the mouse (a quick click on a panel can fall between
-- two draws). A press is decided at the next update, after every element had
-- its turn to claim it. The draft is kept.
local buttonWasDown = false
local pending = nil

local function inside(el, x, y)
	local ax, ay = el:getAbsoluteX(), el:getAbsoluteY()
	return x >= ax and y >= ay and x < ax + el:getWidth() and y < ay + el:getHeight()
end

function Composer.clickAway()
	local down = isMouseButtonDown(0)
	local pressedNow = isMouseButtonPressed(0) or (down and not buttonWasDown)
	buttonWasDown = down
	local s = state
	if pending then
		local p = pending
		pending = nil
		local claimed = Press.take()
		if
			s
			and ISChat.focused
			and Navigation.releasesOnClick({
				focused = true,
				pressed = true,
				overChat = p.overChat,
				overOwn = claimed or p.overOwn,
				menuOpen = p.onMenu,
			})
		then
			s.chat:unfocus()
		end
	end
	if pressedNow and s and ISChat.focused then
		local x, y = getMouseX(), getMouseY()
		pending = {
			overChat = inside(s.chat, x, y),
			overOwn = ListPopup.pointerOver() or Toast.pointerOver() or Conversations.pointerOver(),
			onMenu = Press.onChatMenu(x, y),
		}
	elseif not pending then
		-- No press to decide: a claim left from another one speaks for nothing.
		Press.take()
	end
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
	local showChip = chipShown()
	local showRecipient = s.mode ~= "classic" and wantsRecipient()
	-- How the row's width is shared (Layout.row): the stream box shrinks to a
	-- short label before the name box is squeezed, so the start of the name is
	-- always readable.
	local w1, w2, w3 = 0, 0, 0
	if showChip then
		w1, w2, w3 = s.chip:widths()
	end
	local minName = showRecipient and s.recipient:minWidth() or 0
	local plan = Layout.row(right - inset, { math.floor(w1), math.floor(w2), math.floor(w3) }, minName, showRecipient)
	s.chip:setVisible(showChip)
	if showChip then
		s.chip:setLevel(plan.level)
		if s.chip:getY() ~= y then
			s.chip:setY(y)
		end
		if s.chip:getHeight() ~= h then
			s.chip:setHeight(h)
		end
		setIfChanged(s.chip, x, plan.chip)
		x = x + plan.chip + GAP
	end
	s.recipient:setVisible(showRecipient)
	if showRecipient then
		if s.recipient:getY() ~= y then
			s.recipient:setY(y)
		end
		if s.recipient:getHeight() ~= h then
			s.recipient:setHeight(h)
		end
		setIfChanged(s.recipient, x, plan.name)
		x = x + plan.name + GAP
	end
	-- Whatever is left, never past the chat's edge (a row too narrow for all three
	-- boxes gives the message box nothing rather than overflowing).
	x = math.min(x, right - 1)
	local entryW = right - x
	if entry:getWidth() ~= entryW then
		-- UITextBox2 draws its frame as a separate UINineGrid child sized when
		-- the box was created; it does not follow setWidth, so size it too.
		local frame = entry.javaObject and entry.javaObject:getFrame()
		if frame then
			frame:setWidth(entryW)
		end
	end
	setIfChanged(entry, x, entryW)
	-- Vanilla sizes a lone chat text panel from the panel's top (the title bar)
	-- but places it `inset` lower, so it ends `inset` pixels inside the row and
	-- the row covers the bottom of the last line. Keep the text above the row.
	local text = chat.chatText
	if chat.tabCnt == 1 and text then
		local want = y - text:getY() - inset
		if text:getHeight() ~= want and want > 0 then
			text:setHeight(want)
		end
	end
	local catching = not ISChat.focused and chat:getIsVisible()
	-- Children are drawn and picked in the order they were added, last on top. The
	-- chat adds its text panel when a tab arrives, which can be after this row was
	-- built, and the panel (background off, so invisible) then takes the mouse
	-- first. Re-adding a widget puts it last again. (bringToTop is not used: it
	-- pushes the widget onto the game's top-level list, and the chat then stops
	-- routing mouse events to it.)
	local relayer = text ~= s.layerText or catching ~= s.catching or showRecipient ~= s.layerRecipient
	if relayer then
		s.layerText, s.layerRecipient = text, showRecipient
		if showChip then
			chat:removeChild(s.chip)
			chat:addChild(s.chip)
		end
		if showRecipient then
			chat:removeChild(s.recipient)
			chat:addChild(s.recipient)
		end
	end
	if catching ~= s.catching then
		s.catching = catching
		s.catcher:setVisible(catching)
	end
	if relayer and catching then
		chat:removeChild(s.catcher)
		chat:addChild(s.catcher)
	end
	if catching then
		if s.catcher:getY() ~= y then
			s.catcher:setY(y)
		end
		if s.catcher:getHeight() ~= h then
			s.catcher:setHeight(h)
		end
		setIfChanged(s.catcher, inset, math.max(20, right - inset))
	end
	local alpha = chatAlpha(chat)
	s.chip.bcAlpha = alpha
	s.recipient.bcAlpha = alpha
	local ph = s.mode ~= "classic" and Composer.placeholder() or ""
	if ph ~= s.placeholder then
		s.placeholder = ph
		entry:setPlaceholderText(ph)
	end
	if ISChat.focused then
		-- A move decided last frame, after that frame's key reached the old box.
		if s.pendingMove then
			local dir, from = s.pendingMove, s.pendingFrom
			s.pendingMove = nil
			-- The suggestion changed since the key (typing in the same frame): the
			-- key meant the old one, which is gone, so it does nothing.
			local stale = from == "name" and dir > 0 and s.recipient.ghostSerial ~= s.pendingSerial
			if Composer.focusedBox() == from and not stale then
				stepBox(from, dir)
			end
		end
		-- A hidden box must not keep the keyboard.
		if (not showRecipient and s.recipient:isFocused()) or (not showChip and s.chip:isFocused()) then
			Composer.focusBox("message")
		end
		enforceOneCaret(s)
		local which = Composer.focusedBox()
		if which then
			pollArrows(s, which)
		else
			s.arrowBox = nil
		end
		if s.recipient:isFocused() or s.recipient:isPickerOpen() then
			followRoster(s, getTimestampMs())
		end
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
	local font = STATUS_FONT
	local fh = getTextManager():getFontHeight(font)
	local y = entry:getY() + math.floor((entry:getHeight() - fh) / 2)
	local x = entry:getX() + entry:getWidth() - STATUS_PAD
	local alpha = chatAlpha(chat)
	if t.frameEntry then
		-- The game's frame around the message box is dim; draw the theme's over it.
		local c = t.inputBorder
		chat:drawRectBorder(entry:getX(), entry:getY(), entry:getWidth(), entry:getHeight(), alpha, c.r, c.g, c.b)
	end
	local text, color = slowText(), t.warn
	if not text then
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
	-- Only when it fits inside the message box: in a row too narrow for it, it
	-- would be drawn over the other boxes. It sits on the box's own colour, so a
	-- long draft under it never shows through.
	if text and statusFits(entry, text) then
		local tw = getTextManager():MeasureStringX(font, text)
		local inset = 3
		Draw.fill(
			chat,
			x - tw - inset,
			entry:getY() + inset,
			tw + STATUS_PAD,
			entry:getHeight() - inset * 2,
			t.input,
			alpha
		)
		chat:drawTextRight(text, x, y, color.r, color.g, color.b, alpha, font)
	end
end

-- Whether the composer shows the slow-mode countdown itself (renderStatus):
-- in every layout but classic, which keeps the game's own, and only while the
-- message box has room for it (a box too narrow leaves it to the game's).
function Composer.ownsSlowMode()
	if not state or state.mode == "classic" then
		return false
	end
	local entry = state.chat.textEntry
	return entry ~= nil and statusFits(entry, slowText() or "99s")
end

-- The game shows its slow-mode countdown as the window title with a red border
-- (ISChat.ontick, while showSlowModeFeedback is set: its own command handler
-- sets it on a refused line). Where the composer shows the countdown itself,
-- put the title and the border back as the game leaves them when it ends.
-- When the composer stops showing it while the countdown still runs (a switch
-- to classic, or the box grew too narrow), hand it back to the game's.
quietSlowMode = function(chat)
	local owns = Composer.ownsSlowMode()
	if owns then
		if chat.showSlowModeFeedback then
			chat.showSlowModeFeedback = false
			chat:setTitle(nil)
			chat.borderColor = { r = 1, g = 1, b = 1, a = 0 }
		end
	elseif state and state.ownedSlow and not chat.showSlowModeFeedback and slowText() then
		chat.showSlowModeFeedback = true
	end
	if state then
		state.ownedSlow = owns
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
			hint = body ~= "" and Draw.fit(Draw.rowFont(Theme.get().font), body, PREVIEW_W) or "(no message)",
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

-- Enter in the message box (and in the whisper chooser, which it drives) acts
-- once per press, and never repeats into a send after another box's Enter.
local function wrapEnter(entry)
	local previous = entry.onCommandEntered
	entry.onCommandEntered = function(self, ...)
		if not Composer.freshEnter() then
			return
		end
		if routeKey("enter") then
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
		-- Tab and Shift+Tab step through the streams, and a whisper's name box is a
		-- stop of its own: Tab onto Whisper lands in the name, Shift+Tab on Whisper
		-- goes back to it (see RecipientField:tab for Tab from there).
		if key == Keyboard.KEY_TAB then
			local back = Keyboard.isKeyDown(Keyboard.KEY_LSHIFT) or Keyboard.isKeyDown(Keyboard.KEY_RSHIFT)
			local wasWhisper = wantsRecipient()
			if back and wasWhisper then
				Composer.focusBox("name", "end")
				return
			end
			if previous then
				previous(self, key, ...)
			end
			if not back and not wasWhisper and wantsRecipient() then
				Composer.reflow()
				Composer.focusBox("name", "end")
			end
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
	if wantsRecipient() and not Port.composition().recipient then
		Composer.focusBox("name")
	else
		Composer.focusBox("message")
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
			state.pendingMove = nil
			state.recipient:unfocus()
			state.chip:unfocus()
			Composer.closePopups()
		end
	end
	-- The close and lock buttons release the keyboard at the moment they act, so
	-- nothing depends on a tick coming (a paused game runs different ones). The
	-- buttons hold the game's functions, so wrap what the buttons call.
	for _, button in ipairs({ chat.closeButton, chat.lockButton }) do
		local onclick = button and button.onclick
		if onclick then
			button.onclick = function(...)
				onclick(...)
				if state and state.chat == chat then
					Composer.guard()
				end
			end
		end
	end
	local chip = StreamChip:new(0, entry:getY(), h, function()
		Composer.focusNext()
	end, function(action)
		-- Keys that leave the stream box: Enter or Right, Escape (back to the
		-- message, chat stays open), Tab (cycle streams) and a click.
		if action == "next" then
			stepBox("stream", 1)
		elseif action == "escape" then
			Composer.focusBox("message")
		elseif action == "tab" or action == "back" then
			state.chip:cycleStream(action == "back" and -1 or 1)
		elseif action == "click" then
			Composer.focusBox("stream")
		end
	end)
	chip.freshEnter = function()
		return Composer.freshEnter()
	end
	chip:initialise()
	chip:instantiate()
	chip:setAnchorTop(false)
	chip:setAnchorBottom(true)
	chat:addChild(chip)

	local recipient = RecipientField:new(0, entry:getY(), h, {
		-- Enter, a picked name or a complete name on Tab: on to the message.
		onSubmit = function()
			Composer.focusBox("message", "end")
		end,
		-- Escape leaves the name box for the message; the chat stays open.
		onEscape = function()
			Composer.focusBox("message")
		end,
		-- Shift+Tab: the previous stream, typing in the message.
		onBack = function()
			state.chip:cycleStream(-1)
			Composer.focusBox("message", "end")
		end,
		onClick = function()
			if not state.recipient:isFocused() then
				Composer.focusBox("name")
			end
		end,
		onActivate = ensureChatFocus,
		freshEnter = function()
			return Composer.freshEnter()
		end,
		onBeforePicker = function()
			-- The picker's search takes the keyboard; nothing else may keep it.
			local e = chat.textEntry
			ensureChatFocus()
			state.chip:unfocus()
			state.recipient:unfocus()
			if e:isFocused() then
				e:unfocus()
			end
		end,
	})
	recipient:initialise()
	recipient:instantiate()
	recipient:setAnchorTop(false)
	recipient:setAnchorBottom(true)
	chat:addChild(recipient)

	-- While the chat is unfocused (faded) the row is covered by this catcher,
	-- which takes the click, opens the chat and gives the keyboard to the box
	-- that was clicked. Without it a click on the message box falls through to
	-- the world (the game's own entry is not editable until the chat is
	-- focused) and a click on the name box would focus it without the chat.
	local catcher = ISPanel:new(0, entry:getY(), 10, h)
	catcher.background = false
	catcher:initialise()
	catcher:instantiate()
	catcher:setAnchorTop(false)
	catcher:setAnchorBottom(true)
	catcher:setVisible(false)
	catcher.onMouseDown = function(self, x, y)
		local s2 = state
		if not s2 then
			return true
		end
		local cx = self:getX() + x
		ensureChatFocus()
		if s2.chip:getIsVisible() and cx >= s2.chip:getX() and cx < s2.chip:getX() + s2.chip:getWidth() then
			s2.chip:onMouseDown(cx - s2.chip:getX(), y)
		elseif
			s2.recipient:getIsVisible()
			and cx >= s2.recipient:getX()
			and cx < s2.recipient:getX() + s2.recipient:getWidth()
		then
			s2.recipient:onMouseDown(cx - s2.recipient:getX(), y)
		else
			Composer.focusBox("message", "end")
		end
		return true
	end
	chat:addChild(catcher)

	state = {
		chat = chat,
		chip = chip,
		recipient = recipient,
		catcher = catcher,
		catching = false,
		mode = mode or "segmented",
	}

	wrap(entry, "onPressUp", "up")
	wrap(entry, "onPressDown", "down")
	wrapEnter(entry)
	wrapOtherKey(entry)

	local prerender = chat.prerender
	chat.prerender = function(self)
		quietSlowMode(self)
		prerender(self)
		-- Once per rendered frame: reflow also runs for layout updates, and those
		-- must not count as frames the key was seen up in.
		Composer.sampleEnter()
		Composer.reflow()
		-- Word-wise keys in whichever box has the keyboard, once the focus has settled.
		local s = state
		if s then
			WordKeys.poll(
				s.chat.textEntry,
				s.recipient.entry,
				s.recipient:isPickerOpen() and s.recipient.picker.search or nil
			)
		end
	end
	local render = chat.render
	chat.render = function(self)
		render(self)
		Composer.renderStatus()
	end
	local update = chat.update
	chat.update = function(self, ...)
		if update then
			update(self, ...)
		end
		Composer.clickAway()
	end

	if not listening then
		listening = true
		-- No box may keep the keyboard while the chat is hidden or locked. Besides the
		-- moment of closing or locking (below), check on every tick, including the
		-- ones a server-save pause still runs.
		Events.OnTick.Add(Composer.guard)
		if Events.OnTickEvenPaused then
			Events.OnTickEvenPaused.Add(Composer.guard)
		end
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
					Composer.focusBox("name")
				end
			end
		end)
	end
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
	-- A layout without the box that had the keyboard hands it to the message.
	if ISChat.focused then
		local which = Composer.focusedBox()
		local boxes = boxList()
		local present = {}
		for _, box in ipairs(boxes) do
			present[box] = true
		end
		if which and not present[which] then
			Composer.focusBox("message")
		end
	end
end

-- The stream tabs say whether they are the stream box (a stream tab is on show).
-- Only the tabs layout looks at it.
function Composer.setChipHidden(hidden)
	if not state or state.chipHidden == hidden then
		return
	end
	state.chipHidden = hidden
	if state.mode ~= "tabs" then
		return
	end
	-- The row is laid out again at once, so no stream box lingers for a frame.
	Composer.reflow()
	if ISChat.focused and hidden and state.chip:isFocused() then
		Composer.focusBox("message")
	end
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
