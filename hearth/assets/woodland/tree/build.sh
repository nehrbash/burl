#!/bin/sh
# Regenerates the dashboard tree assets from the QML shell's artwork.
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

# Growth stages: the shader's reveal at progress k/10, from its arrival map.
convert "$out/tree.png" -resize '728x540!' "PNG32:$tmp/small.png"
convert "$rendered/world-tree-growth.png" -channel R -separate +channel \
  -resize '728x540!' "$tmp/arrival.png"
convert "$tmp/small.png" -alpha extract "$tmp/alpha.png"
for k in 1 2 3 4 5 6 7 8 9; do
  black=$(awk "BEGIN { printf \"%.2f\", 100 * (1.04 * $k / 10 - 0.02 - 0.018) }")
  white=$(awk "BEGIN { printf \"%.2f\", 100 * (1.04 * $k / 10 - 0.02 + 0.018) }")
  convert "$tmp/arrival.png" -level "$black%,$white%" -negate "$tmp/alpha.png" \
    -compose multiply -composite "$tmp/mask.png"
  convert "$tmp/small.png" "$tmp/mask.png" -alpha off -compose CopyOpacity -composite \
    -strip "PNG32:$out/growth-$k.png"
done

# Medallions: the glow, disc and two rings of SpiritMedallion on a 260px canvas
# around a 100px disc.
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

# The room: night gradient, warm bloom behind the trunk, bark vignette.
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
<radialGradient id="v" cx="240" cy="124" r="278" gradientUnits="userSpaceOnUse">
<stop offset="0.58" stop-color="#2f2117" stop-opacity="0"/>
<stop offset="1" stop-color="#2f2117" stop-opacity="0.58"/></radialGradient>
</defs>
<rect width="480" height="270" fill="url(#n)"/>
<rect width="480" height="270" fill="url(#w)"/>
<rect width="480" height="270" fill="url(#v)"/>
</svg>
EOF
rsvg-convert "$tmp/room.svg" -o "$out/room.png"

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
# 4096px asset limit and 64 MiB channel budget.
for name in dashboard media performance weather tasks; do
  dir=$book/$name
  [ "$name" = dashboard ] && dir=$book
  cp -f "$dir/book-25.png" "$out/book-$name.png"
  size=2700x1875
  [ "$name" = tasks ] && size=2520x1750
  convert "$dir/opening-sheet.png" -resize "$size!" -strip "PNG32:$out/sheet-$name.png"
done
chmod u+w "$out"/*.png

# Painted branch routes: [x, y, progress] along each limb.
{
  printf '{"orbs":'
  sed -n 's/^var orbs = \(.*\);$/\1/p' "$burl/components/widgets/PaintedTreePaths.js"
  printf ',"roots":'
  sed -n 's/^var roots = \(.*\);$/\1/p' "$burl/components/widgets/PaintedTreePaths.js"
  printf '}\n'
} >"$out/routes.json"
