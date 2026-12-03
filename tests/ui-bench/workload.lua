local large = SIZE == "large"
local population, authors, retained, terms = large and 256 or 16, large and 128 or 8, 200, large and 32 or 4
local B = BetterChat
local function measure(label, n, operation, check)
	-- Warm each path for at least one batch and 150 ms of main-thread CPU.
	local start = cpu()
	repeat
		for i = 1, n do
			operation(i)
		end
	until cpu() - start >= 150000000
	check()
	local t, w, b = cpu(), wall(), bytes()
	for i = 1, n do
		operation(i)
	end
	local allocated, elapsed, spent = bytes() - b, wall() - w, cpu() - t
	check()
	print(
		string.format(
			"RESULT %s %s %d %.3f %.3f %.0f",
			SIZE,
			label,
			n,
			spent / n / 1000,
			elapsed / n / 1000,
			allocated / n
		)
	)
end
local function ok() end
measure("empty", 1024, ok, ok)
assert(require("BetterChat/Bridge/Text").runtime() == "utf16")
local players, board = getOnlinePlayers(), {}
local function playerName(i)
	return string.format("Player %03d", i)
end
local function username(self)
	return self.name
end
for i = 1, population do
	players[i] = { name = playerName(i), getUsername = username }
	board[i] = playerName(i + population / 2)
end
board.size = players.size
board.get = players.get
Events.OnScoreboardUpdate.fire(board)
B.refreshRoster()
for i = 1, retained do
	B.observe({
		author = string.format("Author %03d", (i - 1) % authors + 1),
		message = "hello",
		at = NOW,
		rawType = "say",
	})
