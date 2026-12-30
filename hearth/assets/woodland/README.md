# Burl workspace-bar art

`scheme/burl/frame.scm` draws the two rounded outlines and four diamond inlays
of the woodland frame as vectors at the destination size; its colors follow the
palette in `tokens.json`. The source license is retained in `LICENSE-BURL`.

`ornaments/build.mjs` draws the ornaments as vectors and rasterises them at twice their
logical size, for scaled outputs.

## Native geometry

Runtime tokens: strip width 60, padding 10, card width 40, card height 60, row gap 12; six normal workspaces. `showWindows=true`, `occupiedBg=false`. The column starts below the logo and shrinks to fit above the lower controls.

Painter order within each workspace:

1. `card-niche.png`, an opening in the bark, under a card; `card-shadow.png` under the active one, which stands proud.
2. The card: a 10px heading with its numeral over its figure, with horizontal offset -2 in a 40×60 slot. The figure is 40×60 from `cards.png` when active and 34×51 otherwise, in colour if another monitor shows the workspace and etched if none does. The heading is solid brass when the workspace is both active and focused.
3. `card-frame.png` 6px around the active card, or a brass hairline on any other. Only the active card is ornate, so the bar has one focal point.
4. Occupied app socket 22×22 centered horizontally, y=60-22*.45=50.1. Occupancy adds ceil(60+22*.55)=73 total row height. The exported socket has no baked app icon.

Active status, focus status, occupancy and other-monitor status are independent.

## Assets and material

- Original deck: `assets/images/tarot/deck.png`, 1619×971, SHA256 `1c7cfa6139575c5075a3f5bd69124a7d929ed1a71bd5239f9e92b8d9ac33f062`. Ten cards in five columns/two rows. Preserve the atlas unchanged.
- Original bark: `assets/images/tree/rendered/sidebar-grown.png`, 724×2172, SHA256 `4f1a53aa5a8b302ce9a5bc671b8e8337ad2daee11af1feb86c3c2dbe8de05643`. Preserve it unchanged. SidebarTrunk stretches source (0,0,724,1800) into the top 91% and (0,1800,724,372) into the bottom 9%; brightness -0.16, saturation -0.35.
- `cards.png` and `cards-etched.png`: the figure of each card in `deck.png`, 88×132 per cell, in colour for the active workspace and etched in gold for the rest, written by `cards.py`. `etch-icon` in `bar.scm` does the same to idle workspaces' app icons.
- `tray/{slack,discord}`: marks for tray apps that only send a bitmap too small for the bar, from the GPL-3.0 Gruvbox Plus icon pack.
- `trunk-strip.png`: reusable texture-only 60×1440 foreground strip at 2×, darkened behind the cards and clear between the limbs, where the bar shows the screen border's colour. Probe geometry follows the requested trunkWidth=358.4 and trunkX=30-358.4*.265; four-pixel bark overhang. The composed wrapper's own content offset can add 2px to the trunk origin.
- `roots.png`: the whole 359×1440 trunk at 2×, with alpha and the same effect and gradient, for the boughs and roots outside the strip. `settings.json` `wallpaper_overlays` has `hearth-wallpaper` composite it at offset -65. `trunk.py` writes it, the strip and `roots-foot.png`, a mask of the roots' foot that a second overlay fills with the screen border's colour. The strip fades over the same rows, so both pieces melt into the border.
- Openings cut into the trunk, at 2× with a 4px clear margin the lit lower lip spills into: `card-niche.png` 38×55 and `special-seal-{idle,active}.png` 40×40. Their floors are translucent, so the grain runs through.
- `ebony-panel.png`: the inlay behind the controls, 60×100 at 2×; `panel-nodes` in `bar.scm` stretches its middle 20px. `divider.png` 44×8 parts the groups on it.
- `timer-rings.png`: the focus timer's 25 steps in 36px cells at 2×, work above breaks.
- `bough.png` and `bough-growth.png`: the painted limb and how far along its growth each part comes, from `assets/images/tree/rendered/sidebar-bough{,-growth}.png`. `limb.wgsl` bends them into the window switcher's limbs and lists the twigs' ends.
- `limb-2.png`, `limb-3.png`, `arch.png` and their `-growth.png`: two more limbs, and the one that `arch.wgsl` draws over and round the window switcher's preview. Painted by `gemini-nano-banana-3` from `bough.png` on a magenta ground, and cut out by `limbs.py`. The paintings are in `assets/images/tree/painted/`.
- `sound-tree-left.png` and `sound-tree-right.png`: the trees beside the music player, each with a `-map.png` of how far along which bough each part of it is and how near the wood. `limbs.py` prints how many boughs each has, for `sound-trees.scm`. `-leaf.png` is their foliage, from a second painting of the same tree in leaf, and `-leaf-map.png` when each leaf opens and where it grows from. Painted and cut out the same way; drawn by `sound-tree.wgsl`.
- Ornaments, at 2×: `card-frame.png` 56×78, `socket.png` 36×36 around a 32px disc. `tree/cradle-{idle,selected}.png` are the dashboard's, 135×140.

Woodland bark colours are #6b5040/#4a3425/#2f2117; parchment is #f3e7c9/#ead9b5/#d9c391. The dashboard's cradles use bark and parchmentEdge.

The Scheme palette follows Burl's `cli/data/schemes/nocturne/default/dark.txt`.
