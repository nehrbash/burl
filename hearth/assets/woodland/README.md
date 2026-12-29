# Burl workspace-bar art

`scheme/burl/frame.scm` draws the two rounded outlines and four diamond inlays
of the woodland frame as vectors at the destination size; its colors follow the
palette in `tokens.json`. The source license is retained in `LICENSE-BURL`.

`ornaments/build.mjs` draws the ornaments as vectors and rasterises them at twice their
logical size, for scaled outputs.

## Native geometry

Runtime tokens: strip width 60, padding 10, card width 40, card height 60, row gap 12; seven normal workspaces. `showWindows=true`, `occupiedBg=false`. The current 1440-high composition places workspace origins at x=12 and y=167,239,324,396,481,553,625. Heights are 60,73,60,73,60,60,60. Position includes the actual logo, special-workspace and lower-control layout; it is not a fixed universal top margin.

Painter order within each workspace:

1. `card-niche.png`, an opening in the bark, under a card; `card-shadow.png` under the active one, which stands proud.
2. The card's figure from `cards.png`, centred in a 40×60 slot with horizontal offset -2: 44×66 when active, 34×51 and etched otherwise.
3. `card-frame.png` 6px around the active card, or `card-edge.png`, the niche's shade and a hairline, on any other. Only the active card is ornate, so the bar has one focal point.
4. Badge at the card's top right, and the other-monitor marker.
5. Focused-monitor eye at (3,-13), 30×19; shown only when both active and focused.
6. Occupied app socket 22×22 centered horizontally, y=60-22*.45=50.1. Occupancy adds ceil(60+22*.55)=73 total row height. The exported socket has no baked app icon.

Badge: top/right inset 2, height 12, width max(11,text width+4). Qt inherited font, 10px bold; this host resolves sans to DejaVu Sans. Active fill #dd211728 and text #fff0be; idle fill #dd15121c and text #e8c87d. Global configured font default is GoogleSansFlex, but the TarotCard badge does not bind Tokens.font.

Other-monitor marker: right inset 1, width 3, height 24, vertically centered, dark rim; inner accent width 1 and height 22. Accent is the monitor's primary/secondary/tertiary palette slot. Active status, focus status, occupancy and other-monitor status are independent.

## Assets and material

- Original deck: `assets/images/tarot/deck.png`, 1619×971, SHA256 `1c7cfa6139575c5075a3f5bd69124a7d929ed1a71bd5239f9e92b8d9ac33f062`. Ten cards in five columns/two rows. Preserve the atlas unchanged.
- Original bark: `assets/images/tree/rendered/sidebar-grown.png`, 724×2172, SHA256 `4f1a53aa5a8b302ce9a5bc671b8e8337ad2daee11af1feb86c3c2dbe8de05643`. Preserve it unchanged. SidebarTrunk stretches source (0,0,724,1800) into the top 91% and (0,1800,724,372) into the bottom 9%; brightness -0.16, saturation -0.35.
- `cards.png` and `cards-etched.png`: the figure of each card in `deck.png`, 88×132 per cell, in colour for the active workspace and etched in gold for the rest, written by `cards.py`. `etch-icon` in `bar.scm` does the same to idle workspaces' app icons.
- `tray/{slack,discord}`: marks for tray apps that only send a bitmap too small for the bar, from the GPL-3.0 Gruvbox Plus icon pack.
- `trunk-strip.png`: reusable texture-only 60×1440 foreground strip at 2×, darkened behind the cards. Probe geometry follows the requested trunkWidth=358.4 and trunkX=30-358.4*.265; four-pixel bark overhang. The composed wrapper's own content offset can add 2px to the trunk origin.
- `roots.png`: the whole 359×1440 trunk at 2×, with alpha and the same effect and gradient, for the boughs and roots outside the strip. `settings.json` `wallpaper_overlays` has `hearth-wallpaper` composite it at offset -63. `trunk.py` writes it and the strip.
- Openings cut into the trunk, at 2× with a 4px clear margin the lit lower lip spills into: `card-niche.png` 38×55 and `special-seal-{idle,active}.png` 40×40. Their floors are translucent, so the grain runs through.
- `ebony-panel.png`: the inlay behind the controls, 60×100 at 2×; `panel-nodes` in `bar.scm` stretches its middle 20px. `divider.png` 44×8 parts the groups on it.
- `timer-rings.png`: the focus timer's 25 steps in 36px cells at 2×, work above breaks.
- Ornaments, at 2×: `card-frame.png` 56×78, `card-edge.png` 34×51, `focused-eye.png` 30×19, `socket.png` 36×36 around a 32px disc. `tree/cradle-{idle,selected}.png` are the dashboard's, 135×140.

Woodland bark colours are #6b5040/#4a3425/#2f2117; parchment is #f3e7c9/#ead9b5/#d9c391. The dashboard's cradles use bark and parchmentEdge.

The Scheme palette follows Burl's `cli/data/schemes/nocturne/default/dark.txt`.
