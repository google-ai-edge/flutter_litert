#!/usr/bin/env bash
# The restart test: an app killed partway through a download continues it
# on its next start.
#
#   bash tool/resume_kill_test.sh build <platform>
#   bash tool/resume_kill_test.sh run <platform>
#
# <platform> is linux, macos, windows, android or ios. Run it from this
# app's folder. `build` builds lib/resume_main.dart for the platform. `run`
# starts demo_models/tool/serve_resume.dart, which sends a 16 MiB file at
# 2 MiB/s, starts the app, kills it the way the system does once at least
# KILL_AT bytes went out (SIGKILL, taskkill /F, am force-stop; on iOS a
# SIGKILL of the simulator app's process), starts it again, and waits for its result. The server's
# /verdict then checks that the second start sent `Range: bytes=<n>-` with
# n > 0 and the file's ETag as If-Range, got only the rest of the file, and
# that the file it ended with has the right SHA-256 and loads.
#
# android needs the running emulator (ANDROID_TEST_SERIAL, default
# emulator-5554) and ios the booted simulator $SIMULATOR_UDID.
set -u

mode=$1
platform=$2
url=http://127.0.0.1:47123
temp=${RUNNER_TEMP:-${TMPDIR:-/tmp}}
kill_at=${KILL_AT:-$((6 << 20))}
wait_seconds=${RESUME_WAIT:-300}
package=com.google.ai.edge.flutterlitert.model_loading_test_host
bundle=com.google.ai.edge.flutterlitert.modelLoadingTestHost
serial=${ANDROID_TEST_SERIAL:-emulator-5554}

if [ "$mode" = build ]; then
  case "$platform" in
    linux | macos | windows)
      exec flutter build "$platform" --release -t lib/resume_main.dart ;;
    android) exec flutter build apk --debug -t lib/resume_main.dart ;;
    ios) exec flutter build ios --simulator --debug -t lib/resume_main.dart ;;
    *) echo "Unknown platform $platform" >&2; exit 64 ;;
  esac
fi

app_pid=""
launch() {
  local log="$temp/resume-app-$1.log"
  case "$platform" in
    linux)
      build/linux/x64/release/bundle/model_loading_test_host > "$log" 2>&1 &
      app_pid=$! ;;
    macos)
      build/macos/Build/Products/Release/model_loading_test_host.app/Contents/MacOS/model_loading_test_host \
        > "$log" 2>&1 &
      app_pid=$! ;;
    windows)
      build/windows/x64/runner/Release/model_loading_test_host.exe > "$log" 2>&1 &
      app_pid=$! ;;
    android)
      adb -s "$serial" shell am start -W -n "$package/.MainActivity" > "$log" 2>&1 ;;
    ios)
      # Prints "<bundle>: <pid>"; the app is a process of the Mac.
      xcrun simctl launch "$SIMULATOR_UDID" "$bundle" > "$log" 2>&1
      app_pid=$(sed -n 's/.*: *\([0-9][0-9]*\)$/\1/p' "$log" | tail -n 1) ;;
  esac
}

kill_app() {
  case "$platform" in
    # simctl terminate can leave the app running for seconds, long enough
    # to finish the download, so iOS gets the SIGKILL too.
    linux | macos | ios) kill -KILL "$app_pid" 2> /dev/null ;;
    windows) taskkill //F //IM model_loading_test_host.exe ;;
    android) adb -s "$serial" shell am force-stop "$package" ;;
  esac
}

app_alive() {
  case "$platform" in
    linux | macos | ios) kill -0 "$app_pid" 2> /dev/null ;;
    windows) tasklist //FI "IMAGENAME eq model_loading_test_host.exe" | grep -qi model_loading_test_host ;;
    android) adb -s "$serial" shell pidof "$package" > /dev/null 2>&1 ;;
  esac
}

field() {
  sed -n "s/.*\"$1\":\([0-9]*\).*/\1/p"
}

answers() {
  [ "$(curl -fsS "$url/health" 2> /dev/null)" = ok ]
}

server_log="$temp/resume-server.log"
(cd demo_models && exec dart run tool/serve_resume.dart) > "$server_log" 2>&1 &
for _ in $(seq 1 300); do
  answers && break
  sleep 1
done
answers || { echo "The server did not start:" >&2; cat "$server_log" >&2; exit 1; }

status=1
finish() {
  kill_app > /dev/null 2>&1 || true
  echo "::group::Server log"
  cat "$server_log"
  echo "::endgroup::"
  for log in "$temp"/resume-app-*.log; do
    [ -f "$log" ] || continue
    echo "::group::$(basename "$log")"
    cat "$log"
    echo "::endgroup::"
  done
  curl -fsS "$url/report" > "$temp/resume-report.json" 2> /dev/null || true
  curl -fsS "$url/shutdown" > /dev/null 2>&1 || true
}

case "$platform" in
  linux)
    Xvfb :99 -screen 0 1280x1024x24 > "$temp/xvfb.log" 2>&1 &
    export DISPLAY=:99
    sleep 2 ;;
  android)
    adb -s "$serial" reverse tcp:47123 tcp:47123 || exit 1
    adb -s "$serial" install -r build/app/outputs/flutter-apk/app-debug.apk || exit 1 ;;
  ios)
    xcrun simctl install "$SIMULATOR_UDID" build/ios/iphonesimulator/Runner.app || exit 1 ;;
esac

# The first start: kill it once enough of the file went out.
launch 1
if [ "$platform" = ios ] && [ -z "$app_pid" ]; then
  echo "::error::simctl launch printed no process id."
  finish
  exit 1
fi
sent=0
for _ in $(seq 1 $((wait_seconds * 4))); do
  sent=$(curl -fsS "$url/sent" 2> /dev/null | field sent)
  sent=${sent:-0}
  [ "$sent" -ge "$kill_at" ] && break
  sleep 0.25
done
if [ "$sent" -lt "$kill_at" ]; then
  echo "::error::The first start had only $sent bytes after $wait_seconds seconds."
  finish
  exit 1
fi
echo "Killing the first start at $sent bytes sent."
kill_app
for _ in $(seq 1 40); do
  app_alive || break
  sleep 0.25
done
if app_alive; then
  echo "::error::The app still runs 10 seconds after the kill."
  finish
  exit 1
fi
# Never needed for a SIGKILL, but a lock or a file the system has not let
# go yet would show up here as a fresh download rather than a hang.
sleep 1

# The second start: wait for its result.
launch 2
result=""
for _ in $(seq 1 $((wait_seconds * 2))); do
  result=$(curl -fsS "$url/finished?launch=2" 2> /dev/null)
  [ "$result" = done ] || [ "$result" = error ] && break
  sleep 0.5
done
[ "$result" = done ] || [ "$result" = error ] || echo "::error::The second start reported nothing in $wait_seconds seconds."

verdict=$(curl -fsS "$url/verdict" 2> /dev/null)
echo "$verdict"
if [ "$(printf '%s\n' "$verdict" | head -n 1)" = PASS ]; then status=0; fi
if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
  {
    echo "### Restart test on $platform"
    echo '```'
    echo "$verdict"
    echo '```'
  } >> "$GITHUB_STEP_SUMMARY"
fi
finish
exit "$status"
