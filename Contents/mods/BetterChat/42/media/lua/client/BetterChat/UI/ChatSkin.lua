-- Applies the current theme to the vanilla chat window without replacing its
-- behaviour: colours go into the fields vanilla already draws from, so its
-- fade, opacity settings and layout keep working. The title bar gets a tinted
-- overlay at vanilla's own title-bar alpha.
local Theme = require "BetterChat/UI/Theme"

local ChatSkin = {}

local installedOn = nil

local function tint(chat)
    local t = Theme.get()
    local bg = chat.backgroundColor
    bg.r, bg.g, bg.b = t.panel.r, t.panel.g, t.panel.b
    local entry = chat.textEntry
    if entry and entry.backgroundColor then
        entry.backgroundColor.r = t.input.r
        entry.backgroundColor.g = t.input.g
        entry.backgroundColor.b = t.input.b
    end
end

function ChatSkin.attach(chat)
    if installedOn == chat then return end
    installedOn = chat
    local prerender = chat.prerender
    chat.prerender = function(self)
        tint(self)
        prerender(self)
        if Theme.id() ~= "vanilla" then
            local t = Theme.get()
            local th = self:titleBarHeight()
            local a = self:calcAlpha(ISChat.minControlOpaque, ISChat.maxGeneralOpaque, self.fade:fraction())
            self:drawRect(2, 1, self:getWidth() - 4, th - 2, a * t.menu.a, t.menu.r, t.menu.g, t.menu.b)
            self:drawRect(2, th - 1, self:getWidth() - 4, 1, a * t.border.a, t.border.r, t.border.g, t.border.b)
        end
    end
end

-- Restore vanilla's black panel when the vanilla theme is chosen again.
Theme.onChange(function()
    if installedOn then tint(installedOn) end
end)

return ChatSkin
