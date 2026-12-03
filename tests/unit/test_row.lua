-- Exercise both install orders through the callbacks vanilla captures.
local function event()
	local handlers = {}
	return {
		Add = function(f)
			handlers[f] = true
		end,
		Remove = function(f)
			handlers[f] = nil
		end,
		fire = function(...)
			for f in pairs(handlers) do
				f(...)
			end
		end,
	}
end
local streams = {
	{ name = "say", command = "/say ", shortCommand = "/s ", tabID = 1 },
	{ name = "yell", command = "/yell ", shortCommand = "/y ", tabID = 1 },
	{ name = "whisper", command = "/whisper ", shortCommand = "/w ", tabID = 1 },
}
table.insert(streams, { name = "admin", command = "/admin ", shortCommand = "/a ", tabID = 2 })
table.insert(streams, { name = "general", command = "/all ", tabID = 1 })
table.insert(streams, { name = "faction", command = "/faction ", shortCommand = "/f ", tabID = 1 })
local function exercise(existing)
	Events = {}
	for _, k in ipairs({
		"OnGameStart",
		"OnDisconnect",
		"OnScoreboardUpdate",
		"OnAddMessage",
		"SwitchChatStream",
		"OnChatWindowInit",
	}) do
		Events[k] = event()
	end
	BetterChat = nil
	package.loaded["BetterChat/Engine"] = nil
	package.loaded["BetterChatClient"] = nil
	package.loaded["Chat/ISChat"] = true
	local wire, calls, now = nil, 0, 100000
	local acceptedRecipient = "A[ Smith"
	local notice, wrongTab, activeEntry, rejectPM, said, stockCommand
	showWrongChatTabMessage = function(a, b, c)
		wrongTab = { a, b, c }
	end
	local player = {
		isDead = function()
			return false
		end,
		setHaloNote = function(_, message)
			notice = message
		end,
		getUsername = function()
			return "Local_Account"
		end,
		getFullName = function()
			return "Alice Brown"
		end,
		getRole = function()
			return {
				hasCapability = function()
					return false
				end,
			}
		end,
	}
	getPlayer = function()
		return player
	end
	isClient = function()
		return true
	end
	Capability = {}
	-- Keyboard.isKeyDown reads the real key state; the global isKeyDown reads
	-- false while a text box has focus, so nothing here may use it.
	Keyboard = {
		KEY_TAB = 15,
		KEY_LSHIFT = 42,
		KEY_RSHIFT = 54,
		isKeyDown = function(key)
			return SHIFT == true and (key == 42 or key == 54)
		end,
	}
	isKeyDown = function()
		error("the global isKeyDown is blind while a text box is focused")
	end
	getTimestampMs = function()
		return now
	end
	getServerOptions = function()
		return {
			getInteger = function(_, k)
				if k == "ChatMessageCharacterLimit" then
					return 64
				end
				return 3
			end,
		}
	end
	checkPlayerCanUseChat = function(command)
		return command ~= "/yell " and command ~= "/admin "
	end
	scoreboardUpdate = function() end
	doKeyPress = function() end
	getOnlinePlayers = function()
		return {
			size = function()
				return 2
			end,
			get = function(_, i)
				return {
					getUsername = function()
						return ({ "A[ Smith", "A[ Stone" })[i + 1]
					end,
				}
			end,
		}
	end
	proceedPM = function(text)
		wire = text
		calls = calls + 1
		if text == "Bob still private" then
			return "Bob"
		end
		return rejectPM and "" or acceptedRecipient
	end
	processSayMessage = function(body)
		said = body
	end
	processAdminChatMessage = function()
		error("wrong tab")
	end
	processShoutMessage = function()
		error("unavailable")
	end
	local faction
	proceedFactionMessage = function(body)
		faction = body
	end
	processGeneralMessage = function()
		error("unexpected public send")
	end
	local vanillaRows = 0
	local function addVanillaLine()
		vanillaRows = vanillaRows + 1
	end
	ISChat = {
		addLineInChat = addVanillaLine,
		onCommandEntered = function(e)
			stockCommand = e:getInternalText()
			ISChat.instance:unfocus()
		end,
		allChatStreams = streams,
		defaultTabStream = { streams[1] },
		onSwitchStream = function()
			error("vanilla Tab")
		end,
	}
	-- Build 42 ISChat:onPressUp/Down read the current tab's newest-first log.
	local function historyStep(delta)
		return function(e)
			local tab = ISChat.instance.chatText
			tab.logIndex = math.min(#tab.log, math.max(0, tab.logIndex + delta))
			if tab.log[tab.logIndex] or delta < 0 then
				e:setText(tab.log[tab.logIndex] or "")
			end
		end
	end
	local text, caret = "", nil
	local entry = {
		onPressUp = historyStep(1),
		onPressDown = historyStep(-1),
		getText = function()
			return text
		end,
		getInternalText = function()
			return text
		end,
		setCursorPos = function() end,
		getCursorPos = function()
			return caret or #text
		end,
		onOtherKey = function(_, key)
			assert(key ~= Keyboard.KEY_TAB, "vanilla Tab callback")
		end,
		setText = function(_, value)
			text = value
		end,
	}
	-- Programmatic focus replaces the active box without clearing the previous box's flag.
	entry.isFocused = function()
		return ISChat.focused
	end
	local function pressTab()
		activeEntry:onOtherKey(Keyboard.KEY_TAB)
		Events.SwitchChatStream.fire()
	end
	local function typeText(value)
		entry:setText(value)
		entry:onTextChange()
	end
	local function typeKeys(value)
		for i = 1, #value do
			typeText(text .. value:sub(i, i))
		end
	end
	local function create()
		ISChat.instance = {
			textEntry = entry,
			currentTabID = 1,
			chatText = { tabID = 0, logIndex = 0, log = {}, lastChatCommand = "/s " },
			timerMessageSlowMode = 0,
			focus = function(self)
				activeEntry = entry
				ISChat.focused = true
				entry:setText(self.chatText.lastChatCommand)
			end,
			unfocus = function()
				entry:setText("")
				ISChat.focused = false
				activeEntry = nil
			end,
			logChatCommand = function(self, command)
				table.insert(self.chatText.log, 1, command)
				self.chatText.logIndex = 0
			end,
		}
		Events.SwitchChatStream.Add(ISChat.onSwitchStream)
		Events.OnAddMessage.Add(ISChat.addLineInChat)
	end
	if existing then
		create()
	end
	require("BetterChatClient")
	if not existing then
		create()
		Events.OnGameStart.fire()
	end
	package.loaded.BetterChatClient = nil
	require("BetterChatClient")
	local c = ISChat.instance
	if not existing then
		c.chatText.lastChatCommand = '/w "A[ Smith" '
		c:focus()
		assert(BetterChat.composition().recipient == "A[ Smith")
		BetterChat.setComposition({ stream = "say", recipient = "", message = "" })
	end
	c:focus()
	entry:setText("/y quiet")
	assert(BetterChat.composition().stream == "say")
	entry:setText("/s ")
	typeKeys("/w A[")
	pressTab()
	assert(text == '/w "A[ Smith" ', text)
	pressTab()
	assert(text == '/w "A[ Stone" ', text)
	pressTab()
	typeText(text .. "hello")
	c:unfocus()
	c:focus()
	assert(text == '/w "A[ Smith" hello', text)
	entry:onCommandEntered()
	assert(wire == '"A[ Smith" hello' and calls == 1)
	assert(BetterChat.history("whisper")[1].recipient == "A[ Smith")
	c:focus()
	typeText("/s draft")
	pressTab()
	assert(BetterChat.composition().message == "draft")
	assert(BetterChat.composition().stream == "whisper")
	typeText('/w "A[ Smith" again')
	entry:onCommandEntered()
	assert(calls == 1 and BetterChat.lastResult == "slow-mode")
	typeText('/w "A[ Smith" ')
	entry:onCommandEntered()
	assert(not ISChat.focused and calls == 1)
	now = 104000
	c:focus()
	typeText('/w "A[ Smith" again')
	assert(BetterChat.canSend())
	typeText("/y nope")
	entry:onCommandEntered()
	assert(BetterChat.lastResult == "stream-unavailable" and text == "/y nope")
	assert(notice == "BetterChat: stream-unavailable")
	local B = BetterChat
	B.setComposition({ stream = "say", recipient = "", message = "" })
	typeKeys("  /help")
	pressTab()
	assert(text == "/help" and not B.canSend() and not said)
	typeKeys(" /example")
	assert(not B.setInputMode("segmented"))
	entry:onCommandEntered()
	assert(stockCommand == "/help /example" and not said)
	c:focus()
	typeText("/a hi")
	entry:onCommandEntered()
	assert(wrongTab[1] == 0 and wrongTab[2] == 1 and wrongTab[3] == "/a " and text == "/a hi")
	typeText("")
	entry:onCommandEntered()
	assert(not ISChat.focused and not said)
	c:focus()
	typeText("/w ")
	typeKeys("A[ S")
	pressTab()
	assert(text == '/w "A[ Smith" ')
	typeText("/w ")
	typeKeys("A[ Smith hello")
	assert(text == "/w A[ Smith hello" and not B.canSend())
	assert(B.chooseRecipient("A[ Smith hello", "A[ Smith"))
	assert(text == '/w "A[ Smith" hello' and B.composition().recipient == "A[ Smith")
	local ok, reason = B.setComposition({ stream = "command", recipient = "", message = "/bad" })
	assert(not ok and reason == "unknown-stream" and B.dispatch == nil)
	assert(B.composition().stream == "whisper" and B.composition().recipient == "A[ Smith")
	assert(B.composition().message == "hello" and not said)
	assert(B.setInputMode("segmented") and text == "hello")
	typeText("")
	typeKeys("private")
	assert(B.composition().stream == "whisper" and B.composition().recipient == "A[ Smith")
	local recipientTabs = 0
	activeEntry = {
		onOtherKey = function(_, key)
			assert(key == Keyboard.KEY_TAB)
			recipientTabs = recipientTabs + 1
		end,
	}
	assert(entry:isFocused())
	pressTab()
	assert(recipientTabs == 1)
	assert(B.composition().stream == "whisper" and text == "private")
	activeEntry = entry
	rejectPM = true
	entry:onCommandEntered()
	assert(notice == "BetterChat: parser-rejected" and text == "private" and not said)
	local h = B.history("whisper")
	assert(h[1].at == 100000 and h[2].at == 104000 and h[2].outcome == "parser-rejected")
	B.setComposition({ stream = "say", recipient = "", message = "" })
	local focus, hints = nil, 0
	local unsubscribe = B.subscribe(function(d, field)
		if field then
			assert(d.stream == "whisper")
			focus, hints = field, hints + 1
		end
	end)
	typeKeys("/w ")
	assert(focus == "recipient")
	typeKeys("/whisper ")
	assert(hints == 2)
	assert(text == "" and B.composition().stream == "whisper")
	typeText("/w Bob pasted")
	assert(text == "pasted" and B.composition().message == "pasted" and B.composition().recipient == "Bob")
	now = 108000
	rejectPM = false
	typeText('/w "A[ Smith" private')
	entry:onCommandEntered()
	assert(wire == '"A[ Smith" private' and calls == 3)
	c:focus()
	B.setComposition({ stream = "say", recipient = "", message = "" })
	entry:onPressUp()
	assert(B.composition().stream == "whisper" and B.composition().recipient == "A[ Smith" and text == "private")
	now = 112000
	entry:onCommandEntered()
	assert(wire == '"A[ Smith" private' and calls == 4 and not said)
	c:focus()
	B.setComposition({ stream = "general", recipient = "", message = "" })
	typeKeys("/f meet at base")
	assert(B.composition().stream == "faction" and text == "meet at base")
	now = 116000
	entry:onCommandEntered()
	assert(faction == "meet at base")
	c:focus()
	-- The stock cursor steps back from the newest faction message to the older whisper.
	entry:onPressUp()
	entry:onPressUp()
	assert(text == "private" and B.composition().recipient == "A[ Smith")
	entry:onPressDown()
	assert(B.composition().stream == "faction" and B.composition().recipient == "" and text == "meet at base")
	entry:onPressDown()
	assert(text == "" and not B.canSend())
	-- Leave the newest public entry and resume the private destination, even with an empty body.
	c:logChatCommand("/all hi")
	B.setComposition({ stream = "whisper", recipient = "Bob", message = "" })
	entry:onPressUp()
	assert(text == "hi" and B.composition().stream == "general")
	entry:onPressDown()
	assert(text == "" and B.composition().stream == "whisper" and B.composition().recipient == "Bob")
	typeKeys("still private")
	entry:onPressUp()
	entry:onPressUp()
	entry:onPressDown()
	entry:onPressDown()
	entry:onPressDown()
	assert(text == "still private" and B.composition().message == text and B.composition().recipient == "Bob")
	now = 120000
	entry:onCommandEntered()
	assert(B.lastResult == "handed-to-game" and wire == "Bob still private")
	c:focus()

	-- The chip and whisperTo update the destination, then whisperTo focuses the chat window.
	typeText("/kick Bob")
	B.setComposition({ stream = "general", recipient = "", message = "" })
	assert(text == "/kick Bob" and not B.canSend())
	B.setComposition({ stream = "whisper", recipient = "Bob", message = "" })
	c:focus()
	assert(text == "/kick Bob" and B.composition().recipient == "Bob")
	entry:onPressUp()
	assert(text == "still private")
	entry:onPressDown()
	assert(text == "/kick Bob" and not B.canSend() and not B.setInputMode("classic"))
	now = 124000
	entry:onCommandEntered()
	assert(stockCommand == "/kick Bob" and not ISChat.focused and wire == "Bob still private" and not said)
	c:focus()
	assert(text == "" and B.composition().stream == "whisper" and B.composition().recipient == "Bob")

	-- Vanilla flattens newlines before matching stream prefixes. Retain and explain this ambiguous paste.
	B.reasonText = function(code)
		assert(code == "invalid-command")
		return "Edit the command"
	end
	typeText("/f\nprivate")
	entry:onCommandEntered()
	assert(B.lastResult == "invalid-command" and notice == "BetterChat: Edit the command")
	assert(ISChat.focused and text == "/f\nprivate" and stockCommand == "/kick Bob" and faction == "meet at base")
	B.reasonText = nil
	for _, cmd in ipairs({ "/kick Bob", "/help", "/me waves" }) do
		typeText(cmd)
		assert(not B.canSend() and not B.setInputMode("classic"))
		entry:onCommandEntered()
		assert(stockCommand == cmd and not said)
		c:focus()
	end
	-- An existing vanilla log can contain bare text and local commands.
	c:logChatCommand("/kick Bob")
	c:logChatCommand("old say")
	B.setComposition({ stream = "whisper", recipient = "Other", message = "old say" })
	entry:onPressUp()
	assert(B.composition().stream == "say" and text == "old say")
	entry:onPressUp()
	assert(text == "/kick Bob" and not B.canSend())
	entry:onPressDown()
	assert(text == "old say" and B.composition().stream == "say")
	typeText("/y unavailable")
	entry:onCommandEntered()
	assert(B.lastResult == "stream-unavailable" and text == "unavailable" and B.composition().stream == "yell")
	assert(not said and hints == 2)
	unsubscribe()
	B.snapshot("scoreboard", { Bob = 1, ["Bob meet"] = 2 })
	local ambiguousLine = "/w Bob meet outside"
	local beforePaste = calls
	typeText(ambiguousLine)
	entry:onCommandEntered()
	assert(B.lastResult == "ambiguous-recipient" and calls == beforePaste and not said)
	assert(text == ambiguousLine and table.concat(B.composition().recipientSplits, "|") == "Bob|Bob meet")
	typeKeys("!")
	assert(not B.canSend() and text == ambiguousLine .. "!")
	assert(B.chooseRecipient("Bob meet outside!", "Bob") and text == "meet outside!")
	now, acceptedRecipient = now + 4000, "Bob"
	entry:onCommandEntered()
	assert(B.lastResult == "handed-to-game" and wire == "Bob meet outside!" and calls == beforePaste + 1)
	c:focus()
	B.setComposition({ stream = "general", recipient = "", message = "public draft" })
	c:logChatCommand(ambiguousLine)
	entry:onPressUp()
	entry:onCommandEntered()
	assert(text == ambiguousLine and B.lastResult == "ambiguous-recipient" and calls == beforePaste + 1)
	assert(B.composition().stream == "whisper" and B.composition().recipient == "" and not said)
	entry:onPressDown()
	assert(text == "public draft" and B.composition().stream == "general")
	entry:onPressUp()
	typeText('/w "Bob meet" outside')
	assert(text == "outside" and B.composition().recipient == "Bob meet")
	now, acceptedRecipient = now + 4000, "Bob meet"
	entry:onCommandEntered()
	assert(B.lastResult == "handed-to-game" and wire == '"Bob meet" outside' and calls == beforePaste + 2)
	c:focus()
	-- Only successful whisper handoffs rank as recent partners, even after nearby players disappear.
	B.snapshot("nearby", { ["A[ Stone"] = 200000 })
	B.resetCycle()
	local matches = B.candidates("A[")
	assert(matches[1] == "A[ Smith" and matches[2] == "A[ Stone")
	B.setMentionWords({ "[radio]" })
	local m = {
		getAuthor = function()
			return "Other"
		end,
		getText = function()
			return "Calling ALICE BROWN!"
		end,
		getChat = function() end,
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
	c.isMuted = function()
		return false
	end
	Events.OnAddMessage.fire(m, 0)
	assert(vanillaRows == 1 and ISChat.addLineInChat == addVanillaLine)
	assert(B.messages()[1].mention)
	assert(B.setting == nil and B.setSetting == nil and B.settingsData == nil)
	assert(B.setInputMode("classic"))
	B.snapshot("scoreboard", { Bob = 1, ["Bob meet"] = 2 })
	typeText("/w Bob meet outside")
	local unresolved = B.composition()
	assert(unresolved.recipient == "" and unresolved.message == "Bob meet outside")
	assert(table.concat(unresolved.recipientSplits, "|") == "Bob|Bob meet")
	local notifications = 0
	local unsubscribe = B.subscribe(function()
		notifications = notifications + 1
	end)
	assert(B.setComposition(B.composition()) and notifications == 0)
	unsubscribe()
	local edited = B.composition()
	edited.message = "Bobby outside"
	assert(B.setComposition(edited) and not B.chooseRecipient(edited.message, "Bob"))
	assert(B.setComposition(unresolved))
	local switched = B.composition()
	switched.stream = "say"
	assert(not B.setComposition(switched) and B.composition().stream == "whisper")
	unresolved.recipientSplits[1] = "Mallory"
	assert(not B.chooseRecipient(unresolved.message, "Mallory"))
	local can, why = B.canSend()
	assert(not can and why == "ambiguous-recipient")
	local sent, outcome, id = B.send()
	assert(not sent and outcome == why and id == nil)
	local before = calls
	entry:onCommandEntered()
	assert(ISChat.focused and B.lastResult == why and not said and calls == before)
	pressTab()
	assert(not B.setInputMode("segmented"))
	c:unfocus()
	c:focus()
	assert(text == "/w Bob meet outside")
	B.snapshot("scoreboard", { Bob = 1 })
	typeKeys("!")
	assert(not B.chooseRecipient(unresolved.message, "Bob"))
	assert(not B.canSend() and B.chooseRecipient("Bob meet outside!", "Bob"))
	assert(text == '/w "Bob" meet outside!')
	now, acceptedRecipient, rejectPM = now + 4000, "Bob", false
	entry:onCommandEntered()
	assert(B.lastResult == "handed-to-game" and wire == "Bob meet outside!" and calls == before + 1)
	c:focus()
	B.snapshot("scoreboard", { Bob = 1, ["Bob meet"] = 100 })
	typeText("/w ")
	typeKeys("Bob meet outside")
	assert(text == "/w Bob meet outside" and not B.canSend())
	assert(B.chooseRecipient("Bob meet outside", "Bob meet"))
	assert(text == '/w "Bob meet" outside')
	now, acceptedRecipient = now + 4000, "Bob meet"
	entry:onCommandEntered()
	assert(wire == '"Bob meet" outside' and calls == before + 2 and B.lastResult == "handed-to-game")
	c:focus()
	B.resetCycle()
	local ranked, exact = B.candidates("Bob")
	assert(exact and table.concat(ranked, "|") == "Bob|Bob meet")
	local preview, same = B.cycle("Bob", 0)
	assert(same and preview == "Bob")
	typeText("/w Bob")
	pressTab()
	assert(text == '/w "Bob" ')
	pressTab()
	assert(text == '/w "Bob meet" ')
	typeText("/w Bob ")
	pressTab()
	assert(text == '/w "Bob" ')
	typeText('/w "Bob" retained body')
	caret = #'/w "Bo'
	pressTab()
	assert(text == '/w "Bob" retained body' and B.composition().recipient == "Bob")
	caret = nil
	B.resetCycle()
	local reverse, sameReverse = B.cycle("Bob", -1)
	assert(sameReverse and reverse == "Bob")
	local longer, sameLonger = B.cycle("Bob", -1)
	assert(not sameLonger and longer == "Bob meet")
	B.setComposition({ stream = "say", recipient = "", message = "" })
	typeText("/help ")
	Events.OnDisconnect.fire()
	typeText("/help /old")
	entry:onCommandEntered()
	assert(stockCommand == "/me waves" and #B.history("whisper") == 0 and not B.canSend())
	assert(B.setInputMode("segmented"))
	local focus = c.focus
	Events.OnGameStart.fire()
	assert(c.focus == focus)
	-- Editing an addressed whisper whose text starts with a slash keeps it a
	-- whisper to the same player; it must never become a send to All.
	c:focus()
	B.setComposition({ stream = "say", recipient = "", message = "" })
	typeText('/w "Bob" /all private detail')
	assert(text == "/all private detail" and B.composition().stream == "whisper")
	typeKeys("!")
	local edited = B.composition()
	assert(edited.stream == "whisper" and edited.recipient == "Bob" and edited.message == "/all private detail!")
	-- Deleting the leading slash and typing it back is still an edit.
	typeText("all private detail!")
	typeText("/all private detail!")
	edited = B.composition()
	assert(edited.stream == "whisper" and edited.recipient == "Bob" and edited.message == "/all private detail!")
	-- Once the message is cleared, a typed slash command switches streams again.
	typeText("")
	typeKeys("/s ")
	assert(B.composition().stream == "say")
	B.snapshot("scoreboard", { Bob = 1, ["Bob meet"] = 2 })
	-- A command typed over a whisper still waiting for its recipient replaces
	-- the whole line, so no stale choice is left to intercept Enter.
	typeText("/w Bob meet outside")
	assert(table.concat(B.composition().recipientSplits, "|") == "Bob|Bob meet")
	typeText("/help")
	assert(B.composition().recipientSplits == nil)
	-- Naming the recipient settles a split: the pasted text goes to that name.
	typeText("")
	typeText("/w Bob meet outside")
	local pending = B.composition()
	pending.recipient, pending.recipientSplits = "Carol", nil
	assert(B.setComposition(pending))
	local settled = B.composition()
	assert(settled.recipient == "Carol" and settled.message == "Bob meet outside" and settled.recipientSplits == nil)
	c:focus()
	-- Tab goes to the next stream and Shift+Tab back to the previous one: walk
	-- forward once around the ring, then walk it backwards.
	B.setComposition({ stream = "say", recipient = "", message = "" })
	typeText("")
	local ring = { "say" }
	repeat
		pressTab()
		local stream = B.composition().stream
		if stream ~= "say" then
			ring[#ring + 1] = stream
		end
	until B.composition().stream == "say"
	assert(#ring >= 3)
	SHIFT = true
	for i = #ring, 2, -1 do
		pressTab()
		assert(B.composition().stream == ring[i], table.concat(ring, ",") .. " at " .. i .. " got " .. B.composition().stream)
	end
	pressTab()
	SHIFT = false
	assert(B.composition().stream == "say")

	-- Enter closes the chat or keeps it open as the setting says, Shift does the
	-- other; a refused send never closes it.
	local keepSetting = false
	B.keepOpen = function()
		return keepSetting
	end
	B.setComposition({ stream = "faction", recipient = "", message = "" })
	keepSetting = true
	now = 200000
	typeText("one")
	entry:onCommandEntered()
	assert(faction == "one" and ISChat.focused and text == "")
	now = 204000
	typeText("two")
	SHIFT = true
	entry:onCommandEntered()
	SHIFT = false
	assert(faction == "two" and not ISChat.focused)
	c:focus()
	keepSetting = false
	now = 208000
	typeText("three")
	SHIFT = true
	entry:onCommandEntered()
	SHIFT = false
	assert(faction == "three" and ISChat.focused and text == "")
	now = 212000
	typeText("four")
	entry:onCommandEntered()
	assert(faction == "four" and not ISChat.focused)
	c:focus()
	typeText("five")
	SHIFT = false
	entry:onCommandEntered()
	assert(B.lastResult == "slow-mode" and ISChat.focused and text == "five")
	B.keepOpen = nil
end
exercise(true)
exercise(false)
