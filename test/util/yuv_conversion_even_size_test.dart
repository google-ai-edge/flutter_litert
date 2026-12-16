import 'dart:typed_data';

import 'package:flutter_litert/flutter_litert.dart';
import 'package:flutter_test/flutter_test.dart';

import 'yuv_conversion_4_4_0.dart';

/// Pins `packYuv420` for even-size frames against the 4.4.0 implementation
/// ([packYuv420V440]). Odd sizes returned null in 4.4.0 and are covered by
/// yuv_conversion_test.dart and yuv_odd_chroma_test.dart.
///
/// The output must be byte-identical to 4.4.0 for every input, with one
/// deliberate exception: 4.5.0 reads the final U sample of an NV21 frame
/// from the U plane when the V plane's buffer ends before it (4.4.0 packed
/// that byte as zero).
void main() {
  /// What 4.5.0 must return for an even-size frame: the 4.4.0 bytes, with
  /// the final NV21 U sample taken from the U plane when the V plane does
  /// not hold it and the U plane does. Returns whether that byte was read
  /// from the U plane.
  (Uint8List, bool) expectedFrom440({
    required int width,
    required int height,
    required YuvPlane y,
    required YuvPlane u,
    YuvPlane? v,
  }) {
    final old = packYuv420V440(width: width, height: height, y: y, u: u, v: v)!;
    final expected = Uint8List.fromList(old.bytes);
    bool fromUPlane = false;
    if (v != null && u.pixelStride == 2) {
      final int lastRow = height ~/ 2 - 1;
      final int inV = lastRow * v.rowStride + width - 1;
      final int inU = lastRow * u.rowStride + width - 2;
      if (inV >= v.bytes.length && inU >= 0 && inU < u.bytes.length) {
        expected[expected.length - 1] = u.bytes[inU];
        fromUPlane = true;
      }
    }
    return (expected, fromUPlane);
  }

  test('even sizes pack as in 4.4.0, for whole, padded, short and truncated '
      'planes', () {
    // A small linear congruential generator whose products stay exact in
    // JavaScript doubles, so web runs see the same cases as the VM.
    int state = 4242;
    int next(int n) {
      state = (state * 75 + 74) % 65537;
      return state % n;
    }

    // Samples are never zero, so a zero in the output is a zero fill.
    Uint8List samples(int length) =>
        Uint8List.fromList(List.generate(length, (_) => 1 + next(255)));

    int strideFor(int rowBytes) => switch (next(10)) {
      0 || 1 || 2 || 3 => rowBytes,
      4 => rowBytes + 1 + next(9),
      5 => (rowBytes + 63) & ~63,
      6 => ((rowBytes + 63) & ~63) + 64,
      7 => rowBytes - 1 - next(rowBytes),
      8 => 0,
      _ => rowBytes + 2,
    };

    // How long a plane of [rows] rows is: whole rows, up to its last
    // sample, one byte short of that, longer than needed, or cut anywhere.
    int lengthFor(int stride, int rows, int rowBytes) {
      final int whole = stride * rows;
      final int toLastSample = stride * (rows - 1) + rowBytes;
      final int length = switch (next(10)) {
        0 || 1 || 2 => whole,
        3 || 4 => toLastSample,
        5 => toLastSample - 1,
        6 => whole + 1 + next(9),
        7 => 0,
        _ => next(whole + 2),
      };
      return length < 0 ? 0 : length;
    }

    const sizes = [(2, 2), (4, 2), (2, 4), (4, 4), (6, 4), (8, 6), (34, 18)];
    final seen = <YuvLayout, int>{};
    int lastUFromUPlane = 0;
    int zeroFilled = 0;

    for (int i = 0; i < 6000; i++) {
      final (w, h) = sizes[next(sizes.length)];
      final layout = YuvLayout.values[next(YuvLayout.values.length)];
      final int chromaRow = layout == YuvLayout.i420 ? w ~/ 2 : w;
      final int chromaStep = layout == YuvLayout.i420 ? 1 : 2;

      final int yStride = strideFor(w);
      final YuvPlane y = (
        bytes: samples(lengthFor(yStride, h, w)),
        rowStride: yStride,
        pixelStride: 1,
      );
      final int uStride = strideFor(chromaRow);
      YuvPlane u = (
        bytes: samples(lengthFor(uStride, h ~/ 2, chromaRow)),
        rowStride: uStride,
        pixelStride: chromaStep,
      );
      YuvPlane? v;
      if (layout == YuvLayout.nv21 && next(2) == 0) {
        // As Android exposes semi-planar chroma: U and V view the same
        // memory one byte apart.
        final Uint8List shared = samples(u.bytes.length + 1);
        final int cut = next(3);
        final int length = shared.length - 1 - cut < 0
            ? 0
            : shared.length - 1 - cut;
        u = (
          bytes: Uint8List.sublistView(shared, 1, 1 + length),
          rowStride: uStride,
          pixelStride: 2,
        );
        v = (
          bytes: Uint8List.sublistView(shared, 0, length),
          rowStride: uStride,
          pixelStride: 2,
        );
      } else if (layout != YuvLayout.nv12) {
        final int vStride = strideFor(chromaRow);
        v = (
          bytes: samples(lengthFor(vStride, h ~/ 2, chromaRow)),
          rowStride: vStride,
          pixelStride: chromaStep,
        );
      }

      final reason =
          'case $i: ${layout.name} ${w}x$h, '
          'y ${y.bytes.length}/${y.rowStride}, '
          'u ${u.bytes.length}/${u.rowStride}, '
          'v ${v?.bytes.length}/${v?.rowStride}';
      final (expected, fromUPlane) = expectedFrom440(
        width: w,
        height: h,
        y: y,
        u: u,
        v: v,
      );

      final packed = packYuv420(width: w, height: h, y: y, u: u, v: v)!;
      expect(packed.layout, layout, reason: reason);
      expect(packed.width, w, reason: reason);
      expect(packed.height, h, reason: reason);
      expect(packed.visibleWidth, w, reason: reason);
      expect(packed.visibleHeight, h, reason: reason);
      expect(packed.bytes, expected, reason: reason);

      // Over a reused buffer holding stale bytes, too.
      final reuse = Uint8List(expected.length)
        ..fillRange(0, expected.length, 0xAB);
      packYuv420(width: w, height: h, y: y, u: u, v: v, into: reuse);
      expect(reuse, expected, reason: '$reason, into');

      seen[layout] = (seen[layout] ?? 0) + 1;
      if (fromUPlane) lastUFromUPlane++;
      if (expected.contains(0)) zeroFilled++;
    }

    // The cases really covered each layout, truncated planes, and the one
    // byte that differs from 4.4.0.
    for (final layout in YuvLayout.values) {
      expect(seen[layout], greaterThan(1000), reason: layout.name);
    }
    expect(zeroFilled, greaterThan(1000));
    expect(lastUFromUPlane, greaterThan(100));
  });

  test('NV21 with an unusable U row stride packs as in 4.4.0', () {
    // 4.4.0 never read the U plane of an NV21 frame. A negative row stride
    // there must not make the read of the final U sample throw.
    const w = 4, h = 4;
    final yBytes = Uint8List.fromList(List.generate(w * h, (i) => i + 1));
    final vu = Uint8List.fromList([200, 100, 201, 101, 202, 102, 203]);
    final YuvPlane y = (bytes: yBytes, rowStride: w, pixelStride: 1);
    final YuvPlane u = (bytes: vu, rowStride: -8, pixelStride: 2);
    final YuvPlane v = (bytes: vu, rowStride: w, pixelStride: 2);

    final packed = packYuv420(width: w, height: h, y: y, u: u, v: v)!;

    expect(
      packed.bytes,
      packYuv420V440(width: w, height: h, y: y, u: u, v: v)!.bytes,
    );
    expect(packed.bytes.last, 0);
  });

  test('sizes 4.4.0 rejected for being non-positive are still rejected', () {
    final YuvPlane p = (bytes: Uint8List(64), rowStride: 8, pixelStride: 1);
    for (final (w, h) in [(0, 4), (4, 0), (-2, 4), (4, -2), (0, 0)]) {
      expect(packYuv420V440(width: w, height: h, y: p, u: p), isNull);
      expect(packYuv420(width: w, height: h, y: p, u: p), isNull);
    }
  });
}
