#!/usr/bin/env python3
# Draws workshop/preview.png (run: python3 workshop/preview.py workshop/preview.png): BetterChat's Workshop preview (256x256), in the
# Midnight theme palette: a chat window with a stream chip, a quoted name box
# and message lines, under the title.
import sys
from PIL import Image, ImageDraw, ImageFont
out = sys.argv[1]
S = 4  # supersample, then downscale for clean edges
W = 256 * S
BG = (13, 18, 31); PANEL = (20, 27, 45); CARD = (26, 35, 58); BORDER = (52, 70, 112)
TEXT = (229, 236, 255); DIM = (153, 168, 204); ACCENT = (122, 168, 255)
GOOD = (115, 217, 166); WARN = (255, 199, 102); PINK = (255, 115, 128)
bold = "/usr/share/fonts/noto/NotoSans-Bold.ttf"
reg = "/usr/share/fonts/noto/NotoSans-Regular.ttf"
img = Image.new("RGB", (W, W), BG)
d = ImageDraw.Draw(img)
f = lambda path, px: ImageFont.truetype(path, px * S)
def r(x0, y0, x1, y1, rad, fill, outline=None, width=1):
    d.rounded_rectangle([x0 * S, y0 * S, x1 * S, y1 * S], radius=rad * S, fill=fill, outline=outline, width=width * S)
def t(x, y, s, font, fill, anchor="la"):
    d.text((x * S, y * S), s, font=font, fill=fill, anchor=anchor)
# Title
t(128, 30, "BetterChat", f(bold, 34), TEXT, "mm")
t(128, 56, "chat that keeps your intent", f(reg, 12), DIM, "mm")
# Chat window
r(18, 74, 238, 238, 10, PANEL, BORDER, 2)
lines = [
    (GOOD, "[Say] ", "Mara: ", "anyone near Riverside?"),
    (ACCENT, "[All] ", "Bob Smith: ", "heading north"),
    (WARN, "@ ", "Kim: ", "Bob, bring the jack"),
]
y = 90
for col, tag, who, msg in lines:
    x = 28
    for part, colr, font in ((tag, col, f(bold, 11)), (who, TEXT, f(bold, 11)), (msg, DIM, f(reg, 11))):
        t(x, y, part, font, colr)
        x += d.textlength(part, font=font) / S
    y += 22
# Composer: stream chip, quoted name box, message box with a caret
r(28, 172, 228, 228, 8, CARD, BORDER, 1)
r(36, 186, 90, 214, 6, (40, 36, 70), PINK, 2)
t(63, 200, "Whisper", f(bold, 10), PINK, "mm")
r(95, 186, 159, 214, 6, (12, 17, 30), BORDER, 1)
t(127, 200, "\u201cBob Smith\u201d", f(bold, 10), TEXT, "mm")
r(164, 186, 220, 214, 6, (12, 17, 30), ACCENT, 1)
msg_font = f(reg, 10)
t(170, 200, "on it", msg_font, TEXT, "lm")
cx = 170 + d.textlength("on it", font=msg_font) / S + 2
d.line([(cx * S, 192 * S), (cx * S, 208 * S)], fill=ACCENT, width=2 * S)
img = img.resize((256, 256), Image.LANCZOS)
img.save(out, optimize=True)
print("wrote", out, img.size)
