"""Render the bar's trunk strip from the grown sidebar art, as SidebarTrunk.qml
and BarWrapper.qml composite it.

Usage: guix shell python python-pillow python-numpy -- python3 -I trunk.py SIDEBAR.png OUT.png
"""
import sys

import numpy as np
from PIL import Image

WIDTH, HEIGHT = 60, 1440
CONTENT_X = 2
TRUNK_WIDTH = (WIDTH + 4) * 5.6
TRUNK_X = CONTENT_X + WIDTH / 2 - TRUNK_WIDTH * 0.265
FRAME = np.array([14, 15, 19]) / 255
BRIGHTNESS, SATURATION = -0.16, -0.35

source = Image.open(sys.argv[1]).convert("RGBA")
split = round(HEIGHT * 0.91)
trunk = Image.new("RGBA", (round(TRUNK_WIDTH), HEIGHT))
for box, top, bottom in (((0, 0, 724, 1800), 0, split), ((0, 1800, 724, 2172), split, HEIGHT)):
    trunk.paste(source.crop(box).resize((trunk.width, bottom - top), Image.LANCZOS), (0, top))
art = np.asarray(trunk, float)[:, round(-TRUNK_X):round(-TRUNK_X) + WIDTH] / 255
rgb, alpha = art[..., :3], art[..., 3:]
rgb = rgb + BRIGHTNESS
gray = (rgb * [0.2126, 0.7152, 0.0722]).sum(-1, keepdims=True)
rgb = np.clip(gray + (rgb - gray) * (1 + SATURATION), 0, 1)
out = rgb * alpha + FRAME * (1 - alpha)

at = (np.arange(WIDTH) + 0.5 - (CONTENT_X - 4)) / (WIDTH + 8)
shade = np.interp(at, [0, 0.28, 0.5, 0.72, 1], [0, 0.3, 0.44, 0.3, 0])[None, :, None]
out = out * (1 - shade) + np.array([0.035, 0.027, 0.021]) * shade
Image.fromarray((out * 255).round().astype(np.uint8)).save(sys.argv[2], optimize=True)
