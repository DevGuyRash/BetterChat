-- Lab verbs for BetterChat's part of the chat's gear menu. The gear button,
-- the menu rows and the options screen's Back button are pressed with the real
-- pointer on the lab's private display (the host runs xdotool when a verb
-- asks), and what changed is read from the chat's widgets and from the game's
-- ModOptions.ini in this client's own Lua folder.
local readLines = Stagehand.readLines
local Composer = require("BetterChat/UI/Composer")
local StreamTabs = require("BetterChat/UI/StreamTabs")
local Settings = require("BetterChat/UI/Settings")

local function verb(id, fn)
    Stagehand.register("bc-" .. id, fn)
end

local frames = 0
Events.OnPostUIDraw.Add(function() frames = frames + 1 end)

local pending
local function later(probe)
    pending = {seq = Stagehand.current, probe = probe, untilMs = getTimestampMs() + 60000}
    return Stagehand.LATER
end
Events.OnTick.Add(function()
    if not pending then return end
    local p = pending
    local ok, result = pcall(p.probe)
    if ok and not result and getTimestampMs() < p.untilMs then return end
    pending = nil
    Stagehand.answer(p.seq, ok and result ~= nil and result ~= false, Stagehand.pending[p.seq], result or "timed out")
end)

-- The host's input acknowledgements share one folder with the player suite's
-- own counter, which starts at 1: these ids start far above it.
local inputId = 700000

-- Move the real pointer to (x, y), and press and release the button unless
-- `hover`; then `after()` once the game has drawn a few frames since.
local function pointer(x, y, hover, after)
    assert(x >= 0 and y >= 0 and x < 800 and y < 600, "point " .. x .. "," .. y .. " outside the window")
    inputId = inputId + 1
    local id = inputId
    Stagehand.event("bc-click-ready", {id = id, x = math.floor(x), y = math.floor(y), move_only = hover and 1 or 0})
    local settle
    return function()
        local ack = readLines("bc-input-" .. id .. ".txt")
        if not ack then return end
        assert(ack[1] == "sent", "host input failed")
        settle = settle or frames + 6
        if frames >= settle then return after() end
    end
end

local function widget(kind, name)
    for _, child in pairs(ISChat.instance.children) do
        if child.Type == kind and (not name or child.kind == name) then return child end
    end
    return nil
end

local function shown(kind, name)
    local w = widget(kind, name)
    return w ~= nil and w:getIsVisible()
end

-- BetterChat's values as the game last saved them to ModOptions.ini.
local function saved()
    local values = {}
    local file = getFileReader("ModOptions.ini", false)
    if not file then return values end
    while true do
        local line = file:readLine()
        if not line then break end
        local id, v = line:match("^[^|]+|BetterChat|([^|]+)|(.*)$")
        if id then values[id] = (v:gsub("%s+$", "")) end
    end
    file:close()
    return values
end

