-- The stream-tabs layout: a strip of tabs above the chat text, Everything and
-- one tab per stream the player can use, over the same composition as every
-- other layout.
--
--   [Everything (2)] [All] [Say (1)] [Shout] [@Whisper (1)] ...
--   (Whisper tab only)  ["Bob"] [Alice*] [...]        recent conversations
--
-- Every label is in its stream's colour; the active tab has a filled
-- background and a bar under it, a tab under the pointer a thin line. (n) counts unseen lines, @ marks a mention.
-- Right-click a tab to move it left or right or hide it (saved settings).
--
-- The tab is the box. Picking a stream tab sets the composition's stream
-- (Port.setStream, the same call as the stream chip), and the composition's
-- stream decides the tab, so Tab, Shift+Tab, a typed /command and the chip all
-- switch the tab too. Everything shows every line, as vanilla does, and keeps
-- the stream chip, so any stream can still be sent to from it; whether a
-- stream change there also moves to that stream's tab is a setting.
--
-- The text of a stream tab is a filtered view (UI/View.lua). The vanilla text
-- panel stays the Everything tab, so the game's own tabs, scrolling and
-- history work as before; the strip only moves the panel (or the vanilla tab
-- bar) down by its own height while this layout is on.
--
-- Everything that decides something is in Tabs.lua over plain tables; this
-- file draws, measures, and moves widgets, once per frame and only when
-- something changed.
require("ISUI/ISPanel")
require("ISUI/ISContextMenu")
local Press = require("BetterChat/UI/Press")
local Theme = require("BetterChat/UI/Theme")
local Draw = require("BetterChat/UI/Draw")
local Port = require("BetterChat/UI/Port")
local View = require("BetterChat/UI/View")
local Mentions = require("BetterChat/UI/Mentions")
local Tabs = require("BetterChat/Tabs")

local StreamTabs = ISPanel:derive("BCStreamTabs")

local PAD = 8
local DOT = 5
local GAP = 2
local BAR = 2
-- The letters of a label kept beside its marks (then "..."), and the room
-- every tab keeps for a dot, so a count shown as one never cuts a label.
local PREFIX = 2
local DOT_ROOM = DOT + 2
-- How long a tab under the pointer keeps its place while counts change.
local HOLD_MS = 2000
local CHIP_MAX = 120
local MORE = "..."

-- Module state; nil until attach.
local s = nil
local hooked = false

-- The widget ------------------------------------------------------------

local function font()
	return Theme.get().font
end

local function rowHeight()
	return getTextManager():getFontHeight(font()) + 6
end

function StreamTabs:new(h)
	local o = ISPanel.new(self, 0, 0, 100, h)
	o.background = false
	return o
end

local function measure(text)
	return getTextManager():MeasureStringX(font(), text)
end

-- Room a tab with a mention makes for its "@", so a mention never cuts a label.
local function mentionWidth()
	local f = font()
	if s.mentionFont ~= f then
		s.mentionFont, s.mentionW = f, measure("@ ")
	end
	return s.mentionW
end

local function ellipsisWidth()
	local f = font()
	if s.ellipsisFont ~= f then
		s.ellipsisFont, s.ellipsisW = f, measure("...")
	end
	return s.ellipsisW
end

-- The width a count takes after the label, remembered per text and font.
local function countWidth(text)
	if not text then
		return 0
	end
	local f = font()
	if s.countFont ~= f then
		s.countFont, s.countW = f, {}
	end
	local w = s.countW[text]
	if not w then
		w = measure(" " .. text)
		s.countW[text] = w
	end
	return w
end

-- A label cut to fit, remembered per label and width (until the font changes):
-- cutting measures once per letter, and the same few labels are drawn every
-- frame, so a frame allocates nothing for them.
local function fitted(text, w)
	local f = font()
	if s.fitFont ~= f then
		s.fits, s.fitCount, s.fitFont = {}, 0, f
	end
	local byWidth = s.fits[text]
	local hit = byWidth and byWidth[w]
	if hit then
		return hit
	end
	if s.fitCount >= 64 then
		s.fits, s.fitCount = {}, 0
		byWidth = nil
	end
	byWidth = s.fits[text]
	if not byWidth then
		byWidth = {}
		s.fits[text] = byWidth
	end
	hit = Draw.fit(f, text, w)
	byWidth[w] = hit
	s.fitCount = s.fitCount + 1
	return hit
