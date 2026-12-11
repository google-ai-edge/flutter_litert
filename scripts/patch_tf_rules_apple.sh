#!/bin/sh
# Make rules_apple 3.5.1's Python tools (codesigningtool, bundletool,
# plisttool, ...) use rules_python's py_binary/py_library instead of Bazel's
# built-in ones.
#
# Usage: patch_tf_rules_apple.sh <tf-src>
#
# TF v2.22.0 moved to rules_python 2.2.0 and its .bazelrc sets
# bootstrap_impl=script. The Python toolchain then hands out rules_python's
# launcher templates, which carry placeholders (%interpreter_args%,
# %runtime_venv_symlinks%) that Bazel 7's built-in py_binary never fills in.
# rules_apple 3.5.1 declares its tools with the built-in py_binary, so the
# first SignBinary of a macos_dylib failed with "can't open file
# '%interpreter_args%'" (and with bootstrap_impl=system_python, with
# "dictionary update sequence element #0 has length 1"). Later rules_apple
# releases load these rules from @rules_python; this patch does the same.
#
# It copies patches/rules_apple_rules_python_py_rules.patch into the checkout
# and adds it as patch_file to the build_bazel_rules_apple tf_http_archive
# (sha256 still checked), so bazel patches rules_apple at fetch time. It fails
# if the checkout does not carry rules_apple 3.5.1.
set -eu

tf="$1"
here="$(cd "$(dirname "$0")/.." && pwd)"
patch_name=rules_apple_rules_python_py_rules.patch
ws="$tf/tensorflow/workspace2.bzl"
sha=b4df908ec14868369021182ab191dbd1f40830c9b300650d5dc389e0b9266c8d

grep -q "rules_apple.3.5.1.tar.gz" "$ws" || { echo "$ws does not fetch rules_apple 3.5.1"; exit 1; }
grep -q "sha256 = \"$sha\"" "$ws" || { echo "$ws does not pin rules_apple sha256 $sha"; exit 1; }
if grep -q "$patch_name" "$ws"; then
  echo "already patched"
  exit 0
fi

cp "$here/patches/$patch_name" "$tf/third_party/$patch_name"
# Insert the patch_file line right after rules_apple's sha256 line.
awk -v sha="$sha" -v label="//third_party:$patch_name" '
  { print }
  index($0, "sha256 = \"" sha "\"") { match($0, /^ */); printf "%spatch_file = [\"%s\"],\n", substr($0, 1, RLENGTH), label; n++ }
  END { if (n != 1) exit 1 }
' "$ws" > "$ws.new"
mv "$ws.new" "$ws"
echo "added $patch_name to build_bazel_rules_apple in $ws"
grep -n -B2 -A3 "$patch_name" "$ws"
