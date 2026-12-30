"""Render the bar's trunk strip and the full-width wallpaper overlay from the
grown sidebar art.

The overlay's offset and width in ../../settings.json must match ROOTS_X and
ROOTS_WIDTH.

Usage: guix shell python python-pillow python-numpy -- python3 -I trunk.py SIDEBAR.png STRIP.png ROOTS.png FOOT.png
"""
import math
import sys

import numpy as np
from PIL import Image, ImageFilter

WIDTH, HEIGHT = 60, 1440
STRIP_SCALE = 2
TRUNK_WIDTH = (WIDTH + 4) * 5.6
TRUNK_X = WIDTH / 2 - TRUNK_WIDTH * 0.265
BRIGHTNESS, SATURATION = -0.16, -0.35
SHADE = np.array([0.035, 0.027, 0.021])
ROOTS_SCALE = 2
# The screen border covers the roots outside the bar from its rounded corner down, so
# both pictures have faded into the border's colour by there.
SINK = (1310, 1402)
ROOTS_X = math.floor(TRUNK_X)
ROOTS_WIDTH = math.ceil(TRUNK_WIDTH)

source = Image.open(sys.argv[1]).convert("RGBA")


def behind_cards(x, amounts):
    """AMOUNTS from the bar's edges to its middle, at logical screen positions x."""
    at = (x + 4) / (WIDTH + 8)
    return np.interp(at, [0, 0.2, 0.5, 0.8, 1], amounts)[None, :, None]


def trunk_art(scale):
    height = HEIGHT * scale
    split = round(height * 0.91)
    trunk = Image.new("RGBA", (round(TRUNK_WIDTH * scale), height))
    for box, top, bottom in (((0, 0, 724, 1800), 0, split), ((0, 1800, 724, 2172), split, height)):
        trunk.paste(source.crop(box).resize((trunk.width, bottom - top), Image.LANCZOS), (0, top))
    alpha = np.asarray(trunk, float)[..., 3:] / 255
    # The painting is stretched here, which softens its furrows.
    crisp = trunk.convert("RGB").filter(ImageFilter.UnsharpMask(1.2 * scale, 80, 0))
    rgb = np.asarray(crisp, float) / 255 + BRIGHTNESS
    gray = (rgb * [0.2126, 0.7152, 0.0722]).sum(-1, keepdims=True)
    rgb = np.clip(gray + (rgb - gray) * (1 + SATURATION), 0, 1)
    return rgb, alpha


def sunk(scale):
    at = np.clip(((np.arange(HEIGHT * scale) + 0.5) / scale - SINK[0]) / (SINK[1] - SINK[0]), 0, 1)
    return (at * at * (3 - 2 * at))[:, None, None]


def shade_at(x):
    return behind_cards(x, [0, 0.45, 0.68, 0.45, 0])


def save(pixels, path):
    Image.fromarray((pixels * 255).round().astype(np.uint8)).save(path, optimize=True)


left, width = round(-TRUNK_X * STRIP_SCALE), WIDTH * STRIP_SCALE
rgb, alpha = (a[:, left:left + width] for a in trunk_art(STRIP_SCALE))
shade = shade_at((np.arange(width) + 0.5) / STRIP_SCALE)
save(np.concatenate((rgb * (1 - shade) + SHADE * shade, alpha * (1 - sunk(STRIP_SCALE))), -1), sys.argv[2])

rgb, alpha = trunk_art(ROOTS_SCALE)
width = ROOTS_WIDTH * ROOTS_SCALE
pad = ((0, 0), (0, width - alpha.shape[1]), (0, 0))
rgb, alpha = np.pad(rgb, pad), np.pad(alpha, pad)
shade = shade_at(ROOTS_X + (np.arange(width) + 0.5) / ROOTS_SCALE)
covered = shade + alpha * (1 - shade)
rgb = (SHADE * shade + rgb * alpha * (1 - shade)) / np.where(covered > 0, covered, 1)
save(np.concatenate((rgb, covered), -1), sys.argv[3])
save(np.concatenate((np.broadcast_to(SHADE, rgb.shape), covered * sunk(ROOTS_SCALE)), -1), sys.argv[4])
