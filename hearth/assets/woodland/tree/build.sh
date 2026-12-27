#!/bin/sh
# Regenerates the dashboard tree assets from Burl's source art.
# Needs ImageMagick and rsvg-convert. Usage: ./build.sh [BURL_CHECKOUT]
set -eu
out=$(cd "$(dirname "$0")" && pwd)
burl=${1:-$(cd "$out/../../../.." && pwd)}
rendered=$burl/assets/images/tree/rendered
book=$burl/assets/images/book
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# The growth shader's goldMix 0.16 and brightness 0.78, which are linear.
convert "$rendered/world-tree-astral.png" -channel RGB -color-matrix \
  '0.69633 0.13835 0.01397 0.02865 0.75160 0.00973 0.01221 0.04106 0.65935' \
  +channel -strip "PNG32:$out/tree.png"

# The arrival map the growth shader reveals the painting from.
cp -f "$rendered/world-tree-growth.png" "$out/arrival.png"

# Where light runs: the painting's gold lines and runes in red, the glow round them in green.
convert "$rendered/world-tree-astral.png" -alpha extract -morphology Erode Disk:2.5 \
  "$tmp/inside.png"
convert "$rendered/world-tree-astral.png" -alpha off -colorspace sRGB -fx 'r-b' \
  -level '9%,30%' "$tmp/inside.png" -compose Multiply -composite -colorspace Gray \
  "$tmp/gold.png"
convert "$tmp/gold.png" -blur 0x9 -evaluate multiply 2.2 "$tmp/glow.png"
convert "$tmp/gold.png" "$tmp/glow.png" "$tmp/inside.png" -set colorspace sRGB -combine \
  -strip "PNG24:$out/veins.png"

# Medallions: the glow, disc and two rings of SpiritMedallion on a 260px canvas
# around a 100px disc, for a renderer without shaders/medallion.wgsl.
arc() { # radius start sweep
  awk -v r="$1" -v a="$2" -v s="$3" 'BEGIN {
    p = atan2(0, -1) / 180
    printf "M %.2f %.2f A %s %s 0 %d 1 %.2f %.2f",
      130 + r * cos(a * p), 130 + r * sin(a * p), r, r, (s > 180),
      130 + r * cos((a + s) * p), 130 + r * sin((a + s) * p)
  }'
}
medallion() { # file accent energy phase ring-width
  alpha() { awk "BEGIN { v = $1; printf \"%.3f\", (v > 1 ? 1 : v) }"; }
  cat >"$tmp/m.svg" <<EOF
<svg xmlns="http://www.w3.org/2000/svg" width="260" height="260">
<defs><radialGradient id="g" cx="130" cy="130" r="130" gradientUnits="userSpaceOnUse">
<stop offset="0" stop-color="$2" stop-opacity="$(alpha "$3 * 0.36")"/>
<stop offset="0.3" stop-color="$2" stop-opacity="$(alpha "$3 * 0.15")"/>
<stop offset="0.65" stop-color="$2" stop-opacity="$(alpha "$3 * 0.03")"/>
<stop offset="1" stop-color="$2" stop-opacity="0"/>
</radialGradient></defs>
<circle cx="130" cy="130" r="130" fill="url(#g)"/>
<circle cx="130" cy="130" r="38" fill="#1f1a1b" stroke="#e9e3d6" stroke-width="2"
 stroke-opacity="$(alpha "0.35 + $3 * 0.3")"/>
<g fill="none" stroke-linecap="round" transform="rotate($(($4 * 37 % 360)) 130 130)">
<path d="$(arc 44 12 252)" stroke="#e9e3d6" stroke-width="$5" stroke-opacity="$(alpha "0.52 + $3 * 0.4")"/>
<path d="$(arc 49 110 128)" stroke="$2" stroke-width="1.5" stroke-opacity="$(alpha "0.45 + $3 * 0.4")"/>
</g>
</svg>
EOF
  rsvg-convert "$tmp/m.svg" -o "$out/$1"
}
i=0
for hue in '#8de8d5' '#b4b2ff' '#8bceff' '#f4a6ca' '#e8d596' '#8de8d5'; do
  medallion "orb-$i.png" "$hue" 0.65 $((i + 1)) 1.25
  medallion "orb-$i-on.png" "$hue" 1.45 $((i + 1)) 2.2
  medallion "root-$i.png" '#c7ae7b' 0.20 $((40 + i)) 1.25
  medallion "root-$i-on.png" '#c7ae7b' 1.45 $((40 + i)) 2.2
  i=$((i + 1))
done
medallion root-danger.png '#ffb4ab' 0.20 45 1.25
medallion root-danger-on.png '#ffb4ab' 1.45 45 2.2

