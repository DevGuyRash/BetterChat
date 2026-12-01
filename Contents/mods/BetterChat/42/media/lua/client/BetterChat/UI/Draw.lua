-- Small drawing helpers shared by BetterChat widgets.
local Draw = {}

-- A downward caret (or upward, when `up`) built from horizontal rects, so it
-- renders the same with any font.
function Draw.caret(el, cx, cy, size, c, up)
    for i = 0, size - 1 do
        local w = (size - i) * 2 - 1
        local y = up and (cy + size - 1 - i) or (cy + i)
        el:drawRect(cx - (size - i) + 1, y, w, 1, c.a or 1, c.r, c.g, c.b)
    end
end

function Draw.fill(el, x, y, w, h, c, alpha)
    el:drawRect(x, y, w, h, alpha or c.a or 1, c.r, c.g, c.b)
end

function Draw.frame(el, x, y, w, h, c, alpha)
    el:drawRectBorder(x, y, w, h, alpha or c.a or 1, c.r, c.g, c.b)
end

function Draw.text(el, s, x, y, c, font, alpha)
    el:drawText(s, x, y, c.r, c.g, c.b, alpha or c.a or 1, font)
end

-- Trim `s` with an ellipsis so it fits `maxW` pixels.
function Draw.fit(font, s, maxW)
    local tm = getTextManager()
    if tm:MeasureStringX(font, s) <= maxW then return s end
    local ell = "..."
    local n = #s
    while n > 0 and tm:MeasureStringX(font, string.sub(s, 1, n) .. ell) > maxW do
        n = n - 1
    end
    return string.sub(s, 1, n) .. ell
end

return Draw
