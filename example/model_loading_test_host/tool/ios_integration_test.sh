#!/usr/bin/env bash
# Runs one integration test file on the booted iOS simulator $SIMULATOR_UDID:
#
#   bash tool/ios_integration_test.sh integration_test/x_test.dart [flutter test args]
#
# Run it from this app's folder. A launch or connection failure before any
# test ran is tried again on a fresh simulator. Once a test has started
# nothing is tried again: a test that fails, an app that crashes or loses its
# connection during a test, and a run that ends or times out without a
# result all end the run at once, so neither a flaky test nor a crash is
# hidden by a second attempt. The xcrun stand-in in scripts/ios_simulator_launch
# holds the launch until flutter's log stream is connected, as
# device-tests-manual.yml explains.
#
# IOS_ATTEMPT_TIMEOUT (seconds for one attempt, default 2400),
# IOS_POLL_SECONDS (default 5) and IOS_KILL_GRACE_SECONDS (default 30) are
# for tool/check_ios_integration_test.sh, which runs this script against
# sample logs.
set +e
set -u

test_file=$1
shift
root=$(cd ../.. && pwd)
temp=${RUNNER_TEMP:-${TMPDIR:-/tmp}}
attempt_timeout=${IOS_ATTEMPT_TIMEOUT:-2400}
max=3
poll=${IOS_POLL_SECONDS:-5}
grace=${IOS_KILL_GRACE_SECONDS:-30}
launch_gate="$root/scripts/ios_simulator_launch"
export IOS_LAUNCH_GATE_LOG="$temp/ios-launch-gate.log"
infra='(unable to start the app|could not build the application|failed to (install|launch|foreground)|error waiting for a debug connection|lost connection to device|no devices found|no supported devices|(^|[^0-9])0 tests? passed)'
failed='([1-9][0-9]* tests? failed|some tests failed|passed, [1-9][0-9]* failed)'
passed='([1-9][0-9]* tests? passed|All tests passed)'
name=$(basename "$test_file")

# The expanded reporter prints a line when a test starts. "loading ..." lines
# name no test, and a launch that dies ends on "+0 -1: Some tests failed." with
# no test behind it, so neither counts (as in scripts/android_flutter_test.sh).
# Not grep -q at the end: it can SIGPIPE the first grep.
test_started() {
  grep -aE '[0-9]+:[0-9]{2} \+[0-9]+' "$1" |
    grep -v -e ': loading ' -e ': Some tests failed' > /dev/null
}

# Prints what the log says so far: infra, testfail, pass, or nothing yet. It
# reads one copy of the log, so that every pattern sees the same lines: read
# from the growing log itself, a launch failure whose lines arrived between
# two greps was taken for a failed test.
classify() {
  local copy="$1.copy"
  cp "$1" "$copy" 2>/dev/null || return 0
  if grep -qaiE "$infra" "$copy"; then
    # After a test started, the same words mean the app crashed or lost
    # its connection during a test: a failure of the run, not of the launch.
    if test_started "$copy"; then echo testfail; else echo infra; fi
  elif grep -qaiE "$failed" "$copy"; then
    echo testfail
  elif grep -qaE "$passed" "$copy"; then
    echo pass
  fi
}

for attempt in $(seq 1 "$max"); do
  log="$temp/ios-${name%.dart}-attempt-$attempt.log"
  rm -f "$log" "$IOS_LAUNCH_GATE_LOG"
  echo "::group::iOS $name (attempt $attempt/$max)"
  PATH="$launch_gate:$PATH" flutter test --reporter expanded "$test_file" \
    -d "$SIMULATOR_UDID" "$@" > "$log" 2>&1 &
  pid=$!
  verdict=""
  elapsed=0
  while [ "$elapsed" -lt "$attempt_timeout" ]; do
    verdict=$(classify "$log")
    [ -n "$verdict" ] && break
    kill -0 "$pid" 2>/dev/null || { verdict="exited"; break; }
    sleep "$poll"; elapsed=$((elapsed+poll))
  done
  kill -TERM "$pid" 2>/dev/null; sleep "$grace"; kill -KILL "$pid" 2>/dev/null; wait "$pid" 2>/dev/null
  # A run that ended between two looks at its log, or timed out: what its
  # whole log says.
  if [ -z "$verdict" ] || [ "$verdict" = "exited" ]; then
    final=$(classify "$log")
    [ -n "$final" ] && verdict=$final
  fi
  cat "$log"
  cat "$IOS_LAUNCH_GATE_LOG" 2>/dev/null
  echo "::endgroup::"
  if grep -qaE "$passed" "$log" && ! grep -qaiE "$infra|$failed" "$log"; then verdict="pass"; fi
  if [ "$verdict" = "pass" ]; then echo "passed on attempt $attempt"; exit 0; fi
  # The log of a run that ended ("exited") or timed out ("") says nothing:
  # with a test started that is a failure too. An "infra" verdict was
  # reached before any test started and stays one, whatever the ended run
  # still printed.
  if [ "$verdict" != "infra" ] && test_started "$log"; then verdict="testfail"; fi
  if [ "$verdict" = "testfail" ]; then echo "::error::iOS test failure on attempt $attempt"; exit 1; fi
  echo "::warning::iOS attempt $attempt did not start its tests (${verdict:-timeout}); trying again on a fresh simulator"
  pkill -9 xcodebuild 2>/dev/null || true
  xcrun simctl shutdown "$SIMULATOR_UDID" 2>/dev/null || true
  xcrun simctl erase "$SIMULATOR_UDID" 2>/dev/null || true
  xcrun simctl boot "$SIMULATOR_UDID" 2>/dev/null || true
  xcrun simctl bootstatus "$SIMULATOR_UDID" -b
done
echo "::error::iOS failed after $max attempts"
exit 1
