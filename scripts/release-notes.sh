#!/bin/bash
# Combine the version-specific changes with the shared routing and installation notes.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
dmg=${1:?Usage: release-notes.sh DMG CHANGELOG}
notes=${2:?Missing version-specific changelog}
test -s "$dmg"
test -s "$notes"
grep -q '^### 分流原理' "$root/.github/release-common.md"
grep -q '^### 实际举例' "$root/.github/release-common.md"
cat "$notes"
printf '\n'
cat "$root/.github/release-common.md"
printf '\n**安装包校验**　%s 字节\n\nSHA-256　`%s`\n' \
  "$(LC_ALL=C wc -c < "$dmg" | tr -d ' ')" "$(shasum -a 256 "$dmg" | cut -d ' ' -f1)"
