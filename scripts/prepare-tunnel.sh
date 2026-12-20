#!/bin/bash
set -euo pipefail
dest=$1
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$dest"
for arch in amd64 arm64; do
  name="sing-box-1.12.25-darwin-$arch"
  if [[ "$arch" == amd64 ]]; then
    hash=fb9cb2a1d3160b9ef4a288818286ad27711907228232b8d84410cad7e42726d8
  else
    hash=a4a06d507f3f4d951490168d1372fce4c02db7211e88af9da13f93ed98068d5e
  fi
  curl -fsSL --retry 3 "https://github.com/SagerNet/sing-box/releases/download/v1.12.25/$name.tar.gz" -o "$tmp/$arch.tar.gz"
  echo "$hash  $tmp/$arch.tar.gz" | shasum -a 256 -c -
  tar xzf "$tmp/$arch.tar.gz" -C "$tmp" "$name/sing-box" "$name/LICENSE"
done
cp "$tmp/$name/LICENSE" "$dest/sing-box-LICENSE"
lipo -create "$tmp"/sing-box-*/sing-box -output "$dest/sing-box"
codesign --force -s - "$dest/sing-box"
lipo "$dest/sing-box" -verify_arch x86_64 arm64
clang -fobjc-arc -framework Foundation scripts/test-config.m -o "$tmp/test-config"
"$tmp/test-config" > "$dest/test.json"
"$dest/sing-box" check -c "$dest/test.json"
