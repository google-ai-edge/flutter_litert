import 'dart:typed_data';

import 'package:flutter_litert/flutter_litert.dart';
import 'package:flutter_test/flutter_test.dart';

import 'yuv_frames.dart';

/// Odd-size YUV420 frames whose chroma planes are not the rounded-up size
/// `packYuv420` copies as it is: planes rounded down (Android 6 to 11),
/// planes larger than needed, and planes with no chroma at all.
void main() {
  /// Checks that [packed] is [frame] packed at the next even size, with every
  /// chroma value taken from the nearest sample the source really holds.
  void expectPacked(PackedYuv packed, YuvTestFrame frame) {
    expect(packed.layout, frame.layout);
    expect(packed.width, frame.packedWidth);
    expect(packed.height, frame.packedHeight);
    expect(packed.visibleWidth, frame.width);
    expect(packed.visibleHeight, frame.height);
    expect(packed.bytes, frame.expectedPacked());

    // What a YUV-to-BGR conversion of the packed buffer sees at each visible
    // pixel must be that pixel's own luma and the nearest real chroma.
    for (int py = 0; py < frame.height; py++) {
      for (int px = 0; px < frame.width; px++) {
        final got = packedSampleAt(
          packed.bytes,
          frame.layout,
          packed.width,
          packed.height,
          px,
          py,
        );
        if (got != frame.sampleAt(px, py)) {
          fail(
            'pixel ($px, $py): got $got, expected ${frame.sampleAt(px, py)}',
          );
        }
      }
    }

    // Over a reused buffer holding stale bytes the result is the same: every
    // byte is written.
    final reuse = Uint8List(packed.bytes.length)
      ..fillRange(0, packed.bytes.length, 0xAB);
    expect(frame.pack(into: reuse)!.bytes, packed.bytes);
  }

  Uint8List bytes(List<int> values) => Uint8List.fromList(values);

  /// A 5x5 luma plane holding 1..25, and its packing at 6x6.
  final luma5 = bytes(List.generate(25, (i) => i + 1));
  const packedLuma5 = [
    1, 2, 3, 4, 5, 5, //
    6, 7, 8, 9, 10, 10, //
    11, 12, 13, 14, 15, 15, //
    16, 17, 18, 19, 20, 20, //
    21, 22, 23, 24, 25, 25, //
    21, 22, 23, 24, 25, 25, //
  ];

  group('packYuv420 - odd size, chroma rounded down, byte by byte', () {
    test('NV12 5x5 with 2x2 chroma and a tight row stride', () {
      // The row stride (4) cannot hold the three pairs of a rounded-up row
      // and the plane has no third row. The last column must repeat (11, 21)
      // and (13, 23), not take the next row's pair, and the last row must
      // repeat the second one, not come back zero.
      final packed = packYuv420(
        width: 5,
        height: 5,
        y: (bytes: luma5, rowStride: 5, pixelStride: 1),
        u: (
          bytes: bytes([10, 20, 11, 21, 12, 22, 13, 23]),
          rowStride: 4,
          pixelStride: 2,
        ),
      )!;

      expect(packed.layout, YuvLayout.nv12);
      expect(packed.bytes, [
        ...packedLuma5,
        10, 20, 11, 21, 11, 21, //
        12, 22, 13, 23, 13, 23, //
        12, 22, 13, 23, 13, 23, //
      ]);
    });

    test('NV21 5x5 with 2x2 chroma, planes cut at the last sample', () {
      // Chroma memory V0 U0 V1 U1 / V2 U2 V3 U3. The V plane stops at V3,
      // so U3 comes from the U plane, where it is the last byte.
      final vu = bytes([200, 100, 201, 101, 202, 102, 203, 103]);
      final packed = packYuv420(
        width: 5,
        height: 5,
        y: (bytes: luma5, rowStride: 5, pixelStride: 1),
        u: (bytes: Uint8List.sublistView(vu, 1), rowStride: 4, pixelStride: 2),
        v: (
          bytes: Uint8List.sublistView(vu, 0, 7),
          rowStride: 4,
          pixelStride: 2,
        ),
      )!;

      expect(packed.layout, YuvLayout.nv21);
      expect(packed.bytes, [
        ...packedLuma5,
        200, 100, 201, 101, 201, 101, //
        202, 102, 203, 103, 203, 103, //
        202, 102, 203, 103, 203, 103, //
      ]);
    });

    test('NV21 5x5 as Android 6 to 11 delivers it, rows padded to 8', () {
      // Each chroma plane is rowStride * (5 ~/ 2 - 1) + 2 * (5 ~/ 2 - 1) + 1
      // = 11 bytes. The row stride has room for a third pair, so only the
      // plane length shows that each row holds two. The padding (0xEE) must
      // not reach the packed buffer.
      const p = paddingByte;
      final vu = bytes([
        200, 100, 201, 101, p, p, p, p, //
        202, 102, 203, 103, p, p, p, p, //
      ]);
      final packed = packYuv420(
        width: 5,
        height: 5,
        y: (bytes: luma5, rowStride: 5, pixelStride: 1),
        u: (
          bytes: Uint8List.sublistView(vu, 1, 12),
          rowStride: 8,
          pixelStride: 2,
        ),
        v: (
          bytes: Uint8List.sublistView(vu, 0, 11),
          rowStride: 8,
          pixelStride: 2,
        ),
      )!;

      expect(packed.bytes, [
        ...packedLuma5,
        200, 100, 201, 101, 201, 101, //
        202, 102, 203, 103, 203, 103, //
        202, 102, 203, 103, 203, 103, //
      ]);
    });

    test('I420 5x5 with 2x2 chroma, tight and padded rows', () {
      const p = paddingByte;
      final cases = <String, (Uint8List, Uint8List, int)>{
        'tight rows': (bytes([50, 51, 52, 53]), bytes([150, 151, 152, 153]), 2),
        // Android 6 to 11: 4 * (2 - 1) + (2 - 1) + 1 = 6 bytes per plane.
        'rows padded to 4': (
          bytes([50, 51, p, p, 52, 53]),
          bytes([150, 151, p, p, 152, 153]),
          4,
        ),
      };
      for (final MapEntry(key: label, value: (u, v, stride)) in cases.entries) {
        final packed = packYuv420(
          width: 5,
          height: 5,
          y: (bytes: luma5, rowStride: 5, pixelStride: 1),
          u: (bytes: u, rowStride: stride, pixelStride: 1),
          v: (bytes: v, rowStride: stride, pixelStride: 1),
        )!;

        expect(packed.layout, YuvLayout.i420, reason: label);
        expect(packed.bytes, [
          ...packedLuma5,
          50, 51, 51, 52, 53, 53, 52, 53, 53, //
          150, 151, 151, 152, 153, 153, 152, 153, 153, //
        ], reason: label);
      }
    });

    test('NV12 with full padded rows and rounded-down columns reads the last '
        'column from the padding', () {
      // The one layout that cannot be recognised: the row stride has room
      // for the rounded-up row and the plane runs to the end of its last
      // row, exactly like a rounded-up plane. The last column's chroma is
      // then whatever the padding holds. The missing third row still
      // repeats the second.
      const p = paddingByte;
      final packed = packYuv420(
        width: 5,
        height: 5,
        y: (bytes: luma5, rowStride: 5, pixelStride: 1),
        u: (
          bytes: bytes([
            10, 20, 11, 21, p, p, p, p, //
            12, 22, 13, 23, p, p, p, p, //
          ]),
          rowStride: 8,
          pixelStride: 2,
        ),
      )!;

      expect(packed.bytes, [
        ...packedLuma5,
        10, 20, 11, 21, p, p, //
        12, 22, 13, 23, p, p, //
        12, 22, 13, 23, p, p, //
      ]);
    });
  });

  group('packYuv420 - odd size as Android 6 to 11 delivers it', () {
    // width ~/ 2 by height ~/ 2 chroma samples, each chroma plane exactly
    // rowStride * (height ~/ 2 - 1) + pixelStride * (width ~/ 2 - 1) + 1
    // bytes long.
    const sizes = [
      (641, 481),
      (641, 480),
      (640, 481),
      (5, 5),
      (3, 3),
      (7, 3),
      (3, 7),
      (5, 4),
      (4, 5),
      (3, 2),
      (2, 3),
    ];

    for (final layout in [YuvLayout.nv21, YuvLayout.i420]) {
      final int step = layout == YuvLayout.i420 ? 1 : 2;
      for (final (w, h) in sizes) {
        final strides = <String, (int, int)>{
          // No room for one more sample in a row.
          'tight rows': (w, step * (w ~/ 2)),
          // Room for the sample a rounded-up row would have.
          'rows one sample wider': (w + 1, step * (w ~/ 2 + 1)),
          // The usual case: chroma rows as wide as padded luma rows.
          '64-aligned rows': (align64(w), align64(w) * step ~/ 2),
          '64-aligned rows + 64': (
            align64(w) + 64,
            (align64(w) + 64) * step ~/ 2,
          ),
        };
        for (final MapEntry(key: label, value: (ys, cs)) in strides.entries) {
          test('${layout.name} ${w}x$h, $label', () {
            final frame = YuvTestFrame.android(
              layout: layout,
              width: w,
              height: h,
              yRowStride: ys,
              chromaRowStride: cs,
              seed: w * 17 + h,
            );
            expectPacked(frame.pack()!, frame);
          });
        }
      }
    }

    test('NV21 with chroma rows as wide as an odd luma row', () {
      // A row stride of 5 holds two VU pairs and one byte: not a third pair.
      final frame = YuvTestFrame.android(
        layout: YuvLayout.nv21,
        width: 5,
        height: 5,
        chromaRowStride: 5,
      );
      expectPacked(frame.pack()!, frame);
    });
  });

  group('packYuv420 - odd size, chroma rounded down in one dimension or '
      'both', () {
    const sizes = [(5, 5), (5, 4), (4, 5), (7, 3), (33, 17), (641, 481)];
    for (final layout in YuvLayout.values) {
      final int step = layout == YuvLayout.i420 ? 1 : 2;
      for (final (w, h) in sizes) {
        final int ceilW = (w + 1) ~/ 2, ceilH = (h + 1) ~/ 2;
        for (final (cw, ch) in {
          (w ~/ 2, h ~/ 2),
          (w ~/ 2, ceilH),
          (ceilW, h ~/ 2),
        }) {
          if (cw == ceilW && ch == ceilH) continue;
          final strides = <String, int>{
            'tight rows': step * cw,
            'rows of the rounded-up size': step * ceilW,
            '64-aligned rows': align64(step * ceilW),
            '64-aligned rows + 64': align64(step * ceilW) + 64,
          };
          for (final MapEntry(key: label, value: cs) in strides.entries) {
            for (final end in ChromaEnd.values) {
              // Rounded-down columns in full rows that have room for one
              // more sample look exactly like a rounded-up plane: covered
              // by 'reads the last column from the padding' above.
              if (cw < ceilW &&
                  end == ChromaEnd.fullRows &&
                  cs >= step * ceilW) {
                continue;
              }
              test('${layout.name} ${w}x$h, chroma ${cw}x$ch, $label, '
                  '${end.name}', () {
                final frame = YuvTestFrame(
                  layout: layout,
                  width: w,
                  height: h,
                  yRowStride: align64(w),
                  chromaRowStride: cs,
                  chromaWidth: cw,
                  chromaHeight: ch,
                  chromaEnd: end,
                  seed: w * 13 + h + cw,
                );
                expectPacked(frame.pack()!, frame);
              });
            }
          }
        }
      }
    }
  });

  group('packYuv420 - odd size, planes larger than the rounded-up size', () {
    // An Android image cropped to an odd size keeps the planes of its even
    // buffer, which hold more chroma than the frame needs.
    for (final layout in YuvLayout.values) {
      final int step = layout == YuvLayout.i420 ? 1 : 2;
      for (final (w, h) in [(5, 5), (5, 4), (4, 5), (641, 481)]) {
        final int cw = (w + 1) ~/ 2 + 1, ch = (h + 1) ~/ 2 + 1;
        for (final cs in [step * cw, align64(step * cw)]) {
          for (final end in ChromaEnd.values) {
            test('${layout.name} ${w}x$h, chroma ${cw}x$ch, row stride $cs, '
                '${end.name}', () {
              final frame = YuvTestFrame(
                layout: layout,
                width: w,
                height: h,
                yRowStride: align64(w + 1),
                chromaRowStride: cs,
                chromaWidth: cw,
                chromaHeight: ch,
                chromaEnd: end,
                seed: w + h,
              );
              expectPacked(frame.pack()!, frame);
            });
          }
        }
      }
    }
  });

  group('packYuv420 - odd size, NV21 whose U plane lacks the last U', () {
    // The V plane stops at its last V sample and the U plane, which should
    // hold the U that completes the pair, is too short for it. An odd-size
    // frame repeats the nearest U it has.
    test('repeats the U of the pair to the left', () {
      final packed = packYuv420(
        width: 5,
        height: 5,
        y: (bytes: luma5, rowStride: 5, pixelStride: 1),
        u: (bytes: bytes([100, 201, 101]), rowStride: 4, pixelStride: 2),
        v: (
          bytes: bytes([200, 100, 201, 101, 202, 102, 203]),
          rowStride: 4,
          pixelStride: 2,
        ),
      )!;

      expect(packed.bytes.sublist(36), [
        200, 100, 201, 101, 201, 101, //
        202, 102, 203, 102, 203, 102, //
        202, 102, 203, 102, 203, 102, //
      ]);
    });

    test('repeats the U of the pair above when the row has one pair', () {
      // 3x5 with 1x2 chroma: V0 U0 / V1, and no U1 anywhere.
      final packed = packYuv420(
        width: 3,
        height: 5,
        y: (bytes: Uint8List(15), rowStride: 3, pixelStride: 1),
        u: (bytes: bytes([100]), rowStride: 2, pixelStride: 2),
        v: (bytes: bytes([200, 100, 201]), rowStride: 2, pixelStride: 2),
      )!;

      expect(packed.bytes.sublist(4 * 6), [
        200, 100, 200, 100, //
        201, 100, 201, 100, //
        201, 100, 201, 100, //
      ]);
    });

    test('leaves zero when the frame has no other U', () {
      // 3x3 with a single V sample and an empty U plane.
      final reuse = Uint8List(4 * 4 * 3 ~/ 2)..fillRange(0, 24, 0xAB);
      final packed = packYuv420(
        width: 3,
        height: 3,
        y: (bytes: Uint8List(9), rowStride: 3, pixelStride: 1),
        u: (bytes: Uint8List(0), rowStride: 2, pixelStride: 2),
        v: (bytes: bytes([200]), rowStride: 2, pixelStride: 2),
        into: reuse,
      )!;

      expect(packed.bytes.sublist(16), [200, 0, 200, 0, 200, 0, 200, 0]);
    });
  });

  group('packYuv420 - odd size, no chroma sample at all', () {
    test('a source rounding 7x1 and 1x7 down has no chroma: zero chroma', () {
      for (final layout in YuvLayout.values) {
        for (final (w, h) in [(7, 1), (1, 7), (1, 1)]) {
          final frame = YuvTestFrame(
            layout: layout,
            width: w,
            height: h,
            chromaRowStride: 64,
            chromaWidth: w ~/ 2,
            chromaHeight: h ~/ 2,
          );
          final reason = '${layout.name} ${w}x$h';
          expect(frame.planes[1].bytes, isEmpty, reason: reason);

          final int size = frame.packedWidth * frame.packedHeight;
          final reuse = Uint8List(size * 3 ~/ 2)
            ..fillRange(0, size * 3 ~/ 2, 0xAB);
          final packed = frame.pack(into: reuse)!;

          expect(packed.layout, layout, reason: reason);
          expect(packed.bytes, frame.expectedPacked(), reason: reason);
          expect(
            packed.bytes.sublist(size),
            List.filled(size ~/ 2, 0),
            reason: reason,
          );
        }
      }
    });

    test('a chroma row stride of zero or less packs zero chroma', () {
      for (final layout in YuvLayout.values) {
        for (final stride in [0, -4]) {
          final frame = YuvTestFrame(layout: layout, width: 5, height: 3);
          final planes = [
            frame.planes[0],
            for (final p in frame.planes.skip(1))
              (bytes: p.bytes, rowStride: stride, pixelStride: p.pixelStride),
          ];
          final packed = packYuv420(
            width: 5,
            height: 3,
            y: planes[0],
            u: planes[1],
            v: planes.length > 2 ? planes[2] : null,
          )!;

          final reason = '${layout.name}, row stride $stride';
          expect(packed.layout, layout, reason: reason);
          expect(
            packed.bytes.sublist(0, 24),
            frame.expectedPacked().sublist(0, 24),
            reason: reason,
          );
          expect(packed.bytes.sublist(24), List.filled(12, 0), reason: reason);
        }
      }
    });

    test('1x7 planes sized by the Android 6 to 11 formula pack without a '
        'chroma sample to show', () {
      // With width 1 the formula gives rowStride * 2 + pixelStride * -1 + 1
      // bytes, none of which is a chroma sample (1 ~/ 2 is 0 per row). The
      // packed chroma is then unspecified; the luma and the sizes are not.
      for (final (layout, step) in [(YuvLayout.nv21, 2), (YuvLayout.i420, 1)]) {
        const stride = 64;
        final chroma = Uint8List(stride * 2 - step + 1);
        final luma = bytes(List.generate(7, (i) => 10 + i));
        final packed = packYuv420(
          width: 1,
          height: 7,
          y: (bytes: luma, rowStride: 1, pixelStride: 1),
          u: (bytes: chroma, rowStride: stride, pixelStride: step),
          v: (bytes: chroma, rowStride: stride, pixelStride: step),
        )!;

        expect(packed.layout, layout);
        expect(packed.width, 2);
        expect(packed.height, 8);
        expect(packed.visibleWidth, 1);
        expect(packed.visibleHeight, 7);
        expect(packed.bytes.sublist(0, 16), [
          for (int r = 0; r < 8; r++) ...[
            10 + (r < 7 ? r : 6),
            10 + (r < 7 ? r : 6),
          ],
        ]);
      }
    });
  });
}
