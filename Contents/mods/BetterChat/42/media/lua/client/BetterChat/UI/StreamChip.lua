-- The stream chip: the first segment of the composer. It shows where the
-- message will go, in that stream's colour, and opens a menu of the streams
-- this player can use. Unavailable streams stay listed, greyed, with the
-- reason on hover, so nothing silently disappears.
require "ISUI/ISPanel"
local Theme = require "BetterChat/UI/Theme"
local Draw = require "BetterChat/UI/Draw"
local ListPopup = require "BetterChat/UI/ListPopup"
local Port = require "BetterChat/UI/Port"

local StreamChip = ISPanel:derive("BCStreamChip")

local PAD = 7
local CARET = 3

-- onPicked(streamId) lets the composer move focus after a choice.
function StreamChip:new(x, y, h, onPicked)
    local o = ISPanel.new(self, x, y, 40, h)
    o.onPicked = onPicked
    o.background = false
    o.menu = nil
    o.closedAt = 0
    return o
end

local function streamById(id)
    local list = Port.streams()
    for i = 1, #list do
        if list[i].id == id then return list[i] end
    end
    return nil
end

function StreamChip:currentStream()
    local comp = Port.composition()
    return streamById(comp.stream)
end

function StreamChip:label()
    local s = self:currentStream()
    return s and s.label or "..."
end

-- Width the chip wants for its current label.
function StreamChip:preferredWidth()
    local font = Theme.get().font
    return getTextManager():MeasureStringX(font, self:label()) + PAD * 2 + CARET * 2 + 4
end

function StreamChip:prerender()
    local t = Theme.get()
    local s = self:currentStream()
    local accent = s and Theme.stream(s.id) or t.dim
    local hot = self:isMouseOver() or (self.menu and self.menu:isOpen())
    Draw.fill(self, 0, 0, self.width, self.height, t.input)
    if hot then Draw.fill(self, 0, 0, self.width, self.height, t.hover) end
    -- The accent bar ties the chip to the stream colour even in themes where
    -- the label colour is close to the text colour.
    Draw.fill(self, 0, 0, 2, self.height, accent)
    Draw.frame(self, 0, 0, self.width, self.height, hot and t.inputFocus or t.inputBorder)
    local font = t.font
    local fh = getTextManager():getFontHeight(font)
    Draw.text(self, self:label(), PAD, math.floor((self.height - fh) / 2), accent, font)
    local open = self.menu and self.menu:isOpen()
    Draw.caret(self, self.width - PAD - CARET + 1, math.floor(self.height / 2) - 1, CARET, t.dim, open and self.menu.openedUp)
end

function StreamChip:onMouseDown(x, y)
    -- A click that closed the menu (mouse-down outside it, on the chip) must
    -- not reopen it in the same gesture.
    if getTimestampMs() - self.closedAt < 150 then return true end
    self:toggleMenu()
    return true
end

function StreamChip:buildRows()
    local rows = {}
    local list = Port.streams()
    local current = Port.composition().stream
    for i = 1, #list do
        local s = list[i]
        rows[#rows + 1] = {
            key = s.id,
            id = s.id,
            label = s.label,
            hint = s.command,
            color = Theme.stream(s.id),
            disabled = not s.available,
            reason = s.reason,
        }
        if s.id == current then rows.current = #rows end
    end
    return rows
end

function StreamChip:openMenu()
    local rows = self:buildRows()
    local chip = self
    self.menu = ListPopup:new({
        rows = rows,
        minWidth = self.width,
        onPick = function(row)
            Port.setStream(row.id)
            if chip.onPicked then chip.onPicked(row.id) end
        end,
        onClose = function()
            chip.closedAt = getTimestampMs()
        end,
    })
    self.menu:initialise()
    self.menu:instantiate()
    if rows.current then self.menu.selected = rows.current end
    -- The chat usually sits at the bottom of the screen, so prefer opening up.
    self.menu:openAt(self:getAbsoluteX(), self:getAbsoluteY(), self.width, self.height, true)
end

function StreamChip:toggleMenu()
    if self.menu and self.menu:isOpen() then
        self.menu:close()
    else
        self:openMenu()
    end
end

function StreamChip:isMenuOpen()
    return self.menu ~= nil and self.menu:isOpen()
end

-- Keyboard routing from the focused entry while the menu is open.
function StreamChip:menuKey(action)
    if not self:isMenuOpen() then return false end
    if action == "up" then self.menu:move(-1)
    elseif action == "down" then self.menu:move(1)
    elseif action == "enter" then self.menu:activate()
    elseif action == "escape" then self.menu:close()
    else return false end
    return true
end

return StreamChip
