#!/bin/sh
# Make tensorflow/lite/ios/ios.bzl loadable outside Google (TF v2.22.0).
#
# Usage: patch_tf_ios_bzl.sh <tf-src>
#
# TF v2.22.0's tensorflow/lite/ios/ios.bzl loads apple_static_xcframework from
# a Google-internal label that the public tree does not have:
#   load("//tools/build_defs/apple:apple_xcframework.bzl", "apple_static_xcframework")
# so every target in //tensorflow/lite/ios fails to load with "'tools/build_defs/apple'
# is not a package" (build-tflite-ios.yml run 48699770775). TF master still has
# the line. rules_apple exports the same rule from //apple:apple.bzl, so this
# points the load there. Only tflite_ios_xcframework uses the rule; the
# frameworks this repo builds (ios_static_framework) do not.
#
# A checkout without the internal load (v2.21.0 and earlier) is left as is.
set -eu

tf="$1"
bzl="$tf/tensorflow/lite/ios/ios.bzl"
internal='load("//tools/build_defs/apple:apple_xcframework.bzl", "apple_static_xcframework")'
public='load("@build_bazel_rules_apple//apple:apple.bzl", "apple_static_xcframework")'

if grep -qxF "$public" "$bzl"; then
  echo "already patched"
  exit 0
fi
if ! grep -qxF "$internal" "$bzl"; then
  echo "$bzl has no Google-internal apple_static_xcframework load; nothing to do"
  exit 0
fi
awk -v internal="$internal" -v public="$public" '
  $0 == internal { print public; n++; next }
  { print }
  END { if (n != 1) exit 1 }
' "$bzl" > "$bzl.new"
mv "$bzl.new" "$bzl"
echo "pointed apple_static_xcframework at rules_apple in $bzl"
grep -n "apple_static_xcframework\"" "$bzl"
