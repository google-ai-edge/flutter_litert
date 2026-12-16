#!/usr/bin/env bash
# Runs the large real model check on the running Android emulator when
# REAL_MODEL_RUN is true, and does nothing otherwise:
#
#   REAL_MODEL_RUN=true bash tool/android_real_model_test.sh
#
# Run it from this app's folder, with the model fetched to
# ../../real-model/$REAL_MODEL_NAME and REAL_MODEL_SIZE, REAL_MODEL_SHA256
# and REAL_MODEL_RATE set (model-loading.yml). The demo model server runs on
# the runner, and `adb reverse` makes it 127.0.0.1:47123 inside the
# emulator too, so the app does not start its own. It fails when the test
# fails and when its log has no REAL_MODEL result line (the check did not
# run).
set -u

[ "${REAL_MODEL_RUN:-false}" = true ] || exit 0

serial=${ANDROID_TEST_SERIAL:-emulator-5554}
export DEMO_REAL_MODEL="$(cd ../../real-model && pwd)/$REAL_MODEL_NAME"
export DEMO_REAL_RATE=$REAL_MODEL_RATE
adb -s "$serial" reverse tcp:47123 tcp:47123 || exit 1
adb -s "$serial" shell df -h /data || true
log=${RUNNER_TEMP:-${TMPDIR:-/tmp}}/real-model-android.log
bash tool/with_demo_server.sh bash ../../scripts/android_flutter_test.sh \
  integration_test/real_model_test.dart --timeout 1200s \
  --dart-define=REAL_MODEL="$REAL_MODEL_NAME" \
  --dart-define=REAL_MODEL_SIZE="$REAL_MODEL_SIZE" \
  --dart-define=REAL_MODEL_SHA256="$REAL_MODEL_SHA256" 2>&1 | tee "$log"
status=${PIPESTATUS[0]}
adb -s "$serial" reverse --remove tcp:47123 || true
bash tool/real_model_summary.sh "$log" || status=1
exit "$status"
