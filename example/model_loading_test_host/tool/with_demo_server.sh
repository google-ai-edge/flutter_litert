#!/usr/bin/env bash
# Runs a command while the demo model server is up:
#
#   bash tool/with_demo_server.sh dart run demo_models:download_models
#
# Run it from this app's folder. It starts `dart run tool/serve_models.dart`
# in demo_models/, waits until the server answers, runs the command, then
# stops the server through its /shutdown path (which also works where a
# signal would not reach the Dart process, as in Git Bash on Windows) and
# waits until it is gone, so that whatever runs next never finds a server
# that is about to stop. Its exit status is the command's.
set -u

url=http://127.0.0.1:47123
log=${RUNNER_TEMP:-${TMPDIR:-/tmp}}/demo-model-server.log

answers() {
  [ "$(curl -fsS "$url/health" 2> /dev/null)" = "ok" ]
}

if answers; then
  echo "A demo model server already answers on $url; using it."
  started=0
else
  (cd demo_models && exec dart run tool/serve_models.dart) > "$log" 2>&1 &
  started=1
  # The first `dart run` also compiles the script and runs build hooks.
  for _ in $(seq 1 300); do
    answers && break
    sleep 1
  done
  if ! answers; then
    echo "The demo model server did not start within 300 seconds:" >&2
    cat "$log" >&2
    exit 1
  fi
fi

"$@"
status=$?

# A server that died during the command would explain its failures.
if ! answers; then
  echo "The demo model server no longer answers on $url:" >&2
  cat "$log" >&2 || true
  [ "$status" -ne 0 ] || status=1
fi
if [ "$started" -eq 1 ]; then
  curl -fsS "$url/shutdown" > /dev/null 2>&1 || true
  for _ in $(seq 1 60); do
    answers || break
    sleep 0.25
  done
  if answers; then
    echo "The demo model server still answers 15 seconds after /shutdown." >&2
    [ "$status" -ne 0 ] || status=1
  fi
fi
exit "$status"
