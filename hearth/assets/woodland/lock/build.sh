#!/bin/sh
# Regenerates the lock screen's dream artwork from Burl's source art.
# Needs ImageMagick. Usage: ./build.sh [BURL_CHECKOUT]
set -eu
out=$(cd "$(dirname "$0")" && pwd)
burl=${1:-$(cd "$out/../../../.." && pwd)}
art=$burl/assets/images/nocturne

# 8x4 cloud frames at 384x216.
convert "$art/dream-clouds.png" -resize '3072x864!' -strip "PNG32:$out/dream-clouds.png"
# The whole 3x3 fragment sheet, 768 pixels a cell.
convert "$art/astral-fragments.png" -resize '2304x2304!' -strip "PNG32:$out/fragments.png"