end

-- Whether the chat is hidden or faded, so nothing in it is being read.
local function faded()
	if s.isFaded then
		return s.isFaded()
	end
	return not s.chat:getIsVisible()
end

local function shownTabID()
	local text = s.chat.chatText
	return text and text.tabID or 0
end

local function drawDot(el, x, y, c)
	Draw.fill(el, x, y, DOT, DOT, c)
end

function StreamTabs:prerender()
	if not s or not s.list then
		return
	end
	local t = Theme.get()
	local f = font()
	local h = rowHeight()
	local fh = getTextManager():getFontHeight(f)
	local ty = math.floor((h - fh) / 2)
	local mouseX, mouseY = self:getMouseX(), self:getMouseY()
	local inside = self:isMouseOver()
	self:setStencilRect(0, 0, self.width, self.height)
	Draw.fill(self, 0, h - 1, self.width, 1, t.border, 0.5)
	for i, tab in ipairs(s.list) do
		local at = s.place and s.place[i]
		if at then
			local active = tab.id == s.active
			local accent = tab.id == Tabs.ALL and t.text or Theme.stream(tab.id)
			local hot = inside and mouseY >= 0 and mouseY < h and mouseX >= at.x and mouseX < at.x + at.w
			if active then
				-- Opaque, so the label's contrast never depends on the world behind the chat.
				Draw.fill(self, at.x, 0, at.w, h - 1, t.panel, 1)
				Draw.fill(self, at.x, 0, at.w, h - 1, t.text, Tabs.ACTIVE_FILL)
				Draw.fill(self, at.x, h - 1 - BAR, at.w, BAR, accent)
			elseif hot then
				Draw.fill(self, at.x, h - 2, at.w, 1, accent)
			end
			-- The marks fit inside the tab (Tabs.badge): a tab too narrow for its count
			-- (squeezed, or not yet widened for it) shows a dot, and the label keeps a
			-- few letters or is left out; nothing is drawn past the tab's edge.
			local count = s.counts[i]
			local mentioned = s.mentioned[i]
			local badge, showAt, room = Tabs.badge(
				at.w - PAD * 2,
				s.prefixW[i] or 0,
				count and countWidth(count),
				DOT_ROOM,
				mentioned and mentionWidth() or nil
			)
			local x = at.x + PAD
			if showAt then
				Draw.text(self, "@", x, ty, t.warn, f)
				x = x + mentionWidth()
			end
			if badge == "count" then
				Draw.textRight(self, count, at.x + at.w - PAD, ty, accent, f)
			elseif badge == "dot" then
				local c = (mentioned and not showAt) and t.warn or accent
				drawDot(self, at.x + at.w - PAD - DOT, math.floor((h - DOT) / 2), c)
			end
			if room >= ellipsisWidth() then
				Draw.text(self, fitted(tab.label, room), x, ty, accent, f)
			end
		end
	end
	-- The second row: whisper conversations.
	if s.chips then
		local y = h
		local accent = Theme.stream("whisper")
		Draw.fill(self, 0, y + h - 1, self.width, 1, t.border, 0.3)
		if #s.chips.rows == 0 then
			Draw.text(self, "No whispers yet. Type a name in the name box.", PAD, y + ty, t.faint, f)
		end
		for _, chip in ipairs(s.chips.placed) do
			local hot = inside and mouseY >= y and mouseY < y + h and mouseX >= chip.x and mouseX < chip.x + chip.w
			local current = chip.partner ~= nil and chip.partner == s.chips.current
			Draw.fill(self, chip.x, y + 1, chip.w, h - 3, current and t.selected or t.input)
			if hot then
				Draw.fill(self, chip.x, y + 1, chip.w, h - 3, t.hover)
			end
			Draw.frame(self, chip.x, y + 1, chip.w, h - 3, current and t.inputFocus or t.inputBorder)
			local label = chip.label and fitted(chip.label, chip.w - PAD * 2 - DOT) or MORE
			Draw.text(self, label, chip.x + PAD, y + ty, chip.partner and accent or t.dim, f)
			if chip.unseen then
				drawDot(self, chip.x + chip.w - PAD - DOT + 3, y + math.floor((h - DOT) / 2), accent)
			end
		end
	end
	self:clearStencilRect()
