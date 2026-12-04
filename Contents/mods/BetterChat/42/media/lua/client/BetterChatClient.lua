require("Chat/ISChat")
require("BetterChat/Engine")
local Relay = require("BetterChat/Bridge/Game")
local B, C = BetterChat, BetterChatComposer
if B.installed then
	return
end
B.installed = true
local chat, syncing, line, pendingPrefix
local localCommand
-- Set while the segmented message box holds literal text that starts with "/"
-- (from a parsed line such as `/w "Bob" /all ...`); cleared once it is empty.
local literalBody = false
local historyDrafts = {}
local mode = "classic"
local connected = true
local lastNear, lastBoard = -60000, -60000
local streams = ISChat.allChatStreams
local sends = {
	say = processSayMessage,
	yell = processShoutMessage,
	whisper = proceedPM,
	faction = proceedFactionMessage,
	safehouse = processSafehouseMessage,
	general = processGeneralMessage,
	admin = processAdminChatMessage,
}

local function unavailable(s)
	local p = getPlayer()
	if not connected or not isClient() or not chat or not p or p:isDead() then
		return "disconnected"
	end
	if not s or not sends[s.name] then
		return "unknown-stream"
	end
	if not chat.chatText or chat.currentTabID ~= s.tabID then
		return "wrong-tab"
	end
	if not checkPlayerCanUseChat(s.command) then
		return "stream-unavailable"
	end
end

function B.streams()
	local rows = {}
	for i, s in ipairs(streams) do
		local reason = unavailable(s)
		rows[i] = { name = s.name, available = not reason, reason = reason }
	end
	return rows
end

local function policyFor(stream)
	local selected
	for _, s in ipairs(streams) do
		if s.name == stream then
			selected = s
		end
	end
	local reason = unavailable(selected)
	if reason then
		return { reason = reason }
	end
	local options, role = getServerOptions(), getPlayer():getRole()
	local bypass = role:hasCapability(Capability.IgnoreChatSlowMode)
	return {
		limit = options:getInteger("ChatMessageCharacterLimit"),
		emptyLines = role:hasCapability(Capability.EmptyLinesInChat),
		cooling = not bypass and chat.timerMessageSlowMode > getTimestampMs(),
		cooldown = not bypass and options:getInteger("ChatMessageSlowModeTime") * 1000,
	}
end

local function dispatch(stream, wire, policy)
	if policy.cooldown then
		chat.timerMessageSlowMode = getTimestampMs() + policy.cooldown
	end
	return sends[stream](wire)
end

B.bindSend(streams, policyFor, dispatch, getTimestampMs, function(d, body)
	Relay.sent(d, body, chat)
end)

function B.refreshRoster()
	if not connected or not isClient() or not getPlayer() then
		return
	end
	local now = getTimestampMs()
	if now - lastNear >= 1000 then
		lastNear = now
		local names, players = {}, getOnlinePlayers()
		if players then
			for i = 0, math.min(255, players:size() - 1) do
				local p = players:get(i)
				if p then
					names[p:getUsername()] = now
				end
			end
		end
		B.snapshot("nearby", names)
	end
	if now - lastBoard >= 30000 then
		lastBoard = now
		scoreboardUpdate()
	end
end

Events.OnScoreboardUpdate.Add(function(users)
	local names, now = {}, getTimestampMs()
	for i = 0, math.min(255, users:size() - 1) do
		names[users:get(i)] = now
	end
	B.snapshot("scoreboard", names)
end)

Events.OnAddMessage.Add(function(m, tab)
	if not chat or not m or chat:isMuted(m:getAuthor()) then
		return
	end
	local channel = m:getChat()
	local player = getPlayer()
	local record = {
		author = m:getAuthor(),
		message = m:getText(),
		at = getTimestampMs(),
		tab = tab,
		rawType = channel and tostring(channel:getType()),
		isLocal = m:isLocal(),
		serverAuthor = m:isServerAuthor(),
		serverAlert = m:isServerAlert(),
		fromDiscord = m:isFromDiscord(),
	}
	B.observe(record, player and player:getUsername(), player and player:getFullName())
	Relay.received(record)
end)

