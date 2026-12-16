#!/usr/bin/env bash
# Checks the download_models command of the demo package against the demo
# model server, which must be up:
#
#   bash tool/with_demo_server.sh bash tool/check_download_models.sh
#
# Run it from this app's folder. Everything is written under build/, with
# --no-pubspec, so the app's own assets and pubspec.yaml stay as they are.
set -euo pipefail

server=http://127.0.0.1:47123
out=build/download_models_check
log=$out/output.log
rm -rf "$out"
mkdir -p "$out"

cli() {
  dart run demo_models:download_models "$@"
}

count() {
  find "$1" -name '*.bin' | wc -l | tr -d ' '
}

echo "== --list"
cli --list | tee "$log"
for file in demo_base.bin demo_extra.bin demo_large.bin demo_small.bin demo_unused.bin; do
  grep -q "$file" "$log"
done

echo "== no flags (--auto): what lib/ uses"
cli --out "$out/auto" --no-pubspec | tee "$log"
grep -q "Bundling 3 file(s): demo_base.bin, demo_extra.bin, demo_small.bin" "$log"
test "$(count "$out/auto")" -eq 3

echo "== again: verified files are skipped"
cli --out "$out/auto" --no-pubspec | tee "$log"
test "$(grep -c "already present, SHA-256 verified, skipped" "$log")" -eq 3

echo "== --models"
cli --models demo_large.bin --out "$out/chosen" --no-pubspec
test "$(count "$out/chosen")" -eq 1
test -f "$out/chosen/demo_large.bin"

echo "== --all"
cli --all --out "$out/all" --no-pubspec
test "$(count "$out/all")" -eq 5

echo "== --host: a 404 on the first host falls back to the second"
cli --models demo_small.bin --out "$out/fallback" --no-pubspec \
  --host "$server/missing" --host "$server/mirror"
test -f "$out/fallback/demo_small.bin"

echo "== wrong bytes: exit code 1 and nothing written"
status=0
cli --models demo_small.bin --out "$out/corrupt" --no-pubspec \
  --host "$server/corrupt" > "$log" 2>&1 || status=$?
cat "$log"
test "$status" -eq 1
grep -q "wrong SHA-256" "$log"
# No file at all: neither the model nor the part file it was downloaded into.
left=$(if [ -d "$out/corrupt" ]; then find "$out/corrupt" -type f; fi)
if [ -n "$left" ]; then
  echo "The failed download left files behind:"
  echo "$left"
  exit 1
fi

echo "== an unknown file: exit code 64"
status=0
cli --models nope.bin > "$log" 2>&1 || status=$?
cat "$log"
test "$status" -eq 64

echo "download_models: all checks passed"