end

function StreamTabs:onMouseDown(x, y)
	if not s or not s.list then
		return true
	end
	-- On a faded chat a click only opens it, like the rest of the row; the next one acts.
	if not ISChat.focused then
		ISChat.instance:focus()
		return true
	end
	local h = rowHeight()
	if y < h then
		for i, tab in ipairs(s.list) do
			local at = s.place and s.place[i]
			if at and x >= at.x and x < at.x + at.w then
				StreamTabs.pick(tab.id)
				return true
			end
		end
	elseif s.chips and y < h * 2 then
		for _, chip in ipairs(s.chips.placed) do
			if x >= chip.x and x < chip.x + chip.w then
				if chip.partner then
					Tabs.heardAll(s.partners, chip.partner)
					s.partnersVersion = s.partnersVersion + 1
					Port.whisperTo(chip.partner)
				elseif s.onMore then
					s.onMore()
				end
				return true
			end
		end
	end
	return true
end

function StreamTabs:onMouseUp(_x, _y)
	return true
end

-- The tab under (x, y) in the strip's first row, or nil.
local function tabAt(x, y)
	if not s.list or y < 0 or y >= rowHeight() then
		return nil
	end
	for i, tab in ipairs(s.list) do
		local at = s.place and s.place[i]
		if at and x >= at.x and x < at.x + at.w then
			return tab.id
		end
	end
	return nil
end

-- The tab is taken when the button goes down, so tabs moving between press and
-- release (a count widening one) never point the menu at another tab.
function StreamTabs:onRightMouseDown(x, y)
	if s then
		s.rightTab = tabAt(x, y)
	end
	return true
end

-- A right-click on a tab opens its menu, when the button comes up on the tab
-- it went down on (on a faded chat it only opens the chat).
function StreamTabs:onRightMouseUp(x, y)
	if not s or not s.list then
		return true
	end
	local id = s.rightTab
	s.rightTab = nil
	if not ISChat.focused then
		ISChat.instance:focus()
		return true
	end
	if id and tabAt(x, y) == id then
		StreamTabs.menu(id, self:getAbsoluteX() + x, self:getAbsoluteY() + y)
		-- A click takes the keyboard from the chat's boxes; give it back, as a left click does.
		if s.onPicked then
			s.onPicked(s.active)
		end
	end
	return true
end

-- Choosing --------------------------------------------------------------

local function sameList(a, b)
	if not a or #a ~= #b then
		return false
	end
	for i = 1, #a do
		if a[i].id ~= b[i].id or a[i].label ~= b[i].label then
			return false
		end
	end
	return true
end

local function tabList()
	local streams = Port.streams()
	local stream = Port.composition().stream
	if s.listStreams ~= streams or s.listStream ~= stream or s.listVersion ~= s.version then
		s.listStreams, s.listStream, s.listVersion = streams, stream, s.version
		local list = Tabs.list(streams, s.enabled, stream, s.order)
		if not sameList(s.list, list) then
			s.list, s.placeKey = list, nil
		end
	end
	return s.list
end

local function setActive(id)
	if s.active ~= id then
		s.active, s.placeKey, s.chipsKey = id, nil, nil
	end
end

local function halo(reason)
	local player = getPlayer()
	if player then
		player:setHaloNote("BetterChat: " .. ((BetterChat.reasonText and BetterChat.reasonText(reason)) or reason))
	end
end

-- A click on a tab. A stream tab makes its stream the composition's: if the
-- engine refuses (a pasted whisper still waiting for its recipient), the tab
-- stays where it was and the reason is shown. Everything leaves the stream as
-- it is.
function StreamTabs.pick(id)
	if not s or not Tabs.has(s.list or {}, id) then
		return
	end
	if id ~= Tabs.ALL and Port.composition().stream ~= id then
		local ok, reason = Port.setStream(id)
		if ok == false and Port.composition().stream ~= id then
			halo(reason or "invalid-intent")
			return
		end
	end
	setActive(id)
	if s.onPicked then
		s.onPicked(id)
	end
