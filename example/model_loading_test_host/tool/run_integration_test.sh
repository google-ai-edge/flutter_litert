#!/usr/bin/env bash
# Runs an integration test command once and fails unless it both exits with
# 0 and reports that every test passed:
#
#   bash tool/run_integration_test.sh flutter test --reporter expanded \
#     integration_test/model_loading_test.dart -d macos
#
# The expanded reporter ends with "All tests passed!"; on GitHub Actions
# flutter test would otherwise pick its github reporter.
#
# The run is never tried again: a failed test fails the job.
set -u

log=${RUNNER_TEMP:-${TMPDIR:-/tmp}}/model-loading-integration.log
"$@" 2>&1 | tee "$log"
status=${PIPESTATUS[0]}

if [ "$status" -ne 0 ] \
  || grep -qa "Some tests failed" "$log" \
  || ! grep -qa "All tests passed" "$log"; then
  echo "::error::the model loading integration test failed (exit code $status)"
  exit 1
fi