-- The open gear menu (vanilla's root context menu), or nil.
local function rootMenu()
    local menu = getPlayerContextMenu(0)
    if menu and menu:getIsVisible() then return menu end
    return nil
end

local function find(menu, label)
    for i = 1, menu.numOptions - 1 do
        if menu.options[i].name == label then return i, menu.options[i] end
    end
    error("no row " .. label)
end

-- Every ticked row of `menu` from row `first` on, and in their submenus, as
-- label paths.
local function ticked(menu, first, prefix, out)
    for i = first, menu.numOptions - 1 do
        local o = menu.options[i]
        local path = prefix .. o.name
        if o.checkMark then out[#out + 1] = path end
        if o.subOption then ticked(menu:getSubMenu(o.subOption), 1, path .. "/", out) end
    end
    return out
end

-- A step's words arrive joined with underscores: "/" separates the rows of a path.
local function path(arg)
    local labels = {}
    for part in (arg:gsub("_", " ")):gmatch("[^/]+") do labels[#labels + 1] = part end
    return labels
end

-- The lines of a mod that is not loaded, as they stand in ModOptions.ini.
local function otherLines()
    local out = {}
    local file = getFileReader("ModOptions.ini", false)
    if not file then return "" end
    while true do
        local line = file:readLine()
        if not line then break end
        if line:find("LabOtherMod", 1, true) then out[#out + 1] = (line:gsub("%s+$", "")) end
    end
    file:close()
    return table.concat(out, ";")
end

-- What the chat shows now, then what ModOptions.ini holds.
verb("gear-state", function()
    local s = saved()
    local hasSay = false
    for _, tab in ipairs((StreamTabs.state() or {}).list or {}) do
        if tab.id == "say" then hasSay = true end
    end
    local strip = shown("BCStreamTabs")
    return string.format("layout=%s strip=%s say=%s bar=%s jump=%s up=%s down=%s saved.layout=%s saved.scrollBar=%s saved.jumpButtons=%s saved.tabsShown=%s saved.mentionWords=%s other=%s",
        Composer.layout(), tostring(strip), tostring(strip and hasSay), tostring(shown("BCScrollTrack")), Settings.jumpButtons(),
        tostring(shown("BCJumpButton", "up")), tostring(shown("BCJumpButton", "down")),
        tostring(s.layout), tostring(s.scrollBar), tostring(s.jumpButtons), tostring(s.tabsShown), tostring(s.mentionWords), otherLines())
end)

-- As for a player who emptied the mention words and has another mod's
-- settings saved though that mod is not loaded now: those lines go into
-- ModOptions.ini and the game's own load reads them back.
verb("gear-seed", function()
    local file = getFileWriter("ModOptions.ini", true, true)
    file:write("textentry|BetterChat|mentionWords|\r\ntickbox|LabOtherMod|a|true\r\ncombobox|LabOtherMod|b|3\r\n")
    file:close()
    PZAPI.ModOptions:load()
    local page = PZAPI.ModOptions:getOptions("BetterChat")
    page:apply()
    return "seeded mentionWords=" .. tostring(page:getOption("mentionWords"):getValue()) .. " others=" .. #PZAPI.ModOptions.OtherOptions
end)

-- Open the gear menu with a real click on the chat's gear button.
verb("gear-open", function()
    local chat = ISChat.instance
    assert(not rootMenu(), "a menu is already open")
    chat:focus()
    local b = chat.gearButton
    local x, y = b:getAbsoluteX() + b:getWidth() / 2, b:getAbsoluteY() + b:getHeight() / 2
    local step
    return later(function()
        step = step or pointer(x, y, false, function()
            local menu = assert(rootMenu(), "the gear menu did not open")
            local index = find(menu, "BetterChat")
            assert(menu.options[index].isDisabled, "the BetterChat header can be picked")
            local rows = {}
            for i = index + 1, menu.numOptions - 1 do rows[#rows + 1] = menu.options[i].name end
            return "opened rows=" .. table.concat(rows, ";") .. " checked=" .. table.concat(ticked(menu, index + 1, "", {}), ";")
        end)
        return step()
    end)
end)

-- Walk a path of rows in the open gear menu with the real pointer: hover each
-- submenu row until its submenu shows, then click the last row. A path that
-- ends on a submenu row leaves that submenu open.
verb("gear-pick", function(args)
    local labels = path(table.concat(args, "_"))
    local menu = assert(rootMenu(), "the gear menu is not open")
    local n, step = 1, nil
    return later(function()
        if not step then
            local index, option = find(menu, labels[n])
            local x = menu:getX() + menu:getWidth() / 2
            local y = menu:getItemY(index) + menu.itemHgt / 2
            assert(y >= menu:getY() and y < menu:getY() + menu:getHeight(), labels[n] .. " is scrolled out of the menu")
            local last = n == #labels
            step = pointer(x, y, option.subOption ~= nil, function()
                if option.subOption then
                    local sub = menu:getSubMenu(option.subOption)
                    assert(sub:getIsVisible(), "the " .. labels[n] .. " submenu did not open")
                    if last then return "shown " .. labels[n] end
                    menu, n, step = sub, n + 1, nil
                    return nil
                end
                assert(last, labels[n] .. " is not a submenu")
                assert(not rootMenu(), "the menu stayed open after a pick")
                return "picked " .. table.concat(labels, "/")
            end)
        end
        return step()
    end)
end)

-- The options screen "All BetterChat settings..." opened: on the Mods page,
-- the pause menu's buttons hidden, and BetterChat's boxes showing the values
-- the menu set.
verb("gear-options", function()
    local main = MainScreen.instance.mainOptions
    return later(function()
        if not main:isVisible() then return end
        local page = main.tabs.activeView.name
        local opts = PZAPI.ModOptions:getOptions("BetterChat")
        local layout, bar, jump = opts:getOption("layout").element, opts:getOption("scrollBar").element, opts:getOption("jumpButtons").element
        return "options visible page=" .. tostring(page) .. " mods=" .. tostring(page == getText("UI_mainscreen_mods"))
            .. " bottomPanel=" .. tostring(MainScreen.instance.bottomPanel:getIsVisible())
            .. " layoutBox=" .. tostring(layout and layout.selected) .. " scrollBarBox=" .. tostring(bar and bar:isSelected(1))
            .. " jumpBox=" .. tostring(jump and jump.selected)
    end)
end)

local function covers(el, x, y)
    return el and el:getIsVisible() and x >= el:getAbsoluteX() and x < el:getAbsoluteX() + el:getWidth()
        and y >= el:getAbsoluteY() and y < el:getAbsoluteY() + el:getHeight()
end

-- Leave the options screen with a real click on its Accept button, which
-- applies and saves every page, BetterChat's included. In the lab's 800x600
-- window the pause menu's version button and seed label (children of the
-- pause screen added after the options screen) lie over Back and the left of
-- Accept, so the click goes near Accept's right edge, clear of both.
verb("gear-accept", function()
    local screen = MainScreen.instance
    local main = screen.mainOptions
    local b = main.acceptButton
    local x, y = b:getAbsoluteX() + b:getWidth() - 6, b:getAbsoluteY() + b:getHeight() / 2
    assert(not covers(screen.versionBtn, x, y) and not covers(screen.seedLabel, x, y), "Accept is covered at " .. x .. "," .. y)
    local step
    return later(function()
        step = step or pointer(x, y, false, function()
            assert(not main:isVisible(), "the options screen stayed open")
            return "back pause=" .. tostring(MainScreen.instance:isVisible())
                .. " bottomPanel=" .. tostring(MainScreen.instance.bottomPanel:getIsVisible())
        end)
        return step()
    end)
end)

verb("gear-ingame", function()
    return later(function()
        if not MainScreen.instance:isVisible() and ISChat.instance:getIsVisible() then return "in game" end
    end)
end)
