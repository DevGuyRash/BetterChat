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
	local notice, wrongTab, focused, rejectPM, said, stockCommand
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
		return command ~= "/yell "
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
	ISChat = {
		addLineInChat = function() end,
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
		isFocused = function()
			return focused
		end,
		setText = function(_, value)
			text = value
		end,
	}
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
				focused = true
				ISChat.focused = true
				entry:setText(self.chatText.lastChatCommand)
			end,
			unfocus = function()
				entry:setText("")
				ISChat.focused = false
				focused = false
			end,
			logChatCommand = function() end,
		}
		Events.SwitchChatStream.Add(ISChat.onSwitchStream)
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
	Events.SwitchChatStream.fire()
	assert(text == '/w "A[ Smith" ', text)
	Events.SwitchChatStream.fire()
	assert(text == '/w "A[ Stone" ', text)
	Events.SwitchChatStream.fire()
	typeText(text .. "hello")
	c:unfocus()
	c:focus()
	assert(text == '/w "A[ Smith" hello', text)
	entry:onCommandEntered()
	assert(wire == '"A[ Smith" hello' and calls == 1)
	assert(BetterChat.history("whisper")[1].recipient == "A[ Smith")
	c:focus()
	typeText("/s draft")
	Events.SwitchChatStream.fire()
	assert(BetterChat.composition().message == "draft")
	assert(BetterChat.composition().stream == "whisper")
	typeText('/w "A[ Smith" again')
	entry:onCommandEntered()
	assert(calls == 1 and BetterChat.lastResult == "slow-mode")
	now = 104000
	assert(BetterChat.canSend())
	typeText("/y nope")
	entry:onCommandEntered()
	assert(BetterChat.lastResult == "stream-unavailable" and text == "/y nope")
	assert(notice == "BetterChat: stream-unavailable")
	local B = BetterChat
	B.setComposition({ stream = "say", recipient = "", message = "" })
	typeKeys("/help")
	assert(not B.canSend() and not said)
	entry:onCommandEntered()
	assert(stockCommand == "/help" and not said)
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
	Events.SwitchChatStream.fire()
	assert(text == '/w "A[ Smith" ')
	typeText("/w ")
	typeKeys("A[ Smith hello")
	assert(text == '/w "A[ Smith" hello' and B.composition().recipient == "A[ Smith")
	assert(not B.setComposition({ stream = "command", recipient = "", message = "/bad" }) and B.dispatch == nil)
	assert(B.setInputMode("segmented") and text == "hello")
	typeText("")
	typeKeys("/s private")
	assert(B.composition().stream == "whisper" and B.composition().recipient == "A[ Smith")
	focused = false
	Events.SwitchChatStream.fire()
	assert(B.composition().stream == "whisper" and text == "/s private")
	focused = true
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
	assert(B.messages()[1].mention)
	assert(B.setting == nil and B.setSetting == nil and B.settingsData == nil)
	Events.OnDisconnect.fire()
	assert(#BetterChat.history("whisper") == 0 and not BetterChat.canSend())
end
exercise(true)
exercise(false)
