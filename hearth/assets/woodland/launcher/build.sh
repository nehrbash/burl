#!/bin/sh
# Regenerates the launcher sky assets from the QML shell's artwork.
# Needs ImageMagick. Usage: ./build.sh [BURL_CHECKOUT]
set -eu
out=$(cd "$(dirname "$0")" && pwd)
burl=${1:-$(cd "$out/../../../.." && pwd)}
art=$burl/assets/images/nocturne
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# 8x4 cloud frames at 384x216.
convert "$art/sky-clouds.png" -resize '3072x864!' -strip "PNG32:$out/sky-clouds.png"
convert "$art/veil-clouds.png" -resize '3072x864!' -strip "PNG32:$out/veil-clouds.png"

# Fragment cells 1, 4, 6 and 7 of the 3x3 sheet, as a 2x2 sheet.
for cell in 1 4 6 7; do
  convert "$art/astral-fragments.png" \
    -crop "1254x1254+$((cell % 3 * 1254))+$((cell / 3 * 1254))" +repage \
    -resize '768x768!' "PNG32:$tmp/fragment-$cell.png"
done
convert \( "$tmp/fragment-1.png" "$tmp/fragment-4.png" +append \) \
  \( "$tmp/fragment-6.png" "$tmp/fragment-7.png" +append \) \
  -background none -append -strip "PNG32:$out/fragments.png"

# The cloud island on the left; the glass shards, celestial above jewels, right.
for sheet in celestial jewels; do
  for i in 0 1 2 3; do
    convert "$art/astral-glass-$sheet.png" \
      -crop "499x499+$((i % 2 * 627 + 64))+$((i / 2 * 627 + 64))" +repage \
      -resize '256x256!' "PNG32:$tmp/$sheet-$i.png"
  done
  convert "$tmp/$sheet-0.png" "$tmp/$sheet-1.png" "$tmp/$sheet-2.png" "$tmp/$sheet-3.png" \
    -background none +append "PNG32:$tmp/$sheet.png"
done
convert -size 2048x1024 xc:none \
  \( "$art/cloud-island.png" -resize '1024x1024!' \) -geometry +0+0 -composite \
  "$tmp/celestial.png" -geometry +1024+0 -composite \
  "$tmp/jewels.png" -geometry +1024+256 -composite \
  -strip "PNG32:$out/islands.png"

convert "$art/crimson-moon.png" -resize '1024x1024!' -strip "PNG32:$out/moon.png"
cp "$burl/assets/images/ui/node-glow.png" "$out/node-glow.png"
