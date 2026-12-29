# Launcher sky artwork

`build.sh` derives these from the Burl checkout's `assets/images/nocturne` and
`assets/images/ui/node-glow.png`; the licence is `../LICENSE-BURL`.
`shaders/launcher-sky.wgsl` relies on the sheet layouts the script writes, so the
two change together.

| File | Contents |
| --- | --- |
| `sky-clouds.png`, `veil-clouds.png` | 8x4 cloud frames |
| `fragments.png` | 2x2 of astral fragment cells 1, 4, 6 and the painted moon |
| `islands.png` | cloud island at left, 4x2 glass shards at right |
| `node-glow.png` | the graph nodes' glow |