end

-- Whether Tab (and Shift+Tab) may land on stream `id`: on a stream tab only
-- the streams that have a tab, so the key never leaves the strip; on
-- Everything, any stream.
function StreamTabs.cycles(id)
	if not s or not s.on or s.active == Tabs.ALL or not s.list then
		return true
	end
	return Tabs.has(s.list, id)
end

-- The streams Tab and Shift+Tab go through, in the strip's order while the
-- layout is on. `key` names the field holding a row's stream id.
function StreamTabs.ring(rows, key)
	if not s or not s.on then
		return rows
	end
	return Tabs.sorted(rows, s.order, key)
end

-- A tab's right-click menu: move it left or right among the shown tabs, hide
-- it, or show the tabs hidden before. Each choice is saved in the settings,
-- which come back through configure.
function StreamTabs.menu(id, x, y)
	if not s or not s.list then
		return
	end
	local context = ISContextMenu.get(0, x, y)
	Press.openedMenu(context)
	-- After a choice the keyboard goes back to the chat's boxes, as after a left click on a tab.
	local function option(name, enabled, fn, arg)
		local o = context:addOption(name, arg, function(value)
			fn(value)
			if s and s.onPicked then
				s.onPicked(s.active)
			end
		end)
		if not enabled then
			o.notAvailable = true
		end
	end
	local left = Tabs.move(s.order, id, -1, s.list)
	local right = Tabs.move(s.order, id, 1, s.list)
	option("Move left", left ~= nil and s.saveOrder ~= nil, s.saveOrder, left)
	option("Move right", right ~= nil and s.saveOrder ~= nil, s.saveOrder, right)
	-- Hiding does nothing to a tab already off in the settings (Everything kept for a
	-- destination with no tab) or to the only tab.
	option(
		"Hide this tab",
		#s.list > 1 and s.enabled[id] ~= false and s.saveShown ~= nil,
		s.saveShown,
		{ [id] = false }
	)
	local hidden, any = {}, false
	for _, other in ipairs(Tabs.ORDER) do
		if s.enabled[other] == false then
			hidden[other], any = true, true
		end
	end
	option("Show hidden tabs", any and s.saveShown ~= nil, s.saveShown, hidden)
end

function StreamTabs.active()
	return s and s.on and s.active or nil
end

function StreamTabs.isOn()
	return s ~= nil and s.on
end

-- Geometry ----------------------------------------------------------------

-- Move the vanilla text panel (one tab) or the tab bar and its panel (several)
-- down by `rows`, relative to where the game put them, and put it back when
-- `rows` is 0. The game sets those places itself when the tab count changes,
-- so a change of kind forgets the shift it had made on the text.
local function shift(chat, rows)
	local count = chat.tabCnt or 0
	local kind = count > 1 and "panel" or "text"
	if kind ~= s.kind then
		s.kind, s.shiftedText = kind, 0
	end
	local text, panel = chat.chatText, chat.panel
	local wantText = kind == "text" and rows or 0
	if text and wantText ~= s.shiftedText then
		local d = wantText - s.shiftedText
		text:setY(text:getY() + d)
		text:setHeight(text:getHeight() - d)
		s.shiftedText = wantText
	end
	local wantPanel = kind == "panel" and rows + (chat.inset or 2) or 0
	if panel and wantPanel ~= s.shiftedPanel then
		local d = wantPanel - s.shiftedPanel
		panel:setY(panel:getY() + d)
		panel:setHeight(panel:getHeight() - d)
		s.shiftedPanel = wantPanel
	end
	s.baseMin = s.baseMin or chat.minimumHeight
	local minimum = s.baseMin + rows
	if chat.minimumHeight ~= minimum then
		chat.minimumHeight = minimum
	end
end