local function write(text, caret)
	line = text
	if ISChat.focused and chat and chat.textEntry:getInternalText() ~= text then
		syncing = true
		chat.textEntry:setText(text)
		chat.textEntry:setCursorPos(caret or #text)
		syncing = false
	end
end

local function fallback()
	local s = chat and chat.chatText and ISChat.defaultTabStream[chat.chatText.tabID + 1]
	return s and s.name or "unknown"
end

local function render(d)
	return mode == "segmented" and not d.recipientSplits and d.message or C.render(d, streams)
end

local function parseLine(text, implicit)
	local parsed = C.parse(text, streams, implicit)
	if parsed.stream == "whisper" and not parsed.editing then
		local raw = text:match("^/[^ ]+ (.*)$") or text
		if raw:sub(1, 1) ~= '"' then
			C.resolveUnquoted(parsed, raw, B.roster(parsed.recipient), B.composition().recipientSplits)
		end
	end
	return parsed
end

local function showSegmented(d, command, focus)
	localCommand = command ~= nil
	B.resetCycle()
	pendingPrefix = nil
	write(command or render(d))
	syncing = true
	B.setComposition(d, focus)
	syncing = false
end

local function readSegmented(text, history)
	local d = B.composition()
	local command, focus
	-- A typed slash command never reaches the message (it is held as a local
	-- command until parsed), so a message that starts with "/" is literal
	-- text from a parsed line, e.g. `/w "Bob" /all ...`. Until the box is
	-- emptied, no edit of it (deleting and retyping the slash included) is
	-- re-read as a command that changes where it goes.
	if text == "" or d.message == "" then
		literalBody = false
	elseif not history and not localCommand and not d.recipientSplits and d.message:sub(1, 1) == "/" then
		literalBody = true
	end
	local literal = literalBody and not history and not localCommand and not d.recipientSplits
	if not literal and (text:sub(1, 1) == "/" or (history and text ~= "")) then
		local parsed = parseLine(text, fallback())
		if parsed.stream == "command" or (not history and not text:find(" ", 1, true)) then
			-- The command replaces the whole line, including a whisper whose
			-- recipient was still to be chosen.
			command = text
			d.message = ""
			d.recipientSplits = nil
		else
			d = parsed
			literalBody = d.message:sub(1, 1) == "/"
			if not history and d.stream == "whisper" and d.editing then
				focus = "recipient"
			end
		end
	elseif d.recipientSplits then
		d = parseLine(text, "whisper")
	else
		d.message = text
	end
	showSegmented(d, command, focus)
end

local function read()
	if syncing or not chat or not ISChat.focused then
		return
	end
	local text = chat.textEntry:getInternalText()
	if text == line then
		return
	end
	if mode == "segmented" then
		readSegmented(text, false)
		return
	end
	local prefix, rest = text:match("^(/[^ ]+ )(.*)$")
	local newCommand = prefix and rest:match("^%s*(/.*)$")
	if
		newCommand
		and not localCommand
		and line
		and line:sub(1, #prefix) == prefix
		and not line:sub(#prefix + 1):find("%S")
	then
		write(newCommand)
		text = newCommand
	end
	local implicit = fallback()
	if line and line ~= "" and line:sub(1, 1) ~= "/" then
		implicit = B.composition().stream
	end
	line = text
	B.resetCycle()
	pendingPrefix = nil
	local parsed = parseLine(text, implicit)
	localCommand = parsed.stream == "command"
	if localCommand then
		parsed = { stream = B.composition().stream, recipient = "", message = "" }
	end
	syncing = true
	B.setComposition(parsed)
	syncing = false
	if parsed.stream == "whisper" and not parsed.editing and parsed.recipient ~= "" then
		local command, raw = text:match("^(/[^ ]+ )(.*)$")
		if command and raw:sub(1, 1) ~= '"' and not parsed.recipient:find('"', 1, true) then
			local caret = chat.textEntry:getCursorPos()
			write(command .. C.quote(parsed.recipient) .. " " .. parsed.message, caret + 2)
		end
	end
end

B.subscribe(function(d)
	if not syncing and not (mode == "segmented" and localCommand) then
		localCommand = false
		pendingPrefix = nil
		write(render(d))
	end
end)

function B.setInputMode(nextMode)
	if nextMode ~= "classic" and nextMode ~= "segmented" then
		return false
	end
	if mode ~= nextMode then
		if chat then
			read()
		end
		if B.composition().recipientSplits then
			return false, "ambiguous-recipient"
		end
		if localCommand then
			return false
		end
		mode = nextMode
		historyDrafts = {}
		pendingPrefix = nil
		B.resetCycle()
		write(render(B.composition()))
	end
	return true
end

-- Tab moves to the next stream (or name completion), Shift+Tab to the previous.
local function switch(backwards)
	if not chat or not ISChat.focused then
		return
	end
	read()
	if localCommand then
		return
	end
	local d = B.composition()
	if d.recipientSplits then
		return
	end
	local fragment = pendingPrefix
	if mode == "classic" and d.stream == "whisper" and not fragment then
		local parsed = C.parse(line or "", streams, fallback())
		fragment = parsed.editing and parsed.recipient
		if d.message == "" and d.recipient ~= "" and not fragment and line ~= C.render(d, streams) then
			fragment = d.recipient
		end
	end
	if mode == "classic" and d.stream == "whisper" and not fragment then
		local left = (line or ""):sub(1, chat.textEntry:getCursorPos())
		local partial = C.parse(left, streams, fallback())
		if partial.stream == "whisper" and partial.editing then
			fragment = d.recipient
		end
	end
	if mode == "classic" and d.stream == "whisper" and fragment and fragment ~= "" then
		local name = B.cycle(fragment, backwards and -1 or 1)
		if name then
			B.setComposition({ stream = "whisper", recipient = name, message = d.message })
			write(render(B.composition()))
			pendingPrefix = fragment
		end
		return
	end
	-- The stream tabs may put the streams in the strip's order (B.cycleRing, set by the UI).
	local ring = B.cycleRing and B.cycleRing(streams, "name") or streams
	local start = 0
	for i, s in ipairs(ring) do
		if s.name == d.stream then
			start = i
		end
	end
	local dir = backwards and -1 or 1
	for offset = 1, #ring do
		-- Kahlua's % keeps the sign of its left side, so wrap negatives by hand.
		local s = ring[((start - 1 + dir * offset) % #ring + #ring) % #ring + 1]
		-- The stream tabs may limit where Tab lands (B.cycles, set by the UI).
		if not unavailable(s) and (not B.cycles or B.cycles(s.name)) then
			d.stream = s.name
			if s.name == "whisper" then
				B.prefillRecipient(d)
			end
			B.setComposition(d)
			write(render(d))
			return
		end
	end
end

local function rejectionHalo(reason)
	local player = getPlayer()
	if player then
		player:setHaloNote("BetterChat: " .. ((B.reasonText and B.reasonText(reason)) or reason))
	end
end

local function enter()
	if not chat or not ISChat.focused then
		return
	end
	read()
	if mode == "segmented" and localCommand and C.parse(line, streams, fallback()).stream ~= "command" then
		readSegmented(line .. " ", false)
		return
	end
	local d = B.composition()
	-- Only an explicit local slash command goes through the stock command handler.
	if localCommand then
		local raw = chat.textEntry:getText()
		if raw ~= line or C.parse(raw:gsub("[\r\n]", " "), streams, fallback()).stream ~= "command" then
			B.lastResult = "invalid-command"
			rejectionHalo(B.lastResult)
			return
		end
		ISChat.onCommandEntered(chat.textEntry)
		if not ISChat.focused then
			localCommand = false
			if mode == "segmented" then
				write(render(B.composition()))
			else
				line = nil
				B.setComposition({ stream = fallback(), recipient = "", message = "" })
			end
		end
		return
	end
	if not d.message:find("%S") then
		B.lastResult = "empty-message"
		chat:unfocus()
		return
	end
	-- The stream tabs may hold an Enter that came with the key that changed the destination.
	if B.destinationUnseen and B.destinationUnseen() then
		return
	end
	local original = mode == "classic" and line:sub(1, 1) == "/" and line or C.render(d, streams)
	-- The setting picks what Enter does after a send; Shift does the other.
	local keepOpen = (B.keepOpen ~= nil and B.keepOpen() or false)
		~= (Keyboard.isKeyDown(Keyboard.KEY_LSHIFT) or Keyboard.isKeyDown(Keyboard.KEY_RSHIFT))
	local ok, reason = B.send()
	if ok then
		chat:logChatCommand(original)
		-- Only a send the game accepted may close the chat; a refused one
		-- (slow mode, unavailable stream, ambiguous recipient) never does.
		if not keepOpen then
			chat:unfocus()
			doKeyPress(false)
			chat.timerTextEntry = 20
		end
	elseif reason == "wrong-tab" then
		for _, stream in ipairs(streams) do
			if stream.name == d.stream then
				showWrongChatTabMessage(
					chat.currentTabID - 1,
					stream.tabID - 1,
					(mode == "classic" and (line or ""):match("^(/[^ ]+ )")) or stream.shortCommand or stream.command
				)
			end
		end
	elseif reason == "slow-mode" then
		-- The game's countdown (window title and red border), unless the
		-- composer shows its own beside the message.
		if not (B.ownsSlowMode and B.ownsSlowMode()) then
			chat.showSlowModeFeedback = true
		end
	else
		rejectionHalo(reason)
	end
	B.lastResult = reason
end

-- Core sends Tab to the active entry before broadcasting SwitchChatStream.
Events.SwitchChatStream.Remove(ISChat.onSwitchStream)
ISChat.onSwitchStream = function() end

local function historyKey(previous, down)
	return function(entry)
		if mode ~= "segmented" or not ISChat.focused then
			return previous(entry)
		end
		read()
		local tab = chat.chatText
		local saved = historyDrafts[tab.tabID]
		if tab.logIndex == 0 or not saved then
			saved = { draft = B.composition(), command = localCommand and line or nil }
		end
		syncing = true
		previous(entry)
		syncing = false
		local selected = tab.log[tab.logIndex]
		local text = entry:getInternalText()
		if selected and text == selected then
			historyDrafts[tab.tabID] = saved
			readSegmented(text, true)
		elseif down and tab.logIndex == 0 and text == "" then
			historyDrafts[tab.tabID] = nil
			showSegmented(saved.draft, saved.command)
		end
	end
end

local function install()
	local window = ISChat.instance
	if not window or not window.textEntry or chat == window then
		return
	end
	chat = window
	historyDrafts = {}
	if window.betterChatInstalled then
		return
	end
	window.betterChatInstalled = true
	local entry = chat.textEntry
	local focus, unfocus = chat.focus, chat.unfocus
	local otherKey = entry.onOtherKey
	entry.onOtherKey = function(self, key)
		if key == Keyboard.KEY_TAB then
			switch(Keyboard.isKeyDown(Keyboard.KEY_LSHIFT) or Keyboard.isKeyDown(Keyboard.KEY_RSHIFT))
		else
			otherKey(self, key)
		end
	end
	entry.onPressUp = historyKey(entry.onPressUp, false)
	entry.onPressDown = historyKey(entry.onPressDown, true)
	entry.onTextChange = read
	entry.onCommandEntered = enter
	chat.focus = function(self)
		syncing = true
		focus(self)
		syncing = false
		if not line and mode == "classic" and entry:getInternalText() ~= "" then
			read()
		elseif not line and fallback() ~= "unknown" then
			B.setComposition({ stream = fallback(), recipient = "", message = "" })
		end
		write(line or render(B.composition()))
	end
	chat.unfocus = function(self)
		read()
		syncing = true
		unfocus(self)
		syncing = false
	end
	if ISChat.focused then
		read()
	end
end

Events.OnGameStart.Add(install)
Events.OnChatWindowInit.Add(install)
Events.OnDisconnect.Add(function()
	connected = false
	Relay.disconnect()
	chat = nil
	historyDrafts = {}
	B.resetSession()
	line, pendingPrefix, localCommand, literalBody = nil, nil, false, false
	lastNear, lastBoard = -60000, -60000
end)
Events.OnGameStart.Add(function()
	connected = true
	Relay.start()
end)
install()
