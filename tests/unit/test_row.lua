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
	Keyboard = { KEY_TAB = 15 }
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
		return rejectPM and "" or "A[ Smith"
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
	local text = ""
	local entry = {
		getInternalText = function()
			return text
		end,
		setCursorPos = function() end,
		getCursorPos = function()
			return #text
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
			chatText = { tabID = 0, lastChatCommand = "/s " },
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
			logChatCommand = function() end,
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
	assert(text == '/w "A[ Smith" hello' and B.composition().recipient == "A[ Smith")
	local ok, reason = B.setComposition({ stream = "command", recipient = "", message = "/bad" })
	assert(not ok and reason == "unknown-stream" and B.dispatch == nil)
	assert(B.composition().stream == "whisper" and B.composition().recipient == "A[ Smith")
	assert(B.composition().message == "hello" and not said)
	assert(B.setInputMode("segmented") and text == "hello")
	typeText("")
	typeKeys("/s private")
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
	assert(B.composition().stream == "whisper" and text == "/s private")
	activeEntry = entry
	rejectPM = true
	entry:onCommandEntered()
	assert(notice == "BetterChat: parser-rejected" and text == "/s private" and not said)
	local h = B.history("whisper")
	assert(h[1].at == 100000 and h[2].at == 104000 and h[2].outcome == "parser-rejected")
	B.setComposition({ stream = "say", recipient = "", message = "" })
	typeKeys("/w ")
	assert(text == "" and B.composition().stream == "whisper")
	typeText("/w Bob pasted")
	assert(B.composition().message == "/w Bob pasted" and B.composition().recipient == "")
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
	B.setComposition({ stream = "say", recipient = "", message = "" })
	typeText("/help ")
	Events.OnDisconnect.fire()
	typeText("/help /old")
	entry:onCommandEntered()
	assert(stockCommand == "/help /example" and #B.history("whisper") == 0 and not B.canSend())
	assert(B.setInputMode("segmented"))
	local focus = c.focus
	Events.OnGameStart.fire()
	assert(c.focus == focus)
end
exercise(true)
exercise(false)
