-- Presses the chat's own popups, windows and menus take. The game handles a
-- press before the chat looks at it, and a menu row or a toast closes as it
-- acts, so it says so here at the moment it takes the press instead.
local Press = {}

local claimed = false
local chatMenu = nil

-- A left press taken by one of the chat's own popups or windows.
function Press.claim()
	claimed = true
end

-- Whether a left press was claimed since the last call, and forget it.
function Press.take()
	local was = claimed
	claimed = false
	return was
end

-- The context menu the chat opened (its gear menu, a tab's menu).
function Press.openedMenu(menu)
	chatMenu = menu
end

local function inside(el, x, y)
	local ax, ay = el:getAbsoluteX(), el:getAbsoluteY()
	return x >= ax and y >= ay and x < ax + el:getWidth() and y < ay + el:getHeight()
end

-- Whether the screen point is on the menu the chat opened or one of its
-- submenus (which may show alone: the game can hide the parent). A menu the
-- chat opened is forgotten once none of it shows, so the game's other menus
-- (the inventory's, the world's) never count as the chat's.
function Press.onChatMenu(x, y)
	local menu = chatMenu
	if not menu then
		return false
	end
	local shown, hit = false, false
	if menu:getIsVisible() then
		shown = true
		hit = inside(menu, x, y)
	end
	for _, sub in pairs(menu.instanceMap or {}) do
		if sub:getIsVisible() then
			shown = true
			hit = hit or inside(sub, x, y)
		end
	end
	if not shown then
		chatMenu = nil
	end
	return hit
end

return Press
