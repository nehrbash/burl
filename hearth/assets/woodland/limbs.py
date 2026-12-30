"""Cut the painted limbs, arch and sound trees off their magenta ground.

Writes limb-N.png and arch.png, each with its -growth.png, and sound-tree-SIDE.png with its
-map.png, -leaf.png and -leaf-map.png beside this file, and prints each limb's twig ends for TWIGS in ../../shaders/limb.wgsl.

Usage: guix shell python python-pillow python-numpy python-scipy python-scikit-image -- \
           python3 -I limbs.py LIMB... ARCH LEFT RIGHT LEFT-LEAF RIGHT-LEAF
"""
import math
import pathlib
import sys

import numpy as np
from PIL import Image
from scipy import ndimage
from skimage.feature import peak_local_max
from skimage.graph import MCP_Geometric
from skimage.morphology import skeletonize
from skimage.segmentation import watershed

HERE = pathlib.Path(__file__).parent
SIZE = (1942, 809)
MAP = (512, 213)
SPINE = 0.55
# How much of a limb's own bends to take out: the windows sit along its middle.
STRAIGHTEN = 0.8
TWIGS = 44
ARCH = (3200, 1800)
ARCH_MAP = (800, 450)
TREE = (595, 2048)
# The sky above the sound trees' crowns, as a fraction of the painting.
SKY = 0.1395
# The left side of each sound tree's trunk, (y, x) as fractions of what is under the sky; the
# wood left of it is limbs, as is the whole crown.
TRUNKS = {
    "left": ((0.0, 2), (0.146, 2), (0.147, 0.72), (0.205, 0.84), (0.26, 0.83), (0.309, 0.785),
             (0.376, 0.80), (0.425, 0.85), (0.48, 0.77), (0.523, 0.72), (0.572, 0.71), (0.633, 0.79),
             (0.694, 0.83), (0.743, 0.87), (0.792, 0.85), (0.841, 0.82), (0.853, 0.0), (1.0, 0.0)),
    "right": ((0.0, 2), (0.119, 2), (0.12, 0.97), (0.144, 0.90), (0.18, 0.90), (0.211, 0.86),
              (0.254, 0.915), (0.303, 0.88), (0.346, 0.84), (0.388, 0.76), (0.419, 0.72), (0.45, 0.80),
              (0.48, 0.88), (0.511, 0.93), (0.541, 0.905), (0.596, 0.905), (0.633, 0.875), (0.682, 0.85),
              (0.743, 0.82), (0.792, 0.77), (0.840, 0.73), (0.841, 0.0), (1.0, 0.0)),
}
# The least of the painting that a fork's arm covers to be a bough of its own.
BOUGH = 0.004
# How many levels sound-tree.wgsl takes.
LEVELS = 13
# The furthest that a leaf reaches from where it grows, in pixels of its map, as in sound-tree.wgsl.
LEAF_REACH = 64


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


def fork_arms(far, step):
    """A mask in each arm of the limbs, parting them at every fork whose arms are large enough."""
    arms, waiting = [], [(far > 0, 0)]
    while waiting:
        arm, reach = waiting.pop()
        parts, count = ndimage.label(arm & (far > reach + step), np.ones((3, 3)))
        sizes = ndimage.sum(parts > 0, parts, range(1, count + 1))
        large = 1 + np.where(sizes > BOUGH * far.size)[0]
        if len(large):
            waiting += [(parts == label, reach + step) for label in large]
        else:
            arms.append(arm)
    return arms


def bough_map(alpha, trunk):
    """Red is how far along its bough each part of the tree is, green which bough, from the
    lowest, and blue how near the wood is. Red and green carry on past the wood's edges, and
    run smoothly from one bough into the next where they fork."""
    height, width = alpha.shape
    wood = largest(alpha > 0.4)
    rows, columns = np.mgrid[:height, :width]
    limbs = wood & (columns < np.interp(np.arange(height) / height, *zip(*trunk))[:, None] * width)
    near_trunk = np.argwhere(limbs & ndimage.binary_dilation(wood & ~limbs, iterations=2))
    far = MCP_Geometric(np.where(limbs, 1.0, 1e4)).find_costs([tuple(at) for at in near_trunk])[0]
    far = np.where(limbs, far, 0)
    markers = np.zeros(alpha.shape, int)
    for number, arm in enumerate(fork_arms(far, 0.02 * width), 1):
        markers[arm] = number
    short = MCP_Geometric(np.where(limbs, 1.0, 1e4)).find_costs(np.argwhere(markers > 0))[0]
    labels = watershed(short, markers, mask=limbs)
    chosen = sorted(range(1, markers.max() + 1), key=lambda label: -np.where(labels == label)[0].mean())
    longest, which = np.ones(alpha.shape), np.zeros(alpha.shape)
    for number, label in enumerate(chosen):
        branch = labels == label
        longest[branch] = far[branch].max()
        which[branch] = number
    branches = labels > 0
    # Small steps, so that it spreads through the wood and not over the gaps between twigs.
    share = np.maximum(ndimage.uniform_filter(branches.astype(float), 5), 0.04)
    for _ in range(120):
        which, longest = (np.where(branches, ndimage.uniform_filter(part, 5) / share, 0)
                          for part in (which, longest))
    along = np.where(branches, np.clip(far / np.maximum(longest, 1), 0, 1), 0)
    band = which[tuple(ndimage.distance_transform_edt(~branches, return_distances=False,
                                                      return_indices=True))]
    away, nearest = ndimage.distance_transform_edt(~wood, return_indices=True)
    return np.dstack([along[tuple(nearest)], band / LEVELS, np.exp(-away / (0.035 * width))]), len(chosen)