end
assert(#B.messages() == retained and #B.roster("") == population * 1.5 + authors)

-- The row re-adds its widgets to stay above the chat text, so find them by what they hold.
local chip, field
for _, child in ipairs(CHAT.children) do
	if child.sink then
		chip = child
	elseif child.entry and child.ghost == nil and child.picker == nil then
		field = child
	end
end
local entry = CHAT.textEntry
assert(chip and field and field.entry and BetterChatUI.attachedTo == CHAT)
-- Nothing may keep the keyboard in a chat nobody can see: Close and the lock release the
-- game's own message box when they act, and the tick guard does it for a hidden chat on
-- the ticks a paused game still runs. The draft stays.
do
	local function reset()
		CHAT.visible, ISChat.focused, entry.focusedFlag = true, true, true
	end
	entry.text = "draft kept"
	CHAT.closeButton.onclick(CHAT)
	assert(not entry.focusedFlag and entry.text == "draft kept", "Close left the message box focused")
	reset()
	CHAT.lockButton.onclick(CHAT)
	assert(not entry.focusedFlag and entry.text == "draft kept", "the lock left the message box focused")
	reset()
	CHAT.visible = false
	Events.OnTickEvenPaused.fire()
	assert(not entry.focusedFlag and entry.text == "draft kept", "a paused tick left the hidden chat's box focused")
	reset()
	Events.OnTickEvenPaused.fire()
	assert(entry.focusedFlag, "the guard took the keyboard from a visible, focused chat")
	entry.text = ""
end
-- The Enter latch counts rendered frames, not reflows: after a handoff, one sampled
-- release seen twice in one frame (a layout update and the prerender) is still one
-- frame, so the next repeat is refused. Up on two distinct frames releases it.
do
	local Composer = require("BetterChat/UI/Composer")
	local held = false
	Keyboard.isKeyDown = function()
		return held
	end
	assert(Composer.freshEnter() == true, "the press did not act")
	held = false
	Composer.reflow()
	Composer.sampleEnter()
	Composer.reflow()
	assert(Composer.freshEnter() == false, "one frame with Enter up (and a reflow) released the latch")
	Composer.sampleEnter()
	Composer.reflow()
	Composer.sampleEnter()
	Composer.reflow()
	assert(Composer.freshEnter() == true, "two frames with Enter up did not release the latch")
	held = true
	Composer.sampleEnter()
	Composer.reflow()
	Composer.sampleEnter()
	Composer.reflow()
	assert(Composer.freshEnter() == false, "a held Enter acted again")
	held = false
	Composer.sampleEnter()
	Composer.reflow()
	Composer.sampleEnter()
	Composer.reflow()
	Keyboard.isKeyDown = function()
		return false
	end
end
local function draft(stream, recipient, message)
	assert(B.setComposition({ stream = stream, recipient = recipient, message = message }))
end
local function frame()
	NOW = NOW + 16
	CHAT:prerender()
	CHAT:render()
	if chip.visible then
		chip:prerender()
	end
	if field.visible then
		field:prerender()
	end
end
draft("say", "", "hello")
measure("say-frame", 512, frame, function()
	assert(chip.visible and not field.visible)
end)
draft("whisper", "Player 001", string.rep("x", 165))
measure("whisper-frame", 512, frame, function()
	assert(field.visible and entry.text:len() == 165)
end)
-- The same frame again: tells a slow first measurement (the JVM still compiling the
-- interpreter for these paths) from a slow frame.
measure("whisper-frame-second", 512, frame, function()
	assert(field.visible and entry.text:len() == 165)
end)
-- The name box has the keyboard: the single-caret check, the arrow-key edge check and the
-- roster follow run in every frame, as does the suggestion's drawing.
entry.focusedFlag, field.entry.focusedFlag = false, true
draft("whisper", "Player 001", "hello")
measure("whisper-frame-name-focused", 512, frame, function()
	assert(field.visible and require("BetterChat/UI/Composer").focusedBox() == "name")
end)
field.entry.focusedFlag, entry.focusedFlag = false, true
-- A name too long for its box, shown cut with an ellipsis: the cut is cached.
draft("whisper", string.rep("Long Account Name ", 3), "hi")
measure("whisper-frame-long-name", 512, frame, function()
	assert(field.visible and field.cut)
end)
draft("whisper", "Player 001", string.rep("x", 165))
-- The scroll bar and both jump buttons shown: the chat's tick, the history
-- check, the key polling and the three widgets drawn.
local Scroll = require("BetterChat/UI/Scroll")
Scroll.configure("ends", true)
local scrollWidgets = {}
for _, child in pairs(CHAT.children) do
	if child.Type == "BCJumpButton" or child.Type == "BCScrollTrack" then
		scrollWidgets[#scrollWidgets + 1] = child
	end
end
assert(#scrollWidgets == 3)
local function frameWithScroll()
	frame()
	for i = 1, #scrollWidgets do
		if scrollWidgets[i].visible then
			scrollWidgets[i]:prerender()
		end
	end
end
measure("whisper-frame-scroll-widgets", 512, frameWithScroll, function()
	assert(scrollWidgets[3].visible and scrollWidgets[1].visible, "scroll widgets shown")
end)
Scroll.configure("off", false)
-- The stream-tabs strip on Everything: the chat's once-a-frame reflow (tab list, active tab, place,
-- shift of the text, fade) and the strip drawn.
local StreamTabs = require("BetterChat/UI/StreamTabs")
StreamTabs.configure(true, false, {})
local strip
for _, child in pairs(CHAT.children) do
	if child.Type == "BCStreamTabs" then
		strip = child
	end
end
assert(strip, "the strip exists")
local function frameWithStrip()
	frame()
	if strip.visible then
		strip:prerender()
	end
end
measure("whisper-frame-stream-tabs", 512, frameWithStrip, function()
	assert(strip.visible and StreamTabs.active() == "all", "the strip is shown on Everything")
end)
StreamTabs.configure(false, false, {})
local toast = require("BetterChat/UI/Toast")
local cards = {}
for i = 1, 3 do
	cards[i] = toast.show({ title = "Mention from Player 001", body = string.rep("long message ", 10), stream = "say" })
end
-- Hold the cards at a visible age; frame() still advances stream cache time.
measure("whisper-frame-3-toasts", 512, function()
	frame()
	for _, card in ipairs(cards) do
		card.born = NOW - 100
		card:prerender()
	end
end, function()
	assert(cards[3].bcAlpha == 1 and #cards[3].lines == 3)
end)
toast.clear()

local function typeMessage(i)
	entry.text = i % 2 == 1 and "hello" or "hello!"
	entry:onTextChange()
end
measure("message-key", 512, typeMessage, function()
	assert(B.composition().message == "hello!")
end)
-- Refresh the time-gated nearby snapshot once before steady-state keystrokes.
B.refreshRoster()
local function preview(label, a, b, best)
	measure(label, 64, function(i)
		field.entry.text = i % 2 == 1 and a or b
		field.entry:onTextChange()
	end, function()
		assert(field.ghost == best and B.composition().recipient == b, label)
	end)
end
preview("recipient-broad", "P", "Pl", "Player 001")
preview("recipient-narrow", "Player 00", "Player 001", nil)
preview("recipient-miss", "Q", "Qu", nil)
local rows
measure("roster-all", 32, function()
	rows = B.roster("", "recent")
end, function()
	assert(#rows == population * 1.5 + authors)
end)
local words = {}
for i = 1, terms do
	words[i] = "watchword" .. i
end
B.setMentionWords(words)
local body = string.rep("meeting at the west gate ", large and 16 or 4)
local text = body
local msg = {
	getText = function()
		return text
	end,
	getAuthor = function()
		return "Author 001"
	end,
	getChat = function()
		return nil
	end,
	isLocal = function()
		return false
	end,
	isServerAuthor = function()
		return false
	end,
	isServerAlert = function()
		return false
	end,
	isFromDiscord = function()
		return false
	end,
}
local tab = CHAT.chatText
for i = 1, (large and 51 or 20) do
	tab.chatTextLines[i] = "a survivor: " .. body .. " <LINE> "
end
local result
for _, hit in ipairs({ false, true }) do
	text = hit and body .. words[terms] or body
	measure(hit and "match-last" or "match-miss", 256, function()
		result = B.mentionsPlayer(text, "Local_Account", "Alice Brown")
	end, function()
		assert(result == hit)
	end)
	measure(hit and "message-hit" or "message-miss", 64, function()
		Events.OnAddMessage.fire(msg, 0)
	end, function()
		local messages = B.messages()
		assert(messages[#messages].mention == hit, "observation mention")
		assert((tab.chatTextLines[#tab.chatTextLines]:sub(1, 5) == "<RGB:") == hit, "decorated line")
		if hit then
			assert(tab.text:sub(-#text) == text, "paginated text")
		end
	end)
end
assert(require("BetterChat/UI/Theme").rgbTag({ r = 1, g = 0.5, b = 0 }) == "<RGB:1.00,0.50,0.00>")

-- Change source insertion order without changing membership or ranks.
for i = 1, population do
	local index = ((i - 1) * 13) % population + 1
	players[i].name = playerName(index)
	board[i] = playerName(index + population / 2)
end
NOW = NOW + 1000
Events.OnScoreboardUpdate.fire(board)
B.refreshRoster()
preview("recipient-permuted", "P", "Pl", "Player 001")

-- Check the rendered content once outside the timed loops.
local labels = {}
local function capture(_, label)
	labels[label] = true
end
CHAT.drawTextRight = capture
chip.drawText = capture
field.drawText = capture
draft("whisper", "Player 001", string.rep("x", 165))
frame()
-- The count is of what goes on the wire: 165 body characters, the 10-letter name,
-- one separator and two quotes for the space in "Player 001". The name itself is
-- plain: no quote marks are drawn around it.
assert(labels["178/200"], "character count draw call")
assert(labels["Whisper"], "stream label draw call")
assert(not labels['"'], "no quote marks around the name")

-- A preview only exposes one name. Check the full list that Tab and the
-- picker consume as well, after re-inserting the overlapping sources.
local candidates = B.candidates("Pl")
local ranked = B.roster("", "recent")
local playerCount = population + population / 2
assert(#candidates == playerCount and #ranked == playerCount + authors)
for i = 1, playerCount do
	local name = playerName(i)
	assert(candidates[i] == name and ranked[i].name == name, "player rank " .. i)
	assert((ranked[i].sources.nearby ~= nil) == (i <= population), name)
	assert((ranked[i].sources.scoreboard ~= nil) == (i > population / 2), name)
end
for i = 1, authors do
	assert(ranked[playerCount + i].name == string.format("Author %03d", i), "author rank " .. i)
end
