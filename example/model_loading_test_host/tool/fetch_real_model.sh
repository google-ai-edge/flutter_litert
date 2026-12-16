#!/usr/bin/env bash
# Makes sure the real model of the large model check is at <file>, with the
# right size and SHA-256, downloading it from <url> when it is not:
#
#   bash tool/fetch_real_model.sh <url> <file> <bytes> <sha256>
#
# The file is never committed: CI keeps it in its cache, keyed by the
# SHA-256. A copy with the wrong size or hash is downloaded again, once.
set -euo pipefail

url=$1
file=$2
size=$3
sha=$4

hash_of() {
  if command -v sha256sum > /dev/null 2>&1; then
    sha256sum "$1" | cut -d' ' -f1
  else
    shasum -a 256 "$1" | cut -d' ' -f1
  fi
}

size_of() {
  wc -c < "$1" | tr -d '[:space:]'
}

good() {
  [ -f "$file" ] && [ "$(size_of "$file")" = "$size" ] \
    && [ "$(hash_of "$file")" = "$sha" ]
}

if good; then
  echo "$file is there, $size bytes, SHA-256 $sha."
  exit 0
fi
mkdir -p "$(dirname "$file")"
rm -f "$file" "$file.part"
curl -fL --retry 5 --retry-all-errors --retry-delay 5 --connect-timeout 30 \
  -o "$file.part" "$url"
mv "$file.part" "$file"
if ! good; then
  echo "::error::$url gave $(size_of "$file") bytes with SHA-256 $(hash_of "$file"), not $size bytes with $sha" >&2
  exit 1
fi
echo "Downloaded $file, $size bytes, SHA-256 $sha."
