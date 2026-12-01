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
	local data = {}
	local player = {
		isDead = function()
			return false
		end,
		getModData = function()
			return data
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
		return "A[ Smith"
	end
	processSayMessage = function() end
	processShoutMessage = function()
		error("unavailable")
	end
	ISChat = {
		addLineInChat = function() end,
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
		setText = function(self, value)
			text = value
			if self.onTextChange then
				self:onTextChange()
			end
		end,
	}
	local function create()
		ISChat.instance = {
			textEntry = entry,
			currentTabID = 1,
			chatText = { tabID = 0 },
			timerMessageSlowMode = 0,
			focus = function()
				ISChat.focused = true
				entry:setText("/s ")
			end,
			unfocus = function()
				entry:setText("")
				ISChat.focused = false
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
	c:focus()
	entry:setText("/w A[")
	Events.SwitchChatStream.fire()
	assert(text == '/w "A[ Smith" ', text)
	Events.SwitchChatStream.fire()
	assert(text == '/w "A[ Stone" ', text)
	Events.SwitchChatStream.fire()
	entry:setText(text .. "hello")
	c:unfocus()
	c:focus()
	assert(text == '/w "A[ Smith" hello', text)
	entry:onCommandEntered()
	assert(wire == '"A[ Smith" hello' and calls == 1)
	assert(BetterChat.history("whisper")[1].recipient == "A[ Smith")
	c:focus()
	entry:setText("/s draft")
	Events.SwitchChatStream.fire()
	assert(BetterChat.composition().message == "draft")
	assert(BetterChat.composition().stream == "whisper")
	entry:setText('/w "A[ Smith" again')
	entry:onCommandEntered()
	assert(calls == 1 and BetterChat.lastResult == "slow-mode")
	BetterChat.registerSetting("theme", "stock")
	assert(BetterChat.setSetting("theme", "night") and data.BetterChatSettings.theme == "night")
	assert(BetterChat.setting("theme") == "night")
	now = 104000
	assert(BetterChat.canSend())
	entry:setText("/y nope")
	entry:onCommandEntered()
	assert(BetterChat.lastResult == "stream-unavailable" and text == "/y nope")
	Events.OnDisconnect.fire()
	assert(#BetterChat.history("whisper") == 0 and not BetterChat.canSend())
end
exercise(true)
exercise(false)
