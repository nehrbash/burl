"""Crop each tarot card of deck.png to its figure for the workspace bar, in colour
for the active workspace and etched in gold for the others.

A whole card's frame, numeral and title turn to noise at the bar's size.
The cell size and column count must match bar.scm.

Usage: guix shell python python-pillow -- python3 -I cards.py deck.png cards.png cards-etched.png
"""
import sys

from PIL import Image, ImageDraw, ImageFilter, ImageOps

CELL = (88, 132)
COLUMNS = 5
RADIUS = 9
# Left, top and width of each crop in the deck, which is half as tall again as it is wide.
FIGURES = [(62, 58, 212), (388, 48, 212), (704, 46, 212), (1036, 104, 196), (1354, 86, 206),
           (64, 536, 204), (384, 590, 212), (706, 574, 208), (1036, 544, 208), (1354, 530, 206)]

deck = Image.open(sys.argv[1]).convert("RGB")
corners = Image.new("L", [4 * side for side in CELL])
ImageDraw.Draw(corners).rounded_rectangle((0, 0, *(4 * side - 1 for side in CELL)), 4 * RADIUS, 255)
corners = corners.resize(CELL, Image.LANCZOS)

sheet = Image.new("RGBA", (CELL[0] * COLUMNS, CELL[1] * 2))
for index, (left, top, width) in enumerate(FIGURES):
    card = deck.crop((left, top, left + width, top + width * 3 // 2)).resize(CELL, Image.LANCZOS)
    card = card.filter(ImageFilter.UnsharpMask(0.8, 60, 2))
    sheet.paste(card, (index % COLUMNS * CELL[0], index // COLUMNS * CELL[1]), corners)
sheet.save(sys.argv[2], optimize=True)

tone = sheet.convert("RGB").convert("L").point(lambda level: max(0, min(255, (level - 18) * 1.7)))
etched = ImageOps.colorize(tone, "#0e0a08", "#cca86b")
etched.putalpha(sheet.getchannel("A"))
etched.save(sys.argv[3], optimize=True)
