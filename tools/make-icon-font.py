#!/usr/bin/env python3
"""Build fonts/OledCareIcon.ttf: one colour glyph at U+10E0D0, the OLED Care
3x3 grid with the bar button's spiral fade, for menus and notifications that
only take a font glyph.

Each square is a COLRv1 layer painted in the text's own colour (palette index
0xFFFF) at that square's alpha, so the icon follows any theme. Where colour
fonts aren't drawn, the plain grid outline shows instead.

usage: python3 tools/make-icon-font.py [OUT.ttf]   (needs fontTools)

The committed font was built with fontTools 4.69.1; other versions may lay
the tables out differently, so the bytes can differ while the glyph is the
same."""
import os
import sys
from fontTools.fontBuilder import FontBuilder
from fontTools.misc.timeTools import epoch_diff
from fontTools.pens.ttGlyphPen import TTGlyphPen
from fontTools.ttLib.tables import otTables as ot

CODEPOINT = 0x10E0D0            # Supplementary Private Use Area-B, unused by Nerd Fonts
SPIRAL = [0, 1, 2, 5, 8, 7, 6, 3, 4]                    # cells, top-left clockwise inward
FADE = [1.0, 0.9, 0.8, 0.7, 0.6, 0.5, 0.4, 0.3, 0.2]   # same as BarWidget.qml
FOREGROUND = 0xFFFF                                     # "the text colour"

# Same squares and line metrics as the Nerd Font 3x3 grid (md-apps, U+F003B)
# in JetBrainsMono Nerd Font, so the icon matches the icons beside it:
# 168-unit squares on a 250-unit pitch.
#
# The glyph is almost zero-width (2 units) with its ink centred on that
# advance. Qt (6.12) wraps a system colour font's advance past 1024 px, and
# Omarchy's menu centres icons by measuring them at 100x size, which put a
# normal-width glyph ~5 px off; 2 units never reach 1024 px. Exactly zero
# would be safer still, but Qt doesn't paint a zero-width colour glyph.
# Centred ink also sits in the middle of any box that centres by advance.
UPM, ADVANCE, BOTTOM, CELL, PITCH = 1000, 2, 26, 168, 250
LEFT = ADVANCE // 2 - (2 * PITCH + CELL) // 2
ASCENT, DESCENT = 1020, 300
BOX = 2 * PITCH + CELL

def square(pen, idx):
    row, col = divmod(idx, 3)
    x0 = LEFT + col * PITCH
    y0 = BOTTOM + (2 - row) * PITCH
    x1, y1 = x0 + CELL, y0 + CELL
    pen.moveTo((x0, y0)); pen.lineTo((x0, y1)); pen.lineTo((x1, y1)); pen.lineTo((x1, y0)); pen.closePath()

def full_bounds(pen):
    # Zero-area contours at the grid's corners: they paint nothing, but give
    # every layer the whole grid's box, as some renderers size a colour glyph
    # by its first layer.
    for (x, y), dy in (((LEFT, BOTTOM), 1), ((LEFT + BOX, BOTTOM + BOX), -1)):
        pen.moveTo((x, y)); pen.lineTo((x, y + dy)); pen.closePath()

glyphs = {".notdef": TTGlyphPen(None).glyph()}
pen = TTGlyphPen(None)
for i in range(9): square(pen, i)
glyphs["grid"] = pen.glyph()
for i in range(9):
    pen = TTGlyphPen(None); square(pen, i); full_bounds(pen); glyphs[f"sq{i}"] = pen.glyph()

order = [".notdef", "grid"] + [f"sq{i}" for i in range(9)]
fb = FontBuilder(UPM, isTTF=True)
fb.setupGlyphOrder(order)
fb.setupCharacterMap({CODEPOINT: "grid"})
fb.setupGlyf(glyphs)
fb.setupHorizontalMetrics({n: (600 if n == ".notdef" else ADVANCE, LEFT if n != ".notdef" else 0) for n in order})
fb.setupHorizontalHeader(ascent=ASCENT, descent=-DESCENT)
fb.setupNameTable({"familyName": "OledCareIcon", "styleName": "Regular"})
fb.setupOS2(sTypoAscender=ASCENT, sTypoDescender=-DESCENT, sTypoLineGap=0, usWinAscent=ASCENT, usWinDescent=DESCENT)
fb.setupPost()
layers = [{
    "Format": ot.PaintFormat.PaintGlyph,
    "Glyph": f"sq{c}",
    "Paint": {"Format": ot.PaintFormat.PaintSolid, "PaletteIndex": FOREGROUND, "Alpha": FADE[SPIRAL.index(c)]},
} for c in range(9)]
fb.setupCOLR({"grid": {"Format": ot.PaintFormat.PaintColrLayers, "Layers": layers}}, version=1)
fb.setupCPAL([[(1.0, 1.0, 1.0, 1.0)]])   # required alongside COLR; unused
out = sys.argv[1] if len(sys.argv) > 1 else "fonts/OledCareIcon.ttf"
# Fixed timestamps, so the same script always builds the same bytes
# (SOURCE_DATE_EPOCH overrides; the default is 2026-12-14).
stamp = int(os.environ.get("SOURCE_DATE_EPOCH", "1797206400")) - epoch_diff
fb.font["head"].created = fb.font["head"].modified = stamp
fb.font.recalcTimestamp = False
fb.save(out)
print(f"wrote {out} (U+{CODEPOINT:X})")
