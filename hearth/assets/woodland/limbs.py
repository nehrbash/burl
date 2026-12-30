"""Cut the painted limbs and arch off their magenta ground for the window switcher.

Writes limb-N.png and arch.png, each with its -growth.png, beside this file, and prints each
limb's twig ends for TWIGS in ../../shaders/limb.wgsl.

Usage: guix shell python python-pillow python-numpy python-scipy python-scikit-image -- \
           python3 -I limbs.py LIMB... ARCH
"""
import math
import pathlib
import sys

import numpy as np
from PIL import Image
from scipy import ndimage
from skimage.graph import MCP_Geometric
from skimage.morphology import skeletonize

HERE = pathlib.Path(__file__).parent
SIZE = (1942, 809)
MAP = (512, 213)
SPINE = 0.55
# How much of a limb's own bends to take out: the windows sit along its middle.
STRAIGHTEN = 0.8
TWIGS = 44
ARCH = (3200, 1800)
ARCH_MAP = (800, 450)


def cut_out(path):
    """The picture without its ground, premultiplied, as floats."""
    rgb = np.asarray(Image.open(path).convert("RGB"), float) / 255
    ground = np.minimum(rgb[..., 0], rgb[..., 2]) - rgb[..., 1]
    alpha = 1 - np.clip((ground - 0.12) / 0.6, 0, 1)
    paint = rgb - (1 - alpha[..., None]) * np.array([1, 0, 1])
    excess = np.clip(np.minimum(paint[..., 0], paint[..., 2]) - paint[..., 1], 0, None)
    paint[..., 0] -= excess
    paint[..., 2] -= excess
    # What ground is left in the soft edges shows as red on the thin twigs.
    edge = ndimage.minimum_filter(alpha, 7) < 0.98
    paint[..., 0] = np.where(edge, np.minimum(paint[..., 0], 1.5 * np.clip(paint[..., 1], 0, None)), paint[..., 0])
    return np.dstack([np.clip(paint, 0, alpha[..., None]), alpha])


def resize(image, size):
    bands = [Image.fromarray(image[..., i].astype(np.float32)).resize(size, Image.LANCZOS) for i in range(4)]
    out = np.clip(np.dstack([np.asarray(band, float) for band in bands]), 0, 1)
    out[..., :3] = np.minimum(out[..., :3], out[..., 3:])
    return out


def save(image, path):
    alpha = image[..., 3:]
    rgb = np.where(alpha > 0.002, image[..., :3] / np.maximum(alpha, 0.002), 0)
    pixels = np.dstack([np.clip(rgb, 0, 1), alpha])
    Image.fromarray((pixels * 255).round().astype(np.uint8)).save(path, optimize=True)


def largest(mask):
    labels, count = ndimage.label(mask)
    return labels == 1 + int(np.argmax(ndimage.sum(mask, labels, range(1, count + 1))))


def straighten(image):
    """The limb with its thickest part near SPINE all the way along."""
    height, width = image.shape[:2]
    thick = ndimage.gaussian_filter(ndimage.distance_transform_edt(image[..., 3] > 0.5), (6, 12))
    middle, at = np.zeros(width), int(thick[:, 0].argmax())
    for x in range(width):
        low = max(0, at - 9)
        at = low + int(thick[low:at + 10, x].argmax())
        middle[x] = at
    middle = ndimage.gaussian_filter1d(middle, 45, mode="nearest")
    shift = STRAIGHTEN * (middle - SPINE * height) + (1 - STRAIGHTEN) * (middle.mean() - SPINE * height)
    rows, columns = np.mgrid[:height, :width]
    return np.dstack([ndimage.map_coordinates(image[..., i], [rows + shift, columns], order=1)
                      for i in range(4)])


def growth(alpha, size=MAP):
    """How far along the wood each part is from the trunk, carried out past its edges."""
    small = np.asarray(Image.fromarray(alpha.astype(np.float32)).resize(size, Image.BOX))
    wood = largest(small > 0.25)
    far = MCP_Geometric(np.where(wood, 1.0, 1e4)).find_costs([(y, 0) for y in np.where(wood[:, 0])[0]])[0]
    far = np.where(wood, far, 0) / far[wood].max()
    nearest = ndimage.distance_transform_edt(~wood, return_distances=False, return_indices=True)
    return far[tuple(nearest)]


def ease(low, high, x):
    t = np.clip((x - low) / (high - low), 0, 1)
    return t * t * (3 - 2 * t)


def raise_lead(image):
    """The arch with its run from the trunk lifted clear of the windows under it, and slimmer."""
    height, width = image.shape[:2]
    rows, columns = np.mgrid[:height, :width]
    x = np.arange(width) / width
    solid = ndimage.uniform_filter(image[: height // 2, :, 3], 41)
    middle = (solid * np.arange(height // 2)[:, None]).sum(0) / np.maximum(solid.sum(0), 1e-6)
    middle = ndimage.gaussian_filter1d(middle, width / 14, mode="nearest") / height
    lead = 1 - ease(0.42, 0.68, x)
    wanted = middle + lead * (0.066 + 0.085 * np.exp(-x / 0.12) - middle)
    slim = 1 - 0.42 * lead
    y = rows / height
    # The arch's tip, from halfway down, stays where it is; nothing is drawn above it.
    source = middle + (y - wanted) / slim
    source = np.where((lead > 0) & (y < 0.5), np.where(source < 0.5, source, -1), y)
    shift = source - y
    return np.dstack([ndimage.map_coordinates(image[..., i], [rows + shift * height, columns], order=1)
                      for i in range(4)])


def twig_ends(alpha):
    mask = largest(np.asarray(Image.fromarray(alpha.astype(np.float32)).resize((971, 404))) > 0.5)
    height, width = mask.shape
    line = skeletonize(mask)
    near = ndimage.convolve(line.astype(int), np.ones((3, 3), int), mode="constant")
    found = []
    for y, x in zip(*np.where(line & (near == 2))):
        if x < 0.2 * width:
            continue
        path = [(x, y)]
        while len(path) < 13:
            cx, cy = path[-1]
            step = [(cx + i, cy + j) for i in (-1, 0, 1) for j in (-1, 0, 1)
                    if 0 <= cx + i < width and 0 <= cy + j < height and line[cy + j, cx + i]
                    and (cx + i, cy + j) not in path]
            if not step:
                break
            path.append(step[0])
        if len(path) > 8:
            found.append((x / width, y / height, math.atan2(y - path[-1][1], x - path[-1][0])))
    found.sort(key=lambda end: end[1])
    return [found[i * len(found) // TWIGS] for i in range(TWIGS)] if len(found) > TWIGS else found


for number, path in enumerate(sys.argv[1:-1], 2):
    limb = straighten(resize(cut_out(path), SIZE))
    save(limb, HERE / f"limb-{number}.png")
    grown = growth(limb[..., 3])
    Image.fromarray((grown * 255).round().astype(np.uint8)).convert("RGB").save(
        HERE / f"limb-{number}-growth.png", optimize=True)
    ends = twig_ends(limb[..., 3])
    ends += [(0, 0, 0)] * (TWIGS - len(ends))
    print(f"    // limb-{number}.png")
    for i in range(0, TWIGS, 3):
        print("    " + " ".join("vec3(%.3f, %.3f, %.2f)," % end for end in ends[i:i + 3]))

arch = raise_lead(resize(cut_out(sys.argv[-1]), ARCH))
save(arch, HERE / "arch.png")
Image.fromarray((growth(arch[..., 3], ARCH_MAP) * 255).round().astype(np.uint8)).convert("RGB").save(
    HERE / "arch-growth.png", optimize=True)
