-- The stream-tabs layout: a strip of tabs above the chat text, Everything and
-- one tab per stream the player can use, over the same composition as every
-- other layout.
--
--   [Everything] [Say] [Shout] [Whisper*] [All] ...      * a dot: unseen lines
--   (Whisper tab only)  ["Bob"] [Alice*] [...]            recent conversations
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

-- Room kept in every tab for the "@" of a mention, so a mention never cuts a label.
local function mentionWidth()
	local f = font()
	if s.mentionFont ~= f then
		s.mentionFont, s.mentionW = f, measure("@ ")
	end
	return s.mentionW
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
	local id = shownTabID()
	for i, tab in ipairs(s.list) do
		local at = s.place and s.place[i]
		if at then
			local active = tab.id == s.active
			local accent = tab.id == Tabs.ALL and t.text or Theme.stream(tab.id)
			local hot = inside and mouseY >= 0 and mouseY < h and mouseX >= at.x and mouseX < at.x + at.w
			if active then
				Draw.fill(self, at.x, 0, at.w, h - 1, t.selected)
				Draw.fill(self, at.x, h - 2, at.w, 2, accent)
			elseif hot then
				Draw.fill(self, at.x, 0, at.w, h - 1, t.hover)
			end
			local n, mention = Tabs.unseen(s.unread, id, tab.id)
			local room = at.w - PAD * 2 - DOT
			local x = at.x + PAD
			if n > 0 and mention then
				Draw.text(self, "@", x, ty, t.warn, f)
				local w = mentionWidth()
				x, room = x + w, room - w
			end
			local c = active and accent or t.dim
			Draw.text(self, fitted(tab.label, math.max(8, room)), x, ty, c, f, (active or hot or n > 0) and 1 or 0.8)
			if n > 0 then
				drawDot(self, at.x + at.w - PAD - DOT + 3, math.floor((h - DOT) / 2), mention and t.warn or accent)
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
		local list = Tabs.list(streams, s.enabled, stream)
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
	for i, tab in ipairs(s.list) do
		widths[i] = measure(tab.label) + PAD * 2 + DOT + mentionWidth()
		if tab.id == s.active then
			index = i
		end
	end
	s.place = Tabs.place(widths, width, GAP, index)
	s.placeKey = { list = s.list, width = width, active = s.active, font = font() }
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
	if comp.stream ~= s.lastStream then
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
	placeTabs(width)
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
	-- Lines on show are seen. A hidden chat shows nothing.
	if chat:getIsVisible() and base then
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
	if s.on and chat:getIsVisible() and chat.chatText and chat.chatText.tabID == tabID then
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
-- tab stands in for its stream box, and onMore opens the conversations window.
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
		shiftedText = 0,
		shiftedPanel = 0,
		onPicked = hooks.onPicked,
		composer = hooks.setChipHidden,
		onMore = hooks.onMore,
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

-- Apply the settings. `on` is whether the layout is the stream tabs.
function StreamTabs.configure(on, follow, enabled)
	if not s then
		return
	end
	s.follow = follow == true
	local changed = false
	for _, id in ipairs({ "all", "say", "yell", "whisper", "faction", "safehouse", "general", "admin" }) do
		if (enabled or {})[id] ~= s.enabled[id] then
			changed = true
		end
	end
	if changed then
		s.enabled = enabled or {}
		s.version = s.version + 1
	end
	if on == s.on then
		return
	end
	s.on = on
	if on then
		s.active, s.lastStream = Tabs.ALL, Port.ready() and Port.composition().stream or nil
		s.drawnStream = s.lastStream
		s.placeKey, s.chipsKey = nil, nil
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
end

-- Lab and unit tests only (nothing in the mod calls it): the strip's state.
function StreamTabs.state()
	return s
end

return StreamTabs
