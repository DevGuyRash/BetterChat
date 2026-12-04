-- BetterChat themes: one table of design tokens per theme. Every widget reads
-- colours from here, never literals, so a theme is a complete look.
local Theme = {}

local function rgba(r, g, b, a)
	return { r = r, g = g, b = b, a = a or 1 }
end

-- Stream accents: the game's own chat colours (zombie.chat.defaultChats:
-- Shout 255,51,51, Whisper 85,26,139, All 255,165,0, Faction and Safehouse the
-- game's dark and light green, Radio light grey, Server 0,128,255), lightened
-- only as far as text needs to read at 4.5:1 on every theme's boxes, menus and
-- highlights (tests/unit/test_theme.lua). So the stream box, the menu and the
-- tabs name a stream in the colour its lines arrive in. Say and Admin lines are
-- white in the game, so those two take each theme's text colour.
local STREAMS = {
	shout = rgba(1.00, 0.52, 0.48),
	whisper = rgba(0.80, 0.62, 1.00),
	faction = rgba(0.42, 0.82, 0.40),
	safehouse = rgba(0.66, 0.92, 0.52),
	general = rgba(1.00, 0.68, 0.22),
	radio = rgba(0.74, 0.74, 0.74),
	server = rgba(0.46, 0.71, 1.00),
}