def foliage(leafy, bare):
    """What LEAFY adds to BARE, and its map: red is how much sound opens each leaf or blossom,
    green and blue the way from each part of it to where it grows from."""
    shade = leafy[..., :3] / np.maximum(leafy[..., 3:], 0.05)
    solid = leafy[..., 3] > 0.3
    green = solid & (shade[..., 1] > 1.04 * shade[..., 0]) & (shade[..., 1] > 1.3 * shade[..., 2])
    cream = solid & (shade.min(2) > 0.42) & (shade[..., 0] > 0.75)
    blossom = ndimage.binary_closing(ndimage.binary_opening(cream, iterations=1), iterations=3)
    changed = np.abs(leafy - bare).sum(2) > 0.35
    near_leaf = ndimage.binary_dilation(ndimage.binary_opening(green) | blossom, iterations=5)
    added = solid & near_leaf & (changed | (bare[..., 3] < 0.3))
    # Their golden hearts and inked outlines are theirs too.
    blossom = ndimage.binary_dilation(ndimage.binary_fill_holes(blossom), iterations=2) & added

    rest = added & ~blossom
    depth = ndimage.gaussian_filter(ndimage.distance_transform_edt(rest), 1)
    seeds = np.zeros(added.shape, int)
    for number, at in enumerate(peak_local_max(depth, min_distance=7, labels=rest.astype(int)), 1):
        seeds[tuple(at)] = number
    parts = watershed(-depth, seeds, mask=rest)
    flowers, _ = ndimage.label(blossom)
    parts = np.where(flowers > 0, flowers + parts.max(), parts)

    to_wood = ndimage.distance_transform_edt(bare[..., 3] < 0.5)
    chance = np.random.default_rng(7)
    way = np.zeros((*added.shape, 3))
    for label, box in enumerate(ndimage.find_objects(parts), 1):
        if box is None:
            continue
        part = parts[box] == label
        rows, columns = np.nonzero(part)
        flower = blossom[box][part].any()
        if flower:
            root = rows.mean(), columns.mean()
        else:
            nearest = to_wood[box][part].argmin()
            root = rows[nearest], columns[nearest]
        way[box][part] = np.column_stack([
            np.full(len(rows), chance.uniform(0.62, 1.0) if flower else chance.uniform(0.0, 0.7)),
            0.5 + (root[1] - columns) / (2 * LEAF_REACH), 0.5 + (root[0] - rows) / (2 * LEAF_REACH)])
    # Carried past the edges, so that they stay soft.
    nearest = ndimage.distance_transform_edt(parts == 0, return_distances=False, return_indices=True)
    soft = ndimage.binary_dilation(added, iterations=1) & (added | (bare[..., 3] < 0.3))
    return leafy * soft[..., None], np.clip(way[tuple(nearest)], 0, 1), parts.max()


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


for number, path in enumerate(sys.argv[1:-5], 2):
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

arch = raise_lead(resize(cut_out(sys.argv[-5]), ARCH))
save(arch, HERE / "arch.png")
Image.fromarray((growth(arch[..., 3], ARCH_MAP) * 255).round().astype(np.uint8)).convert("RGB").save(
    HERE / "arch-growth.png", optimize=True)

for (side, trunk), *paths in zip(TRUNKS.items(), sys.argv[-4:-2], sys.argv[-2:]):
    tree, leafy = (resize(painting[int(SKY * len(painting)):], TREE) for painting in map(cut_out, paths))
    save(tree, HERE / f"sound-tree-{side}.png")
    where, count = bough_map(tree[..., 3], trunk)
    print(f"    // sound-tree-{side}.png has {count} boughs")
    Image.fromarray((where * 255).round().astype(np.uint8)).save(
        HERE / f"sound-tree-{side}-map.png", optimize=True)
    leaves, way, count = foliage(leafy, tree)
    save(leaves, HERE / f"sound-tree-{side}-leaf.png")
    print(f"    // sound-tree-{side}-leaf.png has {count} leaves and blossoms")
    Image.fromarray((way * 255).round().astype(np.uint8)).save(
        HERE / f"sound-tree-{side}-leaf-map.png", optimize=True)
