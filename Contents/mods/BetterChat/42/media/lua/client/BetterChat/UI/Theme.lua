-- BetterChat themes: one table of design tokens per theme. Every widget reads
-- colours and fonts from here, never literals, so a theme is a complete look.
local Theme = {}

local function rgba(r, g, b, a)
    return { r = r, g = g, b = b, a = a or 1 }
end

-- Stream accents. Shared by most themes so a stream keeps its identity when
-- the player switches looks; a theme may override any of them.
local STREAMS = {
    say = rgba(0.93, 0.93, 0.93),
    shout = rgba(1.00, 0.55, 0.30),
    whisper = rgba(0.86, 0.60, 1.00),
    faction = rgba(0.45, 0.85, 0.50),
    safehouse = rgba(0.95, 0.80, 0.35),
    general = rgba(0.50, 0.78, 1.00),
    admin = rgba(1.00, 0.40, 0.40),
    radio = rgba(0.65, 0.85, 0.80),
    server = rgba(1.00, 0.85, 0.45),
}

local function streams(overrides)
    local t = {}
    for k, v in pairs(STREAMS) do t[k] = v end
    if overrides then
        for k, v in pairs(overrides) do t[k] = v end
    end
    return t
end

Theme.order = { "vanilla", "midnight", "terminal", "parchment", "contrast" }

