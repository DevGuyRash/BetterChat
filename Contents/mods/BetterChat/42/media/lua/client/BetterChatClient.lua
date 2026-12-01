require("Chat/ISChat")
require("BetterChat/Engine")
local B, C = BetterChat, BetterChatComposer
if B.installed then
	return
end
B.installed = true
local chat, syncing, line, pendingPrefix
local localCommand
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
	if not checkPlayerCanUseChat(s.command) then
		return "stream-unavailable"
	end
	if not chat.chatText or chat.chatText.tabID + 1 ~= s.tabID then
		return "wrong-tab"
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

B.bindSend(streams, policyFor, dispatch, getTimestampMs)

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
	B.observe({
		author = m:getAuthor(),
		message = m:getText(),
		at = getTimestampMs(),
		tab = tab,
		rawType = channel and tostring(channel:getType()),
		isLocal = m:isLocal(),
		serverAuthor = m:isServerAuthor(),
		serverAlert = m:isServerAlert(),
		fromDiscord = m:isFromDiscord(),
	}, player and player:getUsername(), player and player:getFullName())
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
	local s = chat.chatText and ISChat.defaultTabStream[chat.chatText.tabID + 1]
	return s and s.name or "unknown"
end

local function read()
	if syncing or not ISChat.focused then
		return
	end
	local text = chat.textEntry:getInternalText()
	if text == line then
		return
	end
	local implicit = fallback()
	if line and line ~= "" and line:sub(1, 1) ~= "/" then
		implicit = B.composition().stream
	end
	line = text
	B.resetCycle()
	pendingPrefix = nil
	local parsed = C.parse(text, streams, implicit)
	localCommand = parsed.stream == "command"
	if localCommand then parsed = {stream=B.composition().stream,recipient="",message=""} end
	syncing = true
	B.setComposition(parsed)
	syncing = false
	if parsed.stream == "whisper" and not parsed.editing and parsed.recipient ~= "" then
		local prefix, raw = text:match("^(/[^ ]+ )(.*)$")
		if prefix and raw:sub(1, 1) ~= '"' and not parsed.recipient:find('"', 1, true) then
			local caret = chat.textEntry:getCursorPos()
			write(prefix .. C.quote(parsed.recipient) .. " " .. parsed.message, caret + 2)
		end
	end
end

B.subscribe(function(d)
	if not syncing then
		localCommand = false
		pendingPrefix = nil
		write(C.render(d, streams))
	end
end)

local function switch()
	if not chat or not ISChat.focused then
		return
	end
	read()
	local d = B.composition()
	local parsed = C.parse(line or "", streams, fallback())
	local fragment = parsed.editing and parsed.recipient or nil
	if d.stream == "whisper" and not fragment and not pendingPrefix then
		local left = (line or ""):sub(1, chat.textEntry:getCursorPos())
		local partial = C.parse(left, streams, fallback())
		if partial.stream == "whisper" and partial.editing then
			fragment = partial.recipient
		end
	end
	if d.stream == "whisper" and (pendingPrefix or (fragment and fragment ~= "")) then
		local prefix = pendingPrefix or fragment
		local name = B.cycle(prefix)
		if name then
			B.setComposition({ stream = "whisper", recipient = name, message = d.message })
			write(C.render(B.composition(), streams))
			pendingPrefix = prefix
		end
		return
	end
	local start = 0
	for i, s in ipairs(streams) do
		if s.name == d.stream then
			start = i
		end
	end
	for offset = 1, #streams do
		local s = streams[(start + offset - 1) % #streams + 1]
		if not unavailable(s) then
			d.stream = s.name
			B.setComposition(d)
			write(C.render(d, streams))
			return
		end
	end
end

local function enter()
	read()
	local d = B.composition()
	-- Only an explicit local slash command goes through the stock command handler.
	if localCommand then
		if not ISChat.focused or C.parse(chat.textEntry:getInternalText(), streams, fallback()).stream ~= "command" then
			return
		end
		ISChat.onCommandEntered(chat.textEntry)
		if not ISChat.focused then
			line, localCommand = nil, false
			B.setComposition({ stream = fallback(), recipient = "", message = "" })
		end
		return
	end
	local original = line
	local ok, reason = B.send()
	if ok then
		chat:logChatCommand(original)
		chat:unfocus()
		doKeyPress(false)
		chat.timerTextEntry = 20
	elseif reason == "slow-mode" then
		chat.showSlowModeFeedback = true
	end
	B.lastResult = reason
end

local vanillaAdd = ISChat.addLineInChat
ISChat.addLineInChat = function(message, tabID)
	vanillaAdd(message, tabID)
	for _, tab in ipairs(ISChat.instance.tabs) do
		if tab.tabID == tabID and #tab.chatMessages > ISChat.maxLine + 1 then
			if #tab.chatMessages == ISChat.maxLine + 2 then
				table.remove(tab.chatMessages, 1)
				break
			end
			local retained = {}
			for i = #tab.chatMessages - ISChat.maxLine, #tab.chatMessages do
				retained[#retained + 1] = tab.chatMessages[i]
			end
			tab.chatMessages = retained
			break
		end
	end
end
local originalSwitch = ISChat.onSwitchStream
ISChat.onSwitchStream = switch

local function install()
	local window = ISChat.instance
	if not window or not window.textEntry or chat == window then
		return
	end
	chat = window
	local entry = chat.textEntry
	local focus, unfocus = chat.focus, chat.unfocus
	entry.onTextChange = read
	entry.onCommandEntered = enter
	chat.focus = function(self)
		syncing = true
		focus(self)
		syncing = false
		if not line and fallback() ~= "unknown" then
			B.setComposition({ stream = fallback(), recipient = "", message = "" })
		end
		write(line or C.render(B.composition(), streams))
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

if ISChat.instance then
	Events.OnAddMessage.Remove(vanillaAdd)
	Events.OnAddMessage.Add(ISChat.addLineInChat)
	Events.SwitchChatStream.Remove(originalSwitch)
	Events.SwitchChatStream.Remove(switch)
	Events.SwitchChatStream.Add(switch)
end
Events.OnGameStart.Add(install)
Events.OnChatWindowInit.Add(install)
Events.OnDisconnect.Add(function()
	connected = false
	chat = nil
	B.resetSession()
	line, pendingPrefix = nil, nil
	lastNear, lastBoard = -60000, -60000
end)
Events.OnGameStart.Add(function()
	connected = true
end)
install()
