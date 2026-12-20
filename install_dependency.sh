#!/bin/bash
set -euo pipefail
(cd ClashX/goClash && python3 build_clash_universal.py)
(cd ClashX && python3 add_build_info.py)
pod install
resources=ClashX/Resources
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
curl -fsSL --retry 3 -o "$tmp/Country.mmdb" https://github.com/Dreamacro/maxmind-geoip/releases/download/20261212/Country.mmdb
echo "77823b0aec653cbd3fe88dc234524c2468430593b6874023e44db83252d08dac  $tmp/Country.mmdb" | shasum -a 256 -c -
COUNTRY_DB="$tmp/Country.mmdb" go -C ClashX/goClash test -v .
gzip -nc "$tmp/Country.mmdb" > "$resources/Country.mmdb.gz"
curl -fsSL --retry 3 https://codeload.github.com/MetaCubeX/clash-dashboard/tar.gz/197d540ef7c0a4842b812e2af86d1c2d76233be3 -o "$tmp/dashboard.tar.gz"
mkdir "$tmp/dashboard"
tar xzf "$tmp/dashboard.tar.gz" -C "$tmp/dashboard" --strip-components 1
test -s "$tmp/dashboard/index.html"
rm -rf "$resources/dashboard"
mv "$tmp/dashboard" "$resources/dashboard"