Theme.themes = {
    vanilla = {
        id = "vanilla",
        name = "Vanilla",
        font = UIFont.Small,
        panel = rgba(0, 0, 0, 0.85),
        border = rgba(1, 1, 1, 0.15),
        text = rgba(1, 1, 1),
        dim = rgba(0.70, 0.70, 0.70),
        faint = rgba(0.45, 0.45, 0.45),
        accent = rgba(0.85, 0.85, 0.85),
        input = rgba(0, 0, 0, 0.5),
        inputBorder = rgba(1, 1, 1, 0.12),
        inputFocus = rgba(1, 1, 1, 0.45),
        hover = rgba(1, 1, 1, 0.10),
        selected = rgba(1, 1, 1, 0.18),
        menu = rgba(0.06, 0.06, 0.06, 0.96),
        good = rgba(0.45, 0.85, 0.50),
        warn = rgba(1.00, 0.75, 0.30),
        bad = rgba(1.00, 0.40, 0.40),
        mention = rgba(1.00, 0.85, 0.30, 0.22),
        streams = streams(),
    },
    midnight = {
        id = "midnight",
        name = "Midnight",
        font = UIFont.Small,
        panel = rgba(0.05, 0.07, 0.12, 0.90),
        border = rgba(0.35, 0.50, 0.85, 0.35),
        text = rgba(0.90, 0.93, 1.00),
        dim = rgba(0.60, 0.66, 0.80),
        faint = rgba(0.38, 0.43, 0.56),
        accent = rgba(0.48, 0.66, 1.00),
        input = rgba(0.08, 0.11, 0.19, 0.95),
        inputBorder = rgba(0.35, 0.50, 0.85, 0.30),
        inputFocus = rgba(0.48, 0.66, 1.00, 0.85),
        hover = rgba(0.48, 0.66, 1.00, 0.14),
        selected = rgba(0.48, 0.66, 1.00, 0.26),
        menu = rgba(0.06, 0.08, 0.14, 0.98),
        good = rgba(0.45, 0.85, 0.65),
        warn = rgba(1.00, 0.78, 0.40),
        bad = rgba(1.00, 0.45, 0.50),
        mention = rgba(0.48, 0.66, 1.00, 0.22),
        streams = streams({ say = rgba(0.90, 0.93, 1.00) }),
    },
    terminal = {
        id = "terminal",
        name = "Terminal",
        font = UIFont.Code,
        panel = rgba(0.00, 0.02, 0.00, 0.90),
        border = rgba(0.20, 0.90, 0.35, 0.35),
        text = rgba(0.62, 1.00, 0.66),
        dim = rgba(0.40, 0.75, 0.45),
        faint = rgba(0.22, 0.45, 0.26),
        accent = rgba(0.30, 1.00, 0.45),
        input = rgba(0.00, 0.05, 0.01, 0.95),
        inputBorder = rgba(0.20, 0.90, 0.35, 0.30),
        inputFocus = rgba(0.30, 1.00, 0.45, 0.85),
        hover = rgba(0.30, 1.00, 0.45, 0.12),
        selected = rgba(0.30, 1.00, 0.45, 0.24),
        menu = rgba(0.00, 0.04, 0.01, 0.98),
        good = rgba(0.30, 1.00, 0.45),
        warn = rgba(1.00, 0.85, 0.30),
        bad = rgba(1.00, 0.35, 0.35),
        mention = rgba(0.30, 1.00, 0.45, 0.18),
        streams = streams({
            say = rgba(0.62, 1.00, 0.66),
            general = rgba(0.45, 0.90, 1.00),
            whisper = rgba(0.90, 0.75, 1.00),
        }),
    },
    parchment = {
        id = "parchment",
        name = "Parchment",
        font = UIFont.Small,
        panel = rgba(0.93, 0.88, 0.76, 0.92),
        border = rgba(0.45, 0.33, 0.20, 0.55),
        text = rgba(0.20, 0.14, 0.08),
        dim = rgba(0.42, 0.33, 0.22),
        faint = rgba(0.62, 0.53, 0.40),
        accent = rgba(0.55, 0.25, 0.10),
        input = rgba(0.98, 0.95, 0.86, 0.95),
        inputBorder = rgba(0.45, 0.33, 0.20, 0.40),
        inputFocus = rgba(0.55, 0.25, 0.10, 0.85),
        hover = rgba(0.55, 0.25, 0.10, 0.10),
        selected = rgba(0.55, 0.25, 0.10, 0.20),
        menu = rgba(0.96, 0.92, 0.82, 0.98),
        good = rgba(0.15, 0.45, 0.20),
        warn = rgba(0.65, 0.40, 0.05),
        bad = rgba(0.70, 0.15, 0.10),
        mention = rgba(0.85, 0.55, 0.10, 0.25),
        streams = streams({
            say = rgba(0.20, 0.14, 0.08),
            shout = rgba(0.70, 0.30, 0.05),
            whisper = rgba(0.45, 0.20, 0.55),
            faction = rgba(0.15, 0.45, 0.20),
            safehouse = rgba(0.55, 0.40, 0.00),
            general = rgba(0.10, 0.30, 0.60),
            admin = rgba(0.70, 0.10, 0.10),
            radio = rgba(0.10, 0.40, 0.40),
            server = rgba(0.55, 0.35, 0.00),
        }),
    },
    contrast = {
        id = "contrast",
        name = "High contrast",
        font = UIFont.Medium,
        panel = rgba(0, 0, 0, 1),
        border = rgba(1, 1, 1, 1),
        text = rgba(1, 1, 1),
        dim = rgba(0.90, 0.90, 0.90),
        faint = rgba(0.75, 0.75, 0.75),
        accent = rgba(1, 0.90, 0),
        input = rgba(0, 0, 0, 1),
        inputBorder = rgba(1, 1, 1, 0.8),
        inputFocus = rgba(1, 0.90, 0, 1),
        hover = rgba(1, 0.90, 0, 0.25),
        selected = rgba(1, 0.90, 0, 0.45),
        menu = rgba(0, 0, 0, 1),
        good = rgba(0.30, 1, 0.30),
        warn = rgba(1, 0.90, 0),
        bad = rgba(1, 0.30, 0.30),
        mention = rgba(1, 0.90, 0, 0.35),
        streams = streams({
            say = rgba(1, 1, 1),
            shout = rgba(1, 0.60, 0.20),
            whisper = rgba(1, 0.55, 1),
            faction = rgba(0.30, 1, 0.30),
            safehouse = rgba(1, 0.90, 0),
            general = rgba(0.40, 0.85, 1),
        }),
    },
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
    if not nextTheme or nextTheme == current then return false end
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
function Theme.stream(name)
    return current.streams[name] or current.dim
end

-- Rich-text colour tag for ISRichTextPanel lines.
function Theme.rgbTag(c)
    return string.format("<RGB:%.2f,%.2f,%.2f>", c.r, c.g, c.b)
end

return Theme