-- The tabs' places in the strip, redone only when what they depend on changed.
local function placeTabs(width)
	local key = s.placeKey
	if key and key.list == s.list and key.width == width and key.active == s.active and key.font == font() then
		return
	end
	local widths, index = {}, 1
	s.prefixW = {}
	for i, tab in ipairs(s.list) do
		local labelW = measure(tab.label)
		s.prefixW[i] = math.min(labelW, measure(string.sub(tab.label, 1, PREFIX) .. "..."))
		local extra = math.max(countWidth(s.counts[i]), DOT_ROOM) + (s.mentioned[i] and mentionWidth() or 0)
		widths[i] = labelW + PAD * 2 + extra
		if tab.id == s.active then
			index = i
		end
	end
	s.place = Tabs.place(widths, width, GAP, index)
	s.placeKey = { list = s.list, width = width, active = s.active, font = font() }
end

-- Each tab's count and mention for the vanilla tab on show. A change places
-- the strip again, since a count widens its tab, but not for HOLD_MS while
-- the pointer is over the strip, so a tab does not move away from under a
-- click. Nothing is allocated.
local function updateCounts()
	local id = shownTabID()
	local changed = s.countsMoved == true
	for i = 1, #Tabs.ORDER do
		local tab = s.list[i]
		local text, mention = nil, false
		if tab then
			local n, m = Tabs.unseen(s.unread, id, tab.id)
			text, mention = Tabs.countText(n), n > 0 and m
		end
		if s.counts[i] ~= text or s.mentioned[i] ~= mention then
			s.counts[i], s.mentioned[i] = text, mention
			changed = true
		end
	end
	if not changed then
		return
	end
	local now = getTimestampMs()
	if not s.countsMoved then
		s.heldSince = now
	end
	if s.widget:isMouseOver() and now - s.heldSince < HOLD_MS then
		s.countsMoved = true
	else
		s.countsMoved, s.placeKey = false, nil
	end
end

-- The people to offer: whom you whispered and who whispered you.
local function conversationRows()
	local sent = Port.conversations()
	local c = s.convCache
	if c and c.sent == sent and c.version == s.partnersVersion then
		return c.rows
	end
	local rows = Tabs.conversations(sent, s.partners)
	s.convCache = { sent = sent, version = s.partnersVersion, rows = rows }
	return rows
end

function StreamTabs.conversations()
	if not s then
		return Port.conversations()
	end
	return conversationRows()
end

