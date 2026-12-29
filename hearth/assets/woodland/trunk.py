"""Render the bar's trunk strip and the full-width wallpaper overlay from the
grown sidebar art.

The overlay's offset and width in ../../settings.json must match ROOTS_X and
ROOTS_WIDTH.

Usage: guix shell python python-pillow python-numpy -- python3 -I trunk.py SIDEBAR.png STRIP.png ROOTS.png
"""
import math
import sys

import numpy as np
from PIL import Image, ImageFilter

WIDTH, HEIGHT = 60, 1440
STRIP_SCALE = 2
CONTENT_X = 2
TRUNK_WIDTH = (WIDTH + 4) * 5.6
TRUNK_X = CONTENT_X + WIDTH / 2 - TRUNK_WIDTH * 0.265
FRAME = np.array([14, 15, 19]) / 255
BRIGHTNESS, SATURATION = -0.16, -0.35
SHADE = np.array([0.035, 0.027, 0.021])
ROOTS_SCALE = 2
ROOTS_X = math.floor(TRUNK_X)
ROOTS_WIDTH = math.ceil(TRUNK_WIDTH)

source = Image.open(sys.argv[1]).convert("RGBA")


def behind_cards(x, amounts):
    """AMOUNTS from the bar's edges to its middle, at logical screen positions x."""
    at = (x - (CONTENT_X - 4)) / (WIDTH + 8)
    return np.interp(at, [0, 0.2, 0.5, 0.8, 1], amounts)[None, :, None]


def trunk_art(scale):
    height = HEIGHT * scale
    split = round(height * 0.91)
    trunk = Image.new("RGBA", (round(TRUNK_WIDTH * scale), height))
    for box, top, bottom in (((0, 0, 724, 1800), 0, split), ((0, 1800, 724, 2172), split, height)):
        trunk.paste(source.crop(box).resize((trunk.width, bottom - top), Image.LANCZOS), (0, top))
    art = np.asarray(trunk, float) / 255
    # Fine grain behind the carvings competes with them.
    smooth = np.asarray(trunk.filter(ImageFilter.GaussianBlur(2.5 * scale)), float) / 255
    soft = behind_cards(TRUNK_X + (np.arange(trunk.width) + 0.5) / scale, [0, 0.45, 0.6, 0.45, 0])
    rgb, alpha = art[..., :3], art[..., 3:]
    rgb = rgb * (1 - soft) + smooth[..., :3] * soft
    rgb = rgb + BRIGHTNESS
    gray = (rgb * [0.2126, 0.7152, 0.0722]).sum(-1, keepdims=True)
    return np.clip(gray + (rgb - gray) * (1 + SATURATION), 0, 1), alpha


def shade_at(x):
    return behind_cards(x, [0, 0.34, 0.46, 0.34, 0])


def save(pixels, path):
    Image.fromarray((pixels * 255).round().astype(np.uint8)).save(path, optimize=True)


left, width = round(-TRUNK_X * STRIP_SCALE), WIDTH * STRIP_SCALE
rgb, alpha = (a[:, left:left + width] for a in trunk_art(STRIP_SCALE))
out = rgb * alpha + FRAME * (1 - alpha)
shade = shade_at((np.arange(width) + 0.5) / STRIP_SCALE)
save(out * (1 - shade) + SHADE * shade, sys.argv[2])

rgb, alpha = trunk_art(ROOTS_SCALE)
width = ROOTS_WIDTH * ROOTS_SCALE
pad = ((0, 0), (0, width - alpha.shape[1]), (0, 0))
rgb, alpha = np.pad(rgb, pad), np.pad(alpha, pad)
shade = shade_at(ROOTS_X + (np.arange(width) + 0.5) / ROOTS_SCALE)
covered = shade + alpha * (1 - shade)
rgb = (SHADE * shade + rgb * alpha * (1 - shade)) / np.where(covered > 0, covered, 1)
save(np.concatenate((rgb, covered), -1), sys.argv[3])
