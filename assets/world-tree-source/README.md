# World tree render source

The desktop uses the painted tree under `assets/images/tree/rendered/`, with a
geodesic growth map read by `hearth/shaders/tree.wgsl`. The painted tree was
created with the built-in image generation tool; its prompt is saved beside this
file. `routes.js` holds the painted branches' and roots' paths, which
`hearth/assets/woodland/tree/build.sh` turns into `routes.json`.

`scripts/render-tree-layer.py` renders the painted layer into transparent
animation frames and an editable Blender scene, `world-tree-layer.blend`.
`scripts/render-world-tree.py` creates the separate procedural 3D study.

```sh
blender --background --python scripts/render-tree-layer.py -- \
  --art assets/images/tree/rendered/world-tree-painted.png \
  --growth-map assets/images/tree/rendered/world-tree-growth.png \
  --output /tmp/burl-tree-layer
```

The `archive/quickshell` branch holds `scripts/prepare-tree-growth.py`, which
made the growth maps and routes.

Bark Brown 01 textures by Rob Tuytel from
[Poly Haven](https://polyhaven.com/a/bark_brown_01), licensed CC0.
Texture download metadata powered by the Poly Haven API.

`rendered/sidebar-grown.png` uses `sidebar-grown-prompt.txt` with the painted
world tree as its material reference. Its trunk and root foot form one
continuous silhouette. The owl aligns with its upper hollow; the pot, tray,
and status controls use live recessed settings.