# The room: night gradient, warm bloom behind the trunk, ground.
cat >"$tmp/room.svg" <<'EOF'
<svg xmlns="http://www.w3.org/2000/svg" width="480" height="270">
<defs>
<linearGradient id="n" x1="0" y1="0" x2="0" y2="1">
<stop offset="0" stop-color="#11121b"/><stop offset="0.45" stop-color="#25212d"/>
<stop offset="1" stop-color="#11121b"/></linearGradient>
<radialGradient id="w" cx="240" cy="155" r="298" gradientUnits="userSpaceOnUse">
<stop offset="0" stop-color="#d8d0ae" stop-opacity="0.16"/>
<stop offset="0.42" stop-color="#6b5040" stop-opacity="0.09"/>
<stop offset="1" stop-color="#6b5040" stop-opacity="0"/></radialGradient>
<linearGradient id="e" x1="0" y1="203" x2="0" y2="270" gradientUnits="userSpaceOnUse">
<stop offset="0" stop-color="#19161c" stop-opacity="0"/>
<stop offset="0.18" stop-color="#19161c" stop-opacity="0.5"/>
<stop offset="0.45" stop-color="#19161c"/><stop offset="1" stop-color="#100e13"/></linearGradient>
<radialGradient id="c"><stop offset="0" stop-color="#09080b" stop-opacity="0.9"/>
<stop offset="0.5" stop-color="#09080b" stop-opacity="0.65"/>
<stop offset="1" stop-color="#09080b" stop-opacity="0"/></radialGradient>
</defs>
<rect width="480" height="270" fill="url(#n)"/>
<rect width="480" height="270" fill="url(#w)"/>
<path d="M0 212C86 198 152 212 240 203C328 199 408 210 480 206V270H0Z" fill="url(#e)"/>
<ellipse cx="240" cy="254" rx="176" ry="18" fill="url(#c)"/>
</svg>
EOF
rsvg-convert "$tmp/room.svg" -o "$out/room.png"

# The scene round the tree: 8x4 cloud frames, and a sheet of two ruins, a cloud and a planet.
art=$burl/assets/images/nocturne
for sheet in tree veil; do
  convert "$art/$sheet-clouds.png" -resize '2048x576!' -strip "PNG32:$out/$sheet-fog.png"
done
convert -size 2048x768 xc:none \
  \( "$art/astral-fragments.png" -crop 1254x1254+0+0 +repage -resize '768x768!' \) \
  -geometry +0+0 -composite \
  \( "$art/astral-fragments.png" -crop 1254x1254+2508+0 +repage -resize '768x768!' \) \
  -geometry +768+0 -composite \
  \( "$art/cloud-island.png" -resize '512x512!' \) -geometry +1536+0 -composite \
  \( "$art/astral-fragments.png" -crop 1254x1254+1254+2508 +repage -resize '256x256!' \) \
  -geometry +1536+512 -composite \
  -strip "PNG32:$out/scenery.png"

# A mote (four-point star) and an ember (glow with a bright core).
cat >"$tmp/mote.svg" <<'EOF'
<svg xmlns="http://www.w3.org/2000/svg" width="16" height="16">
<path d="M0 7h16v2H0zM7 0h2v16H7z" fill="#f3e7c9"/><circle cx="8" cy="8" r="2.7" fill="#f3e7c9"/>
</svg>
EOF
rsvg-convert "$tmp/mote.svg" -o "$out/mote.png"
cat >"$tmp/ember.svg" <<'EOF'
<svg xmlns="http://www.w3.org/2000/svg" width="50" height="50">
<defs><radialGradient id="g"><stop offset="0" stop-color="#e4d8b0" stop-opacity="0.65"/>
<stop offset="0.25" stop-color="#e4d8b0" stop-opacity="0.25"/>
<stop offset="1" stop-color="#e4d8b0" stop-opacity="0"/></radialGradient></defs>
<circle cx="25" cy="25" r="25" fill="url(#g)"/><circle cx="25" cy="25" r="5" fill="#e4d8b0"/>
</svg>
EOF
rsvg-convert "$tmp/ember.svg" -o "$out/ember.png"

# Grimoire pages and page-turn sheets, sheets reduced to fit the renderer's
# 4096px asset limit and, two at a time while sections change, 96 MiB channel budget.
for name in dashboard media performance weather tasks; do
  dir=$book/$name
  [ "$name" = dashboard ] && dir=$book
  cp -f "$dir/book-25.png" "$out/book-$name.png"
  size=2375x1650
  [ "$name" = tasks ] && size=2520x1750
  convert "$dir/opening-sheet.png" -resize "$size!" -strip "PNG32:$out/sheet-$name.png"
done
chmod u+w "$out"/*.png

# Painted branch routes: [x, y, progress] along each limb.
{
  printf '{"orbs":'
  sed -n 's/^var orbs = \(.*\);$/\1/p' "$burl/assets/world-tree-source/routes.js"
  printf ',"roots":'
  sed -n 's/^var roots = \(.*\);$/\1/p' "$burl/assets/world-tree-source/routes.js"
  printf '}\n'
} >"$out/routes.json"
