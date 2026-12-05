-- Whisper conversations: one row per person you have whispered with this
-- session, newest first, with an unread count. Picking a row turns the
-- composer into a whisper to that person. It is a small floating window the
-- player opens on purpose from the chat gear menu; nothing stays on
-- screen unasked.
require("ISUI/ISCollapsableWindow")
local Theme = require("BetterChat/UI/Theme")
local Draw = require("BetterChat/UI/Draw")
local Port = require("BetterChat/UI/Port")
local Press = require("BetterChat/UI/Press")

local Conversations = ISCollapsableWindow:derive("BCConversations")

local ROW_PAD = 5

function Conversations:new(x, y)
	local o = ISCollapsableWindow.new(self, x, y, 280, 240)
	o.title = "Whispers"
	o.resizable = true
	o.minimumWidth = 200
	o.minimumHeight = 120
	o.scroll = 0
	o.hovered = 0
	return o
end

function Conversations:createChildren()
	ISCollapsableWindow.createChildren(self)
end

-- Where the rows come from: the port's by default, or what a layout supplies
-- (the stream tabs add the people who whispered you).
function Conversations:rows()
	if Conversations.source then
		return Conversations.source()
	end
	return Port.conversations()
end

function Conversations:rowHeight()
	local fh = getTextManager():getFontHeight(UIFont.Small)
	return ROW_PAD * 2 + fh * 2
end

function Conversations:top()
	return self:titleBarHeight() + 1
end

function Conversations:rowAt(y)
	local ry = y - self:top()
	if ry < 0 then
		return 0
	end
	return math.floor(ry / self:rowHeight()) + 1 + self.scroll
end

function Conversations:onMouseMove(dx, dy)
	ISCollapsableWindow.onMouseMove(self, dx, dy)
	self.hovered = self:rowAt(self:getMouseY())
end

function Conversations:onMouseMoveOutside(dx, dy)
	ISCollapsableWindow.onMouseMoveOutside(self, dx, dy)
	self.hovered = 0
end

function Conversations:onMouseDown(x, y)
	Press.claim()
	if y <= self:titleBarHeight() then
		return ISCollapsableWindow.onMouseDown(self, x, y)
	end
	local row = self:rows()[self:rowAt(y)]
	if row then
		Port.whisperTo(row.partner)
	end
	return true
end

function Conversations:onMouseWheel(del)
	local visible = math.floor((self.height - self:top()) / self:rowHeight())
	local maxScroll = math.max(0, #self:rows() - visible)
	self.scroll = math.max(0, math.min(maxScroll, self.scroll + (del > 0 and 1 or -1)))
	return true
end

local function since(ms)
	if not ms then
		return ""
	end
	local s = math.floor(ms / 1000)
	if s < 60 then
		return "now"
	end
	if s < 3600 then
		return math.floor(s / 60) .. "m"
	end
	return math.floor(s / 3600) .. "h"
end

function Conversations:prerender()
	local t = Theme.get()
	Draw.fill(self, 0, 0, self.width, self.height, t.panel)
	Draw.frame(self, 0, 0, self.width, self.height, t.border)
	Draw.fill(self, 0, 0, self.width, self:titleBarHeight(), t.menu)
	Draw.text(self, self.title, 8, 1, t.text, UIFont.Small)
end

function Conversations:render()
	ISCollapsableWindow.render(self)
	if self.isCollapsed then
		return
	end
	local t = Theme.get()
	local font = UIFont.Small
	local fh = getTextManager():getFontHeight(font)
	local rh = self:rowHeight()
	local top = self:top()
	local rows = self:rows()
	local accent = Theme.stream("whisper")
	self:setStencilRect(0, top, self.width, self.height - top)
	if #rows == 0 then
		Draw.text(self, "No whispers yet this session.", 10, top + 10, t.faint, font)
	end
	local now = getTimestampMs()
	for v = 1, math.ceil((self.height - top) / rh) do
		local i = v + self.scroll
		local row = rows[i]
		if not row then
			break
		end
		local y = top + (v - 1) * rh
		if i == self.hovered then
			Draw.fill(self, 1, y, self.width - 2, rh, t.hover)
		end
		local nameX = 10
		if row.unread and row.unread > 0 then
			local badge = tostring(row.unread)
			local bw = getTextManager():MeasureStringX(font, badge) + 8
			Draw.fill(self, self.width - bw - 8, y + ROW_PAD, bw, fh, accent)
			Draw.text(self, badge, self.width - bw - 4, y + ROW_PAD, t.panel, font)
		end
		Draw.text(self, '"' .. row.partner .. '"', nameX, y + ROW_PAD, accent, font)
		local when = since(row.at and (now - row.at))
		Draw.textRight(
			self,
			when,
			self.width - 10 - (row.unread and row.unread > 0 and 40 or 0),
			y + ROW_PAD,
			t.faint,
			font
		)
		local preview = (row.outgoing and "You: " or "") .. (row.last or "")
		Draw.text(self, Draw.fit(font, preview, self.width - 20), nameX, y + ROW_PAD + fh, t.dim, font)
		Draw.fill(self, 8, y + rh - 1, self.width - 16, 1, t.border, 0.25)
	end
	self:clearStencilRect()
end

local instance = nil

function Conversations.hide()
	if instance and instance:getIsVisible() then
		instance:setVisible(false)
		instance:removeFromUIManager()
	end
end

-- Whether the pointer is on the open conversations window (it is the chat's own).
function Conversations.pointerOver()
	if not instance or not instance:getIsVisible() then
		return false
	end
	local x, y = getMouseX(), getMouseY()
	local ax, ay = instance:getAbsoluteX(), instance:getAbsoluteY()
	return x >= ax and y >= ay and x < ax + instance:getWidth() and y < ay + instance:getHeight()
end

function Conversations.toggle()
	if instance and instance:getIsVisible() then
		instance:setVisible(false)
		instance:removeFromUIManager()
		return
	end
	if not instance then
		local chat = ISChat.instance
		local x = chat and (chat:getX() + chat:getWidth() + 6) or 100
		local y = chat and chat:getY() or 100
		instance = Conversations:new(x, y)
		instance:initialise()
		instance:instantiate()
	end
	instance:setVisible(true)
	instance:addToUIManager()
	Port.markConversationsRead()
end

return Conversations
