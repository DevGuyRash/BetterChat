-- Filtered stream views over the chat history, against stand-ins that behave as
-- the game's panels do where it matters. Expected values are worked out by hand
-- from the rules: a view holds only the messages of its stream (an unclassified
-- line is in none), shows the newest 51 rows as every tab does, and only the
-- view on show is laid out.
package.loaded["BetterChat/UI/Scroll"] = {}
Events = {
	OnAddMessage = { Add = function() end },
	OnTabRemoved = { Add = function() end },
}
ISChat = { maxLine = 50 }
ISChat.updateChatPrefixSettings = function(self)
	for _, tab in ipairs(self.tabs) do
		tab.chatTextLines = {}
		for _, m in ipairs(tab.chatMessages) do
			tab.chatTextLines[#tab.chatTextLines + 1] = m:getTextWithPrefix() .. " <LINE> "
		end
		tab.text = (table.concat(tab.chatTextLines):gsub(" <LINE> $", ""))
		tab:paginate()
	end
end
ISChat.onContextClear = function(self)
	self.chatText.chatTextLines = {}
	self.chatText.text = ""
	self.chatText:paginate()
end
local H = require("BetterChat/UI/History")
local View = require("BetterChat/UI/View")

local function newTab(id)
	local tab = {
		tabID = id,
		tabTitle = "General",
		maxLines = 500,
		chatMessages = {},
		chatTextLines = {},
		y = 0,
		laidOut = 0,
		height = 0,
		text = "",
		width = 500,
		x = 0,
		visible = false,
		marginLeft = 0,
		marginRight = 0,
		marginTop = 0,
		marginBottom = 0,
		vscroll = { pos = 1 },
	}
	-- One 14 px line per row.
	function tab:paginate()
		self.laidOut = self.laidOut + 1
		local n = 0
		if self.text ~= "" then
			for _ in string.gmatch(self.text:gsub("<LINE>", "\1") .. "\1", "(.-)\1") do
				n = n + 1
			end
		end
		self.height = n * 14
	end
	function tab:getScrollHeight()
		return self.height
	end
	function tab:getScrollAreaHeight()
		return 200
	end
	function tab:getHeight()
		return 200
	end
	function tab:getWidth()
		return self.width
	end
	function tab:getX()
		return self.x
	end
	function tab:getY()
		return self.top or 0
	end
	function tab:setX(x)
		self.x = x
	end
	function tab:setY(y)
		self.top = y
	end
	function tab:setWidth(w)
		self.width = w
	end
	function tab:setHeight() end
	function tab:getAbsoluteX()
		return 10
	end
	function tab:getAbsoluteY()
		return 60
	end
	function tab:setVisible(v)
		self.visible = v
	end
	function tab:getIsVisible()
		return self.visible
	end
	function tab:setUIName() end
	function tab:getYScroll()
		return self.y
	end
	function tab:setYScroll(y)
		self.y = math.max(-math.max(0, self.height - 200), math.min(0, y))
	end
	return tab
end

local children = {}
local chat = {
	tabs = {},
	createTab = function()
		return newTab(0)
	end,
	addChild = function(_, child)
		children[child] = true
	end,
	removeChild = function(_, child)
		children[child] = nil
	end,
	getAbsoluteX = function()
		return 0
	end,
	getAbsoluteY = function()
		return 40
	end,
}
local base = newTab(0)
base.visible = true
chat.tabs[1], chat.chatText = base, base
ISChat.instance = chat

-- The kinds of line, in the order they arrive: say, shout, radio, say, ... by number.
local kinds = { "say", "shout", "radio", "say" }
local function message(i)
	local kind = kinds[(i - 1) % 4 + 1]
	return {
		getChat = function()
			return { getType = kind and function()
				return kind
			end }
		end,
		getTextWithPrefix = function()
			return "m" .. i .. kind
		end,
	}, kind
end

-- What ISChat.addLineInChat does, then the view's append and the history's, in the order they run.
local function deliver(i)
	local m, kind = message(i)
	local lines = base.chatTextLines
	if #lines > ISChat.maxLine then
		table.remove(lines, 1)
	end
	lines[#lines + 1] = "m" .. i .. kind .. " <LINE> "
	base.text = (table.concat(lines):gsub(" <LINE> $", ""))
	base.chatMessages[#base.chatMessages + 1] = m
	base:paginate()
	View.onMessage(m, 0)
	H.onMessage(m, 0)
end

View.install()
H.install()
H.setKept(chat, 500)
for i = 1, 120 do
	deliver(i)
end
assert(#base.chatMessages == 120 and #base.chatTextLines == 51)
assert(View.shown(chat) == base and #View.tabs(chat) == 1, "no view until a stream tab is shown")

-- Showing Say builds its view from the held messages: numbers 1, 4, 5, 8, 9, ... (kinds 1 and 4 of
-- every four are say), so 60 of the 120; its newest 51 rows are painted. Nothing else is laid out for it.
local say = View.show(chat, base, "say")
assert(View.shown(chat) == say and #View.tabs(chat) == 2)
assert(#say.chatMessages == 60 and #say.chatTextLines == 51, #say.chatMessages .. "/" .. #say.chatTextLines)
assert(say.chatTextLines[51] == "m120say <LINE> " and say.chatTextLines[50] == "m117say <LINE> ")
for _, m in ipairs(say.chatMessages) do
	assert(View.streamOf(m) == "say", "a view holds only its own stream")
end
assert(say.visible and not base.visible, "the view covers the vanilla panel")
assert(say.laidOut == 1, "the view is laid out once, when shown: " .. say.laidOut)
assert(say.y == -(say.height - 200), "a new view shows its newest line")
-- It sits where the vanilla panel does (relative to the chat): x 10, y 20.
assert(say.x == 10 and say.top == 20)

-- A new line while it is shown: a say line joins the view and the vanilla tab; a shout joins only
-- the vanilla tab; a radio line belongs to no view. The vanilla panel stays unlaid-out while covered.
local baseLaid = base.laidOut
deliver(121) -- kinds[(121-1)%4+1] = kinds[1] = say
assert(#say.chatMessages == 61 and say.chatTextLines[#say.chatTextLines] == "m121say <LINE> ")
deliver(122) -- shout
assert(#say.chatMessages == 61, "a shout is not in the Say view")
deliver(123) -- radio
assert(#say.chatMessages == 61, "an unclassified line is in no stream view")
assert(#base.chatMessages == 123, "Everything (the vanilla tab) still has every line")
assert(base.laidOut == baseLaid, "a covered vanilla panel is not laid out per message")
assert(say.laidOut > 1)

-- Another stream: Shout's view is built from the vanilla messages, and Say is put aside, unlaid-out.
local shout = View.show(chat, base, "yell")
assert(#shout.chatMessages == 31 and shout.chatMessages[1] ~= nil and View.shown(chat) == shout)
assert(shout.visible and not say.visible and not base.visible)
local sayLaid = say.laidOut
deliver(125) -- say (kind 1)
assert(say.laidOut == sayLaid and say.bcStale, "a view put aside lays out when it comes back")
assert(#say.chatMessages == 62, "but it keeps up with its stream")
-- Back to Say: its picture catches up in one layout and shows the newest line.
View.show(chat, base, "say")
assert(say.visible and not shout.visible and say.laidOut == sayLaid + 1)
assert(say.y == -(say.height - 200))

-- Back to Everything: the vanilla panel shows again, laid out with what arrived while it was covered.
View.hide(chat)
assert(View.shown(chat) == base and base.visible and not say.visible)
assert(base.laidOut > baseLaid and not base.bcStale)
assert(base.chatTextLines[#base.chatTextLines] == "m125say <LINE> ")

-- The game's own prefix toggle rebuilds its tabs; the views are rebuilt too, from their own
-- messages, and a view never shown is dropped (it is made again when it is).
assert(#View.tabs(chat) == 3, "the vanilla tab and the two views that were shown")
ISChat.updateChatPrefixSettings(chat)
assert(#View.tabs(chat) == 3)
assert(#say.chatTextLines == 51 and say.chatTextLines[51] == "m125say <LINE> ")

-- A view of a tab that left the chat goes with it.
chat.tabs = {}
View.prune(chat)
assert(#View.tabs(chat) == 0 and View.count() == 0)
