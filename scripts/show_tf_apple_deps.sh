#!/bin/sh
# Prints, after a bazel build of a TensorFlow checkout, what bazel actually
# fetched for two dependencies flutter_litert patches on Apple platforms, so
# the build log proves whether each patch is still needed and still applied.
#
# Usage: show_tf_apple_deps.sh <tf-src> [--require-pthreadpool-patch]
#
#   - pthreadpool: whether the compiled source carries
#     patches/pthreadpool_apple_spin.patch (scripts/patch_tf_pthreadpool.sh).
#     With --require-pthreadpool-patch, a missing patch fails the step.
#   - rules_apple: whether its tools load py_binary from rules_python
#     (patches/rules_apple_rules_python_py_rules.patch).
#   - rules_cc: its version, and whether its all_cc_compile_actions group
#     already lists objc-compile and objc++-compile. If it does,
#     patches/apple_support_objc_compile_actions.patch adds nothing (it only
#     appends the actions that group lacks).
#
# Reads files under bazel's output base; it builds and fetches nothing.
set -eu

tf="$1"
require_pp="${2:-}"
ext="$(cd "$tf" && USE_BAZEL_VERSION="${BAZEL_VERSION:-}" bazelisk info output_base 2>/dev/null)/external"
echo "external: $ext"

pp="$ext/pthreadpool"
if [ -f "$pp/src/pthreads.c" ]; then
  if grep -q "Take the mutex only to sleep" "$pp/src/pthreads.c" &&
    grep -q "defined(__APPLE__)" "$pp/src/threadpool-common.h"; then
    echo "pthreadpool: pthreadpool_apple_spin.patch is applied"
    grep -n -A11 "defined(__APPLE__)" "$pp/src/threadpool-common.h" | grep "#define"
  else
    echo "pthreadpool: pthreadpool_apple_spin.patch is NOT applied"
    [ "$require_pp" = "--require-pthreadpool-patch" ] && exit 1
  fi
  if [ -f "$pp/src/gcd.c" ]; then
    echo "pthreadpool: has a GCD backend (src/gcd.c)"
  else
    echo "pthreadpool: no GCD backend (src/gcd.c absent)"
  fi
else
  echo "pthreadpool: not fetched by this build"
  [ "$require_pp" = "--require-pthreadpool-patch" ] && exit 1
fi

ra="$ext/build_bazel_rules_apple"
if [ -f "$ra/tools/codesigningtool/BUILD" ]; then
  if grep -q "@rules_python//python:py_binary.bzl" "$ra/tools/codesigningtool/BUILD"; then
    echo "rules_apple: rules_apple_rules_python_py_rules.patch is applied"
  else
    echo "rules_apple: tools use Bazel's built-in py_binary (rules_apple_rules_python_py_rules.patch NOT applied)"
  fi
else
  echo "rules_apple: not fetched by this build"
fi

rc="$ext/rules_cc"
if [ -f "$rc/cc/action_names.bzl" ]; then
  # The release tarball's MODULE.bazel may say 0.0.0; the pins in the TF
  # checkout say which archives TF asks for, the first one declared wins.
  echo "rules_cc: MODULE.bazel version $(sed -n '/^module(/,/)/s/.*version = "\([^"]*\)".*/\1/p' "$rc/MODULE.bazel" 2>/dev/null | head -1)"
  grep -n -o 'rules_cc-[0-9][0-9.]*' "$tf"/tensorflow/workspace*.bzl "$tf"/WORKSPACE 2>/dev/null | sort -u || true
  blocks() {
    awk -v start="$1" '$0 ~ "^" start " = " {p=1} p {print} p && /^]/ {exit}' "$rc/cc/action_names.bzl"
  }
  compile=$(blocks ALL_CPP_COMPILE_ACTION_NAMES; blocks ALL_CC_COMPILE_ACTION_NAMES)
  link=$(blocks CC_LINK_EXECUTABLE_ACTION_NAMES)
  if printf '%s\n' "$compile" | grep -q "objc_compile" &&
    printf '%s\n' "$compile" | grep -q "objcpp_compile" &&
    printf '%s\n' "$link" | grep -q "objc_executable"; then
    echo "rules_cc: all_cc_compile_actions has objc-compile and objc++-compile, cc_link_executable_actions has objc-executable: the apple_support patch adds nothing"
  else
    echo "rules_cc: objc actions missing from its action groups: the apple_support patch is needed"
  fi
else
  echo "rules_cc: not found at $rc"
fi
