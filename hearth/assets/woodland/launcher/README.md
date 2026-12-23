# Launcher sky artwork

`build.sh` derives these from the Burl checkout's `assets/images/nocturne` and
`assets/images/ui/node-glow.png`; the licence is `../LICENSE-BURL`.
`shaders/launcher-sky.wgsl` and `shaders/launcher-moon.wgsl` rely on the sheet
layouts the script writes, so the three change together.

| File | Contents |
| --- | --- |
| `sky-clouds.png`, `veil-clouds.png` | 8x4 cloud frames |
| `fragments.png` | 2x2 of astral fragment cells 1, 4, 6, 7 |
| `islands.png` | cloud island at left, 4x2 glass shards at right |
| `moon.png` | the painted moon |
| `node-glow.png` | the graph nodes' glow |
