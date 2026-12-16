#!/usr/bin/env bash
# Prints the numbers of the large real model check from a test log, and
# writes them to the job summary on GitHub Actions:
#
#   bash tool/real_model_summary.sh <log>
#
# real_model_test.dart prints them as one line starting with REAL_MODEL, also
# when it fails. It is only called for a run that was asked to do the check,
# so a log without that line fails: the test did not run (it is skipped when
# the build names no real model), whatever the test command reported.
set -u

line=$(grep -ao 'REAL_MODEL {.*}' "$1" 2> /dev/null | tail -n 1)
if [ -z "$line" ]; then
  echo "::error::No REAL_MODEL line in $1: the large real model check did not run."
  exit 1
fi
echo "$line"
if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
  {
    echo "### Large real model check (${RUNNER_OS:-local})"
    echo
    echo '```'
    echo "$line"
    echo '```'
  } >> "$GITHUB_STEP_SUMMARY"
fi