-- The conversation chips of the Whisper tab's second row.
local function placeChips(width)
	local comp = Port.composition()
	local sent = Port.conversations()
	local key = s.chipsKey
	if
		key
		and key.sent == sent
		and key.version == s.partnersVersion
		and key.width == width
		and key.current == comp.recipient
		and key.font == font()
	then
		return
	end
	local rows = conversationRows()
	local widths = {}
	for i, row in ipairs(rows) do
		widths[i] = math.min(CHIP_MAX, measure('"' .. row.partner .. '"') + PAD * 2 + DOT)
	end
	local moreW = measure(MORE) + PAD * 2
	local placed, more = Tabs.chips(rows, widths, width - PAD, GAP, moreW, comp.recipient)
	local out, x = {}, PAD
	for _, i in ipairs(placed) do
		out[#out + 1] = {
			x = x,
			w = widths[i],
			partner = rows[i].partner,
			label = '"' .. rows[i].partner .. '"',
			unseen = rows[i].unseen,
		}
		x = x + widths[i] + GAP
	end
	if more then
		out[#out + 1] = { x = x, w = moreW }
	end
	s.chips = { rows = rows, placed = out, current = comp.recipient }
	s.chipsKey = { sent = sent, version = s.partnersVersion, width = width, current = comp.recipient, font = font() }
end

-- Once a frame -----------------------------------------------------------

-- `fromFrame` is true for the call made as a frame is drawn; the call made the
-- moment the stream changes brings the strip and view along at once, but the
-- player has not seen that yet (see destinationUnseen).
local function reflow(fromFrame)
	local chat = s.chat
	local widget = s.widget
	if not s.on then
		return
	end
	if not Port.ready() then
		return
	end
	local list = tabList()
	local comp = Port.composition()
	if s.entering then
		-- The layout was just turned on: the tab is the stream being sent to, when
		-- it has one, so the row needs no stream box from the first frame.
		s.entering, s.lastStream = false, comp.stream
		setActive(Tabs.has(list, comp.stream) and comp.stream or Tabs.ALL)
	elseif comp.stream ~= s.lastStream then
		s.lastStream = comp.stream
		setActive(Tabs.after(s.active, comp.stream, s.follow, list))
	end
	setActive(Tabs.reconcile(s.active, list, comp.stream))
	local base = chat.chatText
	local rows = rowHeight()
	local whisper = s.active == "whisper"
	shift(chat, rows * (whisper and 2 or 1))
	if base and s.active ~= Tabs.ALL then
		View.show(chat, base, s.active)
	else
		View.hide(chat)
	end
	-- The stream tabs are the stream box on every tab but Everything.
	if s.composer then
		s.composer(s.active ~= Tabs.ALL)
	end
	local inset = chat.inset or 2
	local width = chat:getWidth() - inset * 2
	if not widget:getIsVisible() then
		widget:setVisible(true)
	end
	local y = chat:titleBarHeight() + inset
	if widget:getX() ~= inset then
		widget:setX(inset)
	end
	if widget:getY() ~= y then
		widget:setY(y)
	end
	if widget:getWidth() ~= width then
		widget:setWidth(width)
	end
	local height = rows * (whisper and 2 or 1)
	if widget:getHeight() ~= height then
		widget:setHeight(height)
	end
	if whisper then
		placeChips(width)
	else
		s.chips, s.chipsKey = nil, nil
	end
	widget.bcAlpha = chat:calcAlpha(ISChat.minControlOpaque, ISChat.maxGeneralOpaque, chat.fade:fraction())
	local current = View.current
	if current then
		current:setContentTransparency(
			chat:calcAlpha(ISChat.minTextOpaque, ISChat.maxGeneralOpaque, chat.fade:fraction())
		)
	end
	if fromFrame then
		s.drawnStream = comp.stream
	end
	-- Lines on show are seen. A hidden or faded chat shows nothing, so a line
	-- that came meanwhile is still counted when the player comes back.
	if base and not faded() then
		local id = base.tabID
		if Tabs.unseen(s.unread, id, s.active) > 0 then
			Tabs.seen(s.unread, id, s.active)
		end
		if (whisper or s.active == Tabs.ALL) and s.hasUnseenPartners then
			Tabs.heardAll(s.partners)
			s.partnersVersion = s.partnersVersion + 1
			s.hasUnseenPartners = false
		end
	end
	updateCounts()
	placeTabs(width)
end

-- Registered after the game's own listener and after View's, so the line is in
-- the vanilla tab and in its view when this looks.
local function onMessage(message, tabID)
	if not s then
		return
	end
	local chat = s.chat
	local base
	for _, tab in ipairs(chat.tabs or {}) do
		if tab.tabID == tabID then
			base = tab
			break
		end
	end
	-- A muted author's line is not added to the tab: nothing to count.
	if not base or base.chatMessages[#base.chatMessages] ~= message then
		return
	end
	local stream = View.streamOf(message)
	local shown = nil
	if s.on and not faded() and chat.chatText and chat.chatText.tabID == tabID then
		shown = s.active
	end
	if s.on then
		Tabs.note(s.unread, tabID, stream, Mentions.mentions(message), shown)
	end
	-- Who whispered you is kept whatever the layout, so the list is the same
	-- when the strip is turned on (a few names, newest last).
	if stream == "whisper" then
		local author = message:getAuthor()
		local player = getPlayer()
		if
			author
			and author ~= ""
			and not message:isServerAlert()
			and not (player and player:getUsername() == author)
		then
			local seen = shown == "whisper" or shown == Tabs.ALL
			Tabs.heardFrom(s.partners, author, getTimestampMs(), seen, message:getText())
			s.partnersVersion = s.partnersVersion + 1
			s.hasUnseenPartners = not seen
		end
	end
end

-- Whether the destination has changed since the last frame the player saw
-- (a Tab and an Enter in one batch of keys): an Enter then must not send, as
-- what is on screen is not where the line would go. The draft is kept, and
-- the next Enter, after a frame, sends.
function StreamTabs.destinationUnseen()
	return s ~= nil and s.on and s.drawnStream ~= nil and Port.composition().stream ~= s.drawnStream
end

-- Attaching -----------------------------------------------------------------

-- Before the composer attaches, so the strip is placed before the composer
-- sizes the text panel from where it starts. onPicked(id) moves the keyboard
-- on after a click, setChipHidden(bool) tells the composer whether a stream
-- tab stands in for its stream box, onMore opens the conversations window, and
-- saveOrder(order) and saveShown({ [id] = bool }) store the right-click menu's
-- choices in the settings, and isFaded() says whether the chat is hidden or
-- faded (nothing in it read).
function StreamTabs.attach(chat, hooks)
	if s and s.chat == chat then
		return
	end
	s = {
		chat = chat,
		on = false,
		follow = false,
		enabled = {},
		version = 0,
		active = Tabs.ALL,
		unread = Tabs.unread(),
		partners = Tabs.partners(),
		partnersVersion = 0,
		fits = {},
		fitCount = 0,
		order = Tabs.ORDER,
		counts = {},
		mentioned = {},
		prefixW = {},
		heldSince = 0,
		shiftedText = 0,
		shiftedPanel = 0,
		onPicked = hooks.onPicked,
		composer = hooks.setChipHidden,
		onMore = hooks.onMore,
		saveOrder = hooks.saveOrder,
		saveShown = hooks.saveShown,
		isFaded = hooks.isFaded,
	}
	local widget = StreamTabs:new(rowHeight())
	widget:initialise()
	widget:instantiate()
	widget:setVisible(false)
	chat:addChild(widget)
	s.widget = widget
	local prerender = chat.prerender
	chat.prerender = function(self)
		prerender(self)
		reflow(true)
	end
	View.install()
	if not hooked then
		hooked = true
		Events.OnAddMessage.Add(onMessage)
		-- The game replaces its tabs when the chat is set up again, without saying so.
		Events.OnChatWindowInit.Add(function()
			if s then
				View.prune(s.chat)
			end
		end)
		-- The moment the stream changes the strip and view follow, before the next frame.
		Port.onChange(function(what)
			if s and s.on and what == "composition" and Port.composition().stream ~= s.lastStream then
				reflow(false)
			end
		end)
	end
end

-- Apply the settings. `on` is whether the layout is the stream tabs; `order`
-- is every tab id once, left to right.
function StreamTabs.configure(on, follow, enabled, order)
	if not s then
		return
	end
	s.follow = follow == true
	order = order or Tabs.ORDER
	local changed = false
	for i, id in ipairs(Tabs.ORDER) do
		if (enabled or {})[id] ~= s.enabled[id] or order[i] ~= s.order[i] then
			changed = true
		end
	end
	if changed then
		s.enabled, s.order = enabled or {}, order
		s.version = s.version + 1
	end
	if on == s.on then
		return
	end
	s.on = on
	if on then
		-- Laid out at once (strip, view and composer row), not on the next frame.
		s.active, s.entering = Tabs.ALL, true
		s.drawnStream = Port.ready() and Port.composition().stream or nil
		s.placeKey, s.chipsKey = nil, nil
		reflow(false)
		return
	end
	-- Leaving the layout: the game's own text and tab bar come back as they were.
	local chat = s.chat
	View.clear(chat)
	shift(chat, 0)
	s.widget:setVisible(false)
	s.chips, s.place, s.list, s.listStreams = nil, nil, nil, nil
	s.unread, s.drawnStream = Tabs.unread(), nil
	if s.composer then
		s.composer(false)
	end
end

-- The connection ended: nothing of this session is kept.
function StreamTabs.reset()
	if not s then
		return
	end
	View.reset(s.chat)
	s.unread, s.partners = Tabs.unread(), Tabs.partners()
	s.partnersVersion, s.hasUnseenPartners, s.drawnStream = 0, false, nil
	s.active, s.lastStream, s.list, s.listStreams = Tabs.ALL, nil, nil, nil
	s.entering = s.on
end

-- Lab and unit tests only (nothing in the mod calls it): the strip's state.
function StreamTabs.state()
	return s
end

return StreamTabs
