-- Toasts: small cards for whispers and mentions that arrive while the chat is
-- faded or closed. They stack just above the chat window, fade out on their
-- own, and a click replies (whispers) or opens the chat (mentions).
require("ISUI/ISPanel")
local Theme = require("BetterChat/UI/Theme")
local Draw = require("BetterChat/UI/Draw")
local Press = require("BetterChat/UI/Press")

local Toast = ISPanel:derive("BCToast")

local WIDTH = 300
local PAD = 8
local LIFETIME_MS = 6000
local FADE_MS = 600
local MAX_STACK = 3

local stack = {}

-- spec: { kind = "whisper"|"mention", title, body, stream, onClick }
function Toast:new(spec)
	local o = ISPanel.new(self, 0, 0, WIDTH, 40)
	o.spec = spec
	o.born = getTimestampMs()
	o.background = false
	return o
end

local function wrapText(font, text, maxW, maxLines)
	local tm = getTextManager()
	local lines, line = {}, ""
	for word in string.gmatch(text or "", "%S+") do
		local candidate = line == "" and word or (line .. " " .. word)
		if tm:MeasureStringX(font, candidate) <= maxW then
			line = candidate
		else
			if line ~= "" then
				lines[#lines + 1] = line
			end
			line = word
			if #lines >= maxLines then
				break
			end
		end
	end
	if line ~= "" and #lines < maxLines then
		lines[#lines + 1] = line
	end
	if #lines == maxLines then
		lines[maxLines] = Draw.fit(font, lines[maxLines], maxW)
	end
	return lines
end

function Toast:measure()
	local font = UIFont.Small
	local fh = getTextManager():getFontHeight(font)
	self.lines = wrapText(font, self.spec.body, WIDTH - PAD * 2 - 4, 3)
	self:setHeight(PAD * 2 + fh + 2 + #self.lines * fh)
end

function Toast:age()
	return getTimestampMs() - self.born
end

function Toast:alphaNow()
	local left = LIFETIME_MS - self:age()
	if left <= 0 then
		return 0
	end
	if left < FADE_MS then
		return left / FADE_MS
	end
	-- Hovering holds the card so it can be read and clicked.
	return 1
end

function Toast:prerender()
	if self:isMouseOver() then
		self.born = getTimestampMs() - FADE_MS
	end
	local a = self:alphaNow()
	if a <= 0 then
		Toast.dismiss(self)
		return
	end
	self.bcAlpha = a
	local t = Theme.get()
	local accent = Theme.stream(self.spec.stream or "whisper")
	Draw.fill(self, 0, 0, self.width, self.height, t.menu)
	Draw.fill(self, 0, 0, 3, self.height, accent)
	Draw.frame(self, 0, 0, self.width, self.height, self:isMouseOver() and t.inputFocus or t.border)
	local font = UIFont.Small
	local fh = getTextManager():getFontHeight(font)
	Draw.text(self, Draw.fit(font, self.spec.title or "", WIDTH - PAD * 2 - 4), PAD + 4, PAD, accent, font)
	for i, line in ipairs(self.lines or {}) do
		Draw.text(self, line, PAD + 4, PAD + fh + 2 + (i - 1) * fh, t.text, font)
	end
end

function Toast:onMouseDown(_x, _y)
	Press.claim()
	local click = self.spec.onClick
	Toast.dismiss(self)
	if click then
		click()
	end
	return true
end

-- Stack toasts upward from just above the chat window (or the bottom-left of
-- the screen when there is no chat window yet).
local function relayout()
	local chat = ISChat.instance
	local x, bottom
	if chat and chat:getIsVisible() then
		x = chat:getX()
		bottom = chat:getY() - 6
	else
		x = 15
		bottom = getCore():getScreenHeight() - 120
	end
	local y = bottom
	for i = #stack, 1, -1 do
		local toast = stack[i]
		y = y - toast:getHeight()
		toast:setX(x)
		toast:setY(math.max(0, y))
		y = y - 4
	end
end

function Toast.show(spec)
	local toast = Toast:new(spec)
	toast:initialise()
	toast:instantiate()
	toast:measure()
	toast:addToUIManager()
	toast:setAlwaysOnTop(true)
	stack[#stack + 1] = toast
	while #stack > MAX_STACK do
		Toast.dismiss(stack[1])
	end
	relayout()
	return toast
end

function Toast.dismiss(toast)
	for i = #stack, 1, -1 do
		if stack[i] == toast then
			table.remove(stack, i)
		end
	end
	toast:setVisible(false)
	toast:removeFromUIManager()
	relayout()
end

local function inside(el, x, y)
	local ax, ay = el:getAbsoluteX(), el:getAbsoluteY()
	return x >= ax and y >= ay and x < ax + el:getWidth() and y < ay + el:getHeight()
end

-- Whether the pointer is on a toast (a click on one opens the chat).
function Toast.pointerOver()
	local x, y = getMouseX(), getMouseY()
	for _, toast in ipairs(stack) do
		if inside(toast, x, y) then
			return true
		end
	end
	return false
end

function Toast.clear()
	while #stack > 0 do
		Toast.dismiss(stack[1])
	end
end

return Toast
