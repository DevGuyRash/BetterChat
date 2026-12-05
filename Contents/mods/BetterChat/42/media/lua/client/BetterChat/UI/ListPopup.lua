-- A themed popup list that opens above or below an anchor, whichever side has
-- room. Rows can be section headers, disabled (with a reason shown on hover),
-- or pickable. Keyboard navigation is driven by whoever owns focus (usually
-- the composer's text entry) through move(), activate() and close(), so the
-- game never sees arrow keys while the popup is open.
require("ISUI/ISPanel")
local Theme = require("BetterChat/UI/Theme")
local Draw = require("BetterChat/UI/Draw")
local Press = require("BetterChat/UI/Press")

local ListPopup = ISPanel:derive("BCListPopup")

-- The popups open now, so a click on one is known to be the chat's own.
local opened = {}

local PAD_X = 8
local PAD_Y = 3
local DOT = 6
local MAX_VISIBLE = 10

local function lineHeight(font)
	return getTextManager():getFontHeight(font)
end

local function measure(font, text)
	return getTextManager():MeasureStringX(font, text or "")
end

-- opts: rows, onPick(row), onClose(), minWidth, maxVisible, header (an
-- ISUIElement placed above the rows, e.g. a search box), headerHeight, and
-- noDefault (open with nothing selected, so Enter picks nothing until the
-- player moves to a row).
function ListPopup:new(opts)
	local o = ISPanel.new(self, 0, 0, 10, 10)
	o.rows = opts.rows or {}
	o.onPick = opts.onPick
	o.onClose = opts.onClose
	o.minWidth = opts.minWidth or 120
	o.maxVisible = opts.maxVisible or MAX_VISIBLE
	o.headerHeight = opts.headerHeight or 0
	o.headerElement = opts.header
	o.selected = 0
	o.noDefault = opts.noDefault
	o.scroll = 0
	o.hovered = 0
	o.moveWithMouse = false
	o.background = false
	return o
end

function ListPopup:createChildren()
	ISPanel.createChildren(self)
	if self.headerElement then
		self.headerElement:setX(1)
		self.headerElement:setY(1)
		self:addChild(self.headerElement)
	end
end

function ListPopup:rowHeight()
	return lineHeight(Draw.rowFont(Theme.get().font)) + PAD_Y * 2
end

local function pickable(row)
	return row and not row.section and not row.disabled
end

function ListPopup:firstPickable(from, step)
	local i = from
	while i >= 1 and i <= #self.rows do
		if pickable(self.rows[i]) then
			return i
		end
		i = i + step
	end
	return 0
end

-- Replace the rows (e.g. as a search narrows them) and keep the selection on
-- the same item when it is still present.
function ListPopup:setRows(rows)
	local keep = self.rows[self.selected]
	self.rows = rows or {}
	self.selected = 0
	if keep then
		for i = 1, #self.rows do
			if self.rows[i].key ~= nil and self.rows[i].key == keep.key and pickable(self.rows[i]) then
				self.selected = i
				break
			end
		end
	end
	if self.selected == 0 and not self.noDefault then
		self.selected = self:firstPickable(1, 1)
	end
	self.scroll = 0
	self:layout()
	-- A drop-up keeps its bottom edge on the anchor as it grows or shrinks.
	if self.openedUp and self.anchorY then
		self:setY(math.max(0, self.anchorY - self:getHeight()))
	end
	-- One that grew wider stays on screen, as openAt placed it.
	local sw = getCore():getScreenWidth()
	if self:getX() + self:getWidth() > sw then
		self:setX(math.max(0, sw - self:getWidth()))
	end
	self:ensureVisible()
end

function ListPopup:contentWidth()
	local t = Theme.get()
	local w = self.minWidth
	for i = 1, #self.rows do
		local row = self.rows[i]
		local rw = PAD_X * 2 + measure(Draw.rowFont(t.font), row.label)
		if row.color then
			rw = rw + DOT + PAD_X
		end
		if row.hint then
			rw = rw + PAD_X * 2 + measure(Draw.rowFont(t.font), row.hint)
		end
		if rw > w then
			w = rw
		end
	end
	return w
end

function ListPopup:visibleCount()
	return math.max(1, math.min(#self.rows, self.maxVisible))
end

function ListPopup:layout()
	local w = math.floor(self:contentWidth() + 2)
	local h = self.headerHeight + self:visibleCount() * self:rowHeight() + 2
	self:setWidth(w)
	self:setHeight(h)
	if self.headerElement then
		self.headerElement:setWidth(w - 2)
	end
end

-- Open next to an anchor given in absolute screen coordinates. Prefers the
-- side with room; `preferUp` breaks ties (the chat usually sits low).
function ListPopup:openAt(ax, ay, _aw, ah, preferUp)
	self:layout()
	local sw, sh = getCore():getScreenWidth(), getCore():getScreenHeight()
	local h = self:getHeight()
	local below = sh - (ay + ah)
	local above = ay
	local y
	if (preferUp and above >= h) or (below < h and above > below) then
		y = ay - h
	else
		y = ay + ah
	end
	y = math.max(0, math.min(y, sh - h))
	local x = math.max(0, math.min(ax, sw - self:getWidth()))
	self:setX(x)
	self:setY(y)
	self.anchorY = ay
	self.openedUp = y < ay
	if self.selected == 0 and not self.noDefault then
		self.selected = self:firstPickable(1, 1)
	end
	self:addToUIManager()
	self:setAlwaysOnTop(true)
	self:bringToTop()
	self:ensureVisible()
	opened[self] = true
end

-- Whether the pointer is on any open popup.
function ListPopup.pointerOver()
	for popup in pairs(opened) do
		if not popup:isOpen() then
			opened[popup] = nil
		elseif popup:isPointInside(getMouseX(), getMouseY()) then
			return true
		end
	end
	return false
end

-- Whether the screen point (x, y) is inside this element.
function ListPopup:isPointInside(x, y)
	local ax, ay = self:getAbsoluteX(), self:getAbsoluteY()
	return x >= ax and y >= ay and x < ax + self:getWidth() and y < ay + self:getHeight()
end

function ListPopup:isOpen()
	return self.javaObject ~= nil and self:getIsVisible()
end

function ListPopup:close()
	if not self:isOpen() then
		return
	end
	self:setVisible(false)
	self:removeFromUIManager()
	opened[self] = nil
	if self.onClose then
		self.onClose()
	end
end

function ListPopup:ensureVisible()
	local n = self:visibleCount()
	if self.selected < 1 then
		return
	end
	if self.selected <= self.scroll then
		self.scroll = self.selected - 1
	elseif self.selected > self.scroll + n then
		self.scroll = self.selected - n
	end
	self.scroll = math.max(0, math.min(self.scroll, #self.rows - n))
end

-- Move the selection by `delta`, skipping headers and disabled rows, and
-- stopping at the ends instead of wrapping (wrapping hides where you are).
function ListPopup:move(delta)
	local step = delta < 0 and -1 or 1
	local start = self.selected == 0 and (step > 0 and 0 or #self.rows + 1) or self.selected
	local found = self:firstPickable(start + step, step)
	if found ~= 0 then
		self.selected = found
		self:ensureVisible()
	end
end

function ListPopup:selectedRow()
	return self.rows[self.selected]
end

function ListPopup:activate(index)
	local row = self.rows[index or self.selected]
	if not pickable(row) then
		return false
	end
	self:close()
	if self.onPick then
		self.onPick(row)
	end
	return true
end

function ListPopup:rowAt(y)
	local ry = y - 1 - self.headerHeight
	if ry < 0 then
		return 0
	end
	local i = math.floor(ry / self:rowHeight()) + 1 + self.scroll
	if i > #self.rows then
		return 0
	end
	return i
end

function ListPopup:onMouseMove(_dx, _dy)
	self.hovered = self:rowAt(self:getMouseY())
end

function ListPopup:onMouseMoveOutside(_dx, _dy)
	self.hovered = 0
end

function ListPopup:onMouseDown(_x, y)
	Press.claim()
	local i = self:rowAt(y)
	if i ~= 0 then
		if pickable(self.rows[i]) then
			self.selected = i
			self:activate(i)
		end
		return true
	end
	return true
end

function ListPopup:onRightMouseDown(_x, y)
	local i = self:rowAt(y)
	local row = self.rows[i]
	if row and row.onSecondary then
		row.onSecondary(row, self)
		return true
	end
	return true
end

function ListPopup:onMouseDownOutside(_x, _y)
	self:close()
end

function ListPopup:onMouseWheel(del)
	local n = self:visibleCount()
	self.scroll = math.max(0, math.min(self.scroll + (del > 0 and 1 or -1), #self.rows - n))
	return true
end

function ListPopup:prerender()
	local t = Theme.get()
	self:drawRect(0, 0, self.width, self.height, t.menu.a, t.menu.r, t.menu.g, t.menu.b)
	self:drawRectBorder(0, 0, self.width, self.height, t.border.a, t.border.r, t.border.g, t.border.b)
end

function ListPopup:render()
	local t = Theme.get()
	-- The chat's font size, as the row it opens from uses.
	local font = Draw.rowFont(t.font)
	local rh = self:rowHeight()
	local fh = lineHeight(font)
	local top = 1 + self.headerHeight
	local n = self:visibleCount()
	self:setStencilRect(1, top, self.width - 2, n * rh)
	for v = 1, n do
		local i = v + self.scroll
		local row = self.rows[i]
		if not row then
			break
		end
		local y = top + (v - 1) * rh
		local ty = y + math.floor((rh - fh) / 2)
		if row.section then
			self:drawText(row.label, PAD_X, ty, t.faint.r, t.faint.g, t.faint.b, 1, font)
		else
			if i == self.selected then
				self:drawRect(1, y, self.width - 2, rh, t.selected.a, t.selected.r, t.selected.g, t.selected.b)
			elseif i == self.hovered and not row.disabled then
				self:drawRect(1, y, self.width - 2, rh, t.hover.a, t.hover.r, t.hover.g, t.hover.b)
			end
			local x = PAD_X
			local c = row.disabled and t.faint or t.text
			if row.color then
				local dc = row.disabled and t.faint or row.color
				self:drawRect(x, y + math.floor((rh - DOT) / 2), DOT, DOT, 1, dc.r, dc.g, dc.b)
				x = x + DOT + PAD_X
			end
			self:drawText(row.label, x, ty, c.r, c.g, c.b, 1, font)
			if row.hint then
				-- On a highlighted row the faint colour is too close to the fill.
				local highlighted = i == self.selected or (i == self.hovered and not row.disabled)
				local hc = highlighted and t.dim or t.faint
				self:drawTextRight(row.hint, self.width - PAD_X, ty, hc.r, hc.g, hc.b, 1, font)
			end
		end
	end
	self:clearStencilRect()
	if #self.rows > n then
		-- A thin scroll indicator: where the visible window sits in the list.
		local trackH = n * rh
		local thumbH = math.max(8, math.floor(trackH * n / #self.rows))
		local thumbY = top + math.floor((trackH - thumbH) * self.scroll / (#self.rows - n))
		self:drawRect(self.width - 3, thumbY, 2, thumbH, 0.6, t.dim.r, t.dim.g, t.dim.b)
	end
	local hover = self.rows[self.hovered]
	if hover and hover.disabled and hover.reason then
		self:drawHoverReason(hover.reason)
	end
end

-- A disabled row explains itself: the reason appears beside the popup.
function ListPopup:drawHoverReason(reason)
	local t = Theme.get()
	local w = measure(UIFont.Small, reason) + PAD_X * 2
	local h = lineHeight(UIFont.Small) + PAD_Y * 2
	local x = self.width + 4
	local y = self:getMouseY() - math.floor(h / 2)
	if self:getAbsoluteX() + x + w > getCore():getScreenWidth() then
		x = -w - 4
	end
	self:drawRect(x, y, w, h, t.menu.a, t.menu.r, t.menu.g, t.menu.b)
	self:drawRectBorder(x, y, w, h, t.border.a, t.border.r, t.border.g, t.border.b)
	self:drawText(reason, x + PAD_X, y + PAD_Y, t.dim.r, t.dim.g, t.dim.b, 1, UIFont.Small)
end

return ListPopup