-- Every theme is the game's own dark glass with one identity colour (`accent`)
-- for focus, selection and the active tab. The panel stays dark because message
-- text arrives in the server's colours. The chat window keeps the opacity the
-- player set in its own menu (only the panel's colour comes from here), and
-- the boxes and menus use the chat's font size, so neither is a theme choice
-- (`font` is only the fallback for a chat without that setting).
-- The boxes match the game's message box, whose frame no theme can recolour:
-- a near-black fill and a dim border. `frameEntry` draws the theme's border
-- over that frame where the game's would not match (High contrast).
Theme.order = { "vanilla", "midnight", "terminal", "campfire", "contrast" }

local function theme(t)
	t.font = UIFont.Small
	t.streams = { say = t.text, admin = t.text }
	for k, v in pairs(STREAMS) do
		t.streams[k] = v
	end
	return t
end

Theme.themes = {
	-- The game's windows: black glass, grey hairlines, white text.
	vanilla = theme({
		id = "vanilla",
		name = "Vanilla",
		panel = rgba(0, 0, 0, 0.85),
		border = rgba(0.40, 0.40, 0.40, 0.90),
		text = rgba(1, 1, 1),
		dim = rgba(0.78, 0.78, 0.78),
		faint = rgba(0.64, 0.64, 0.64),
		accent = rgba(0.85, 0.85, 0.85),
		input = rgba(0.035, 0.035, 0.035),
		inputBorder = rgba(0.17, 0.17, 0.17),
		inputFocus = rgba(0.70, 0.70, 0.70),
		hover = rgba(1, 1, 1, 0.08),
		selected = rgba(1, 1, 1, 0.16),
		menu = rgba(0.08, 0.08, 0.08, 0.96),
		good = rgba(0.50, 0.88, 0.50),
		warn = rgba(1.00, 0.78, 0.30),
		bad = rgba(1.00, 0.45, 0.42),
		mention = rgba(1.00, 0.85, 0.30, 0.22),
	}),
	-- Moonlight: blue-black glass, slate edges, a cold blue accent.
	midnight = theme({
		id = "midnight",
		name = "Midnight",
		panel = rgba(0.03, 0.04, 0.075, 0.90),
		border = rgba(0.30, 0.36, 0.50, 0.90),
		text = rgba(0.90, 0.93, 0.98),
		dim = rgba(0.72, 0.77, 0.88),
		faint = rgba(0.60, 0.66, 0.78),
		accent = rgba(0.56, 0.72, 1.00),
		input = rgba(0.04, 0.045, 0.06),
		inputBorder = rgba(0.16, 0.18, 0.24),
		inputFocus = rgba(0.56, 0.72, 1.00, 0.90),
		hover = rgba(0.56, 0.72, 1.00, 0.10),
		selected = rgba(0.56, 0.72, 1.00, 0.22),
		menu = rgba(0.06, 0.075, 0.12, 0.96),
		good = rgba(0.50, 0.88, 0.66),
		warn = rgba(1.00, 0.80, 0.40),
		bad = rgba(1.00, 0.50, 0.52),
		mention = rgba(0.56, 0.72, 1.00, 0.22),
	}),
	-- A green screen's glow kept to the accent and a faint tint: the chat's
	-- lines keep the server's colours and the chat's font, so an all-green,
	-- monospace look could not be carried through the window.
	terminal = theme({
		id = "terminal",
		name = "Terminal",
		panel = rgba(0.01, 0.03, 0.015, 0.90),
		border = rgba(0.22, 0.40, 0.26, 0.90),
		text = rgba(0.82, 0.97, 0.84),
		dim = rgba(0.62, 0.84, 0.65),
		faint = rgba(0.50, 0.72, 0.54),
		accent = rgba(0.36, 0.96, 0.50),
		input = rgba(0.03, 0.045, 0.035),
		inputBorder = rgba(0.14, 0.22, 0.16),
		inputFocus = rgba(0.36, 0.96, 0.50, 0.85),
		hover = rgba(0.36, 0.96, 0.50, 0.08),
		selected = rgba(0.36, 0.96, 0.50, 0.18),
		menu = rgba(0.03, 0.07, 0.04, 0.96),
		good = rgba(0.36, 0.96, 0.50),
		warn = rgba(1.00, 0.84, 0.36),
		bad = rgba(1.00, 0.48, 0.44),
		mention = rgba(0.36, 0.96, 0.50, 0.18),
	}),
	-- Firelight: warm brown-black glass, ember edges, an amber accent.
	campfire = theme({
		id = "campfire",
		name = "Campfire",
		panel = rgba(0.07, 0.045, 0.025, 0.90),
		border = rgba(0.45, 0.32, 0.20, 0.90),
		text = rgba(1.00, 0.94, 0.86),
		dim = rgba(0.88, 0.77, 0.64),
		faint = rgba(0.76, 0.64, 0.50),
		accent = rgba(1.00, 0.66, 0.28),
		input = rgba(0.05, 0.04, 0.035),
		inputBorder = rgba(0.22, 0.16, 0.11),
		inputFocus = rgba(1.00, 0.66, 0.28, 0.85),
		hover = rgba(1.00, 0.66, 0.28, 0.09),
		selected = rgba(1.00, 0.66, 0.28, 0.20),
		menu = rgba(0.11, 0.075, 0.045, 0.96),
		good = rgba(0.60, 0.88, 0.48),
		warn = rgba(1.00, 0.80, 0.38),
		bad = rgba(1.00, 0.50, 0.42),
		mention = rgba(1.00, 0.66, 0.28, 0.22),
	}),
	-- Solid black, white edges, yellow focus. The selection is a light tint, not
	-- a yellow fill, so coloured stream names stay readable on it.
	contrast = theme({
		id = "contrast",
		name = "High contrast",
		frameEntry = true,
		panel = rgba(0, 0, 0, 1),
		border = rgba(1, 1, 1, 1),
		text = rgba(1, 1, 1),
		dim = rgba(0.92, 0.92, 0.92),
		faint = rgba(0.82, 0.82, 0.82),
		accent = rgba(1, 0.88, 0),
		input = rgba(0, 0, 0),
		inputBorder = rgba(0.85, 0.85, 0.85),
		inputFocus = rgba(1, 0.88, 0),
		hover = rgba(1, 1, 1, 0.10),
		selected = rgba(1, 0.88, 0, 0.16),
		menu = rgba(0, 0, 0, 1),
		good = rgba(0.45, 1, 0.45),
		warn = rgba(1, 0.88, 0),
		bad = rgba(1, 0.50, 0.46),
		mention = rgba(1, 0.88, 0, 0.35),
	}),
}

local current = Theme.themes.vanilla
local listeners = {}

function Theme.get()
	return current
end

function Theme.id()
	return current.id
end

-- Selecting an unknown id keeps the current theme rather than guessing.
function Theme.select(id)
	local nextTheme = Theme.themes[id]
	if not nextTheme or nextTheme == current then
		return false
	end
	current = nextTheme
	for i = 1, #listeners do
		listeners[i](current)
	end
	return true
end

function Theme.onChange(fn)
	listeners[#listeners + 1] = fn
end

-- Accent for a stream name; unknown streams use the theme's dim colour so an
-- unclassified stream never borrows another stream's identity.
-- The game calls the shout stream "yell"; both names share one accent.
local ALIASES = { yell = "shout" }

function Theme.stream(name)
	return current.streams[ALIASES[name] or name] or current.dim
end

-- Rich-text colour tag for ISRichTextPanel lines.
function Theme.rgbTag(c)
	return string.format("<RGB:%.2f,%.2f,%.2f>", c.r, c.g, c.b)
end

return Theme
