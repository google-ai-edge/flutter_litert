#!/usr/bin/env bash
# Bundles demo model files into this app's assets with the download_models
# command, as an app developer does before a build, and checks that the
# command really downloaded them. The demo model server must be up:
#
#   bash tool/with_demo_server.sh bash tool/bundle_models.sh auto
#   bash tool/with_demo_server.sh bash tool/bundle_models.sh chosen
#
# Run it from this app's folder. `auto` runs the command without flags (mode
# A: it scans lib/ and bundles demo_base.bin, demo_extra.bin and
# demo_small.bin); `chosen` runs it with `--models demo_base.bin` (mode B).
# Files left in the assets folder by an earlier run are deleted first: the
# command skips a file that is already there, and would then download
# nothing. The server's own count of requests shows that every file came
# over HTTP, once.
set -euo pipefail

mode=$1
server=http://127.0.0.1:47123
folder=assets/demo_models/models
log=${RUNNER_TEMP:-${TMPDIR:-/tmp}}/download_models.log

case "$mode" in
  auto) expected="demo_base.bin demo_extra.bin demo_small.bin" ;;
  chosen) expected="demo_base.bin" ;;
  *) echo "Usage: bundle_models.sh auto|chosen" >&2; exit 64 ;;
esac

find "$folder" -type f ! -name .gitkeep -delete
curl -fsS "$server/reset" > /dev/null

if [ "$mode" = auto ]; then
  dart run demo_models:download_models | tee "$log"
  grep -q "Bundling 3 file(s): demo_base.bin, demo_extra.bin, demo_small.bin" "$log"
else
  dart run demo_models:download_models --models demo_base.bin | tee "$log"
fi

requests=$(curl -fsS "$server/requests")
echo "Requests the server saw: $requests"
count=0
for file in $expected; do
  test -s "$folder/$file"
  # One request per file, to the first host.
  if ! printf '%s' "$requests" | grep -qF "\"/primary/$file\":1"; then
    echo "::error::$file was not downloaded from $server/primary." >&2
    exit 1
  fi
  count=$((count + 1))
done
if grep -q "already present" "$log"; then
  echo "::error::download_models skipped a file that was already there." >&2
  exit 1
fi
# Exactly these files, and no part file of a download.
found=$(find "$folder" -type f ! -name .gitkeep | wc -l | tr -d ' ')
if [ "$found" -ne "$count" ]; then
  echo "::error::$folder holds $found file(s), expected $count:" >&2
  ls -la "$folder" >&2
  exit 1
fi
echo "download_models bundled $count file(s) into $folder: $expected"
