#!/usr/bin/env bash
# Checks which runs tool/ios_integration_test.sh tries again, on any machine
# with bash (no Xcode, no Flutter):
#
#   bash tool/check_ios_integration_test.sh
#
# Run it from this app's folder. It puts stand-ins for `flutter` and `xcrun`
# first on the PATH: each `flutter test` prints the next sample log of the
# scenario and exits (or hangs), and `xcrun` records its calls. A scenario
# then checks the script's exit status, how many times it ran `flutter test`
# and how many times it erased the simulator. Only a launch that failed
# before any test started may run again.
set -u

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/bin"

cat > "$work/bin/flutter" << 'EOF'
#!/usr/bin/env bash
n=$(($(cat "$FAKE_IOS/count" 2> /dev/null || echo 0) + 1))
echo "$n" > "$FAKE_IOS/count"
if [ ! -f "$FAKE_IOS/attempt-$n.log" ]; then
  echo "The scenario has no attempt $n."
  exit 1
fi
cat "$FAKE_IOS/attempt-$n.log"
if [ -f "$FAKE_IOS/attempt-$n.hang" ]; then exec sleep 600; fi
exit "$(cat "$FAKE_IOS/attempt-$n.status" 2> /dev/null || echo 0)"
EOF
cat > "$work/bin/xcrun" << 'EOF'
#!/usr/bin/env bash
echo "$*" >> "$FAKE_IOS/xcrun"
EOF
chmod +x "$work/bin/flutter" "$work/bin/xcrun"

test_file=/Users/runner/work/flutter_litert/flutter_litert/example/model_loading_test_host/integration_test/model_loading_test.dart

launch_failure() {
  cat << EOF
00:00 +0: loading $test_file
Running Xcode build...
Xcode build done.                                           93.4s
Failed to launch the app: Error waiting for a debug connection: The log reader stopped unexpectedly, or never started.
01:41 +0 -1: loading $test_file [E]
  Failed to load "$test_file": Unable to start the app on the device.
01:41 +0 -1: Some tests failed.
EOF
}

compile_failure() {
  cat << EOF
00:00 +0: loading $test_file
00:07 +0 -1: loading $test_file [E]
  Failed to load "$test_file": Compilation failed for testPath=$test_file
00:07 +0 -1: Some tests failed.
EOF
}

started() {
  cat << EOF
00:00 +0: loading $test_file
Running Xcode build...
Xcode build done.                                           90.1s
01:35 +0: bundled (modes A and B) bundled files load from the app, without the network
01:36 +1: bundled (modes A and B) notBundled names the file and the command that bundles it
01:38 +2: download (mode C) progress, cache, remove and clearCache
EOF
}

crash_during_a_test() {
  started
  cat << EOF
Lost connection to device.
01:39 +2 -1: download (mode C) progress, cache, remove and clearCache [E]
  TestDeviceException(Shell subprocess terminated unexpectedly)
01:39 +2 -1: Some tests failed.
EOF
}

test_failure() {
  started
  cat << EOF
══╡ EXCEPTION CAUGHT BY FLUTTER TEST FRAMEWORK ╞══
Expected: <2>
  Actual: <1>
01:39 +2 -1: download (mode C) progress, cache, remove and clearCache [E]
01:40 +2 -1: download (mode C) concurrent loads of one file share one download
01:52 +27 -1: Some tests failed.
EOF
}

pass() {
  started
  cat << EOF
01:40 +3: download (mode C) concurrent loads of one file share one download
01:52 +28: All tests passed!
EOF
}

failures=0

# scenario <name> <expected status> <expected flutter runs> <expected erases>
# after the scenario's attempt-<n>.log files were written to $FAKE_IOS.
scenario() {
  local name=$1 want_status=$2 want_runs=$3 want_erases=$4 status runs erases
  PATH="$work/bin:$PATH" SIMULATOR_UDID=FAKE-UDID RUNNER_TEMP="$FAKE_IOS" \
    IOS_POLL_SECONDS=1 IOS_KILL_GRACE_SECONDS=0 IOS_ATTEMPT_TIMEOUT=${timeout:-60} \
    bash tool/ios_integration_test.sh integration_test/model_loading_test.dart \
    > "$FAKE_IOS/output" 2>&1
  status=$?
  runs=$(cat "$FAKE_IOS/count" 2> /dev/null || echo 0)
  erases=$(grep -c '^simctl erase FAKE-UDID$' "$FAKE_IOS/xcrun" 2> /dev/null)
  if [ "$status" -eq "$want_status" ] && [ "$runs" -eq "$want_runs" ] &&
    [ "${erases:-0}" -eq "$want_erases" ]; then
    echo "ok: $name (exit $status, $runs run(s), ${erases:-0} erase(s))"
  else
    echo "FAILED: $name: exit $status, $runs run(s), ${erases:-0} erase(s);" \
      "expected exit $want_status, $want_runs run(s), $want_erases erase(s)"
    sed 's/^/    /' "$FAKE_IOS/output"
    failures=$((failures + 1))
  fi
}

new_scenario() {
  FAKE_IOS=$(mktemp -d "$work/scenario.XXXXXX")
  export FAKE_IOS
  timeout=60
}

new_scenario
pass > "$FAKE_IOS/attempt-1.log"
scenario "every test passes" 0 1 0

new_scenario
launch_failure > "$FAKE_IOS/attempt-1.log"
echo 1 > "$FAKE_IOS/attempt-1.status"
pass > "$FAKE_IOS/attempt-2.log"
scenario "a launch failure before any test is tried again" 0 2 1

new_scenario
for n in 1 2 3; do
  launch_failure > "$FAKE_IOS/attempt-$n.log"
  echo 1 > "$FAKE_IOS/attempt-$n.status"
done
scenario "three launch failures fail" 1 3 3

new_scenario
: > "$FAKE_IOS/attempt-1.log"
echo 1 > "$FAKE_IOS/attempt-1.status"
pass > "$FAKE_IOS/attempt-2.log"
scenario "a run that ends with no output is tried again" 0 2 1

# The next ones would all pass on a second attempt.
new_scenario
compile_failure > "$FAKE_IOS/attempt-1.log"
echo 1 > "$FAKE_IOS/attempt-1.status"
pass > "$FAKE_IOS/attempt-2.log"
scenario "a test file that does not load fails at once" 1 1 0

new_scenario
crash_during_a_test > "$FAKE_IOS/attempt-1.log"
echo 1 > "$FAKE_IOS/attempt-1.status"
pass > "$FAKE_IOS/attempt-2.log"
scenario "a lost connection during a test fails at once" 1 1 0

new_scenario
test_failure > "$FAKE_IOS/attempt-1.log"
echo 1 > "$FAKE_IOS/attempt-1.status"
pass > "$FAKE_IOS/attempt-2.log"
scenario "a failed test fails at once" 1 1 0

new_scenario
started > "$FAKE_IOS/attempt-1.log"
echo 1 > "$FAKE_IOS/attempt-1.status"
pass > "$FAKE_IOS/attempt-2.log"
scenario "a run that ends during a test without a result fails at once" 1 1 0

new_scenario
started > "$FAKE_IOS/attempt-1.log"
: > "$FAKE_IOS/attempt-1.hang"
pass > "$FAKE_IOS/attempt-2.log"
timeout=10
scenario "a run that times out during a test fails at once" 1 1 0

if [ "$failures" -ne 0 ]; then
  echo "tool/ios_integration_test.sh: $failures scenario(s) failed"
  exit 1
fi
echo "tool/ios_integration_test.sh: all scenarios passed"
