import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_litert/flutter_litert.dart';

import 'yuv_frames.dart';

void main() {
  group('packYuv420', () {
    test('NV12 (2 planes, no padding): contiguous Y + UV', () {
      const w = 4, h = 4;
      final yBytes = Uint8List.fromList(List<int>.generate(w * h, (i) => i));
      final uvBytes = Uint8List.fromList(
        List<int>.generate(w * (h ~/ 2), (i) => 100 + i),
      );

      final packed = packYuv420(
        width: w,
        height: h,
        y: (bytes: yBytes, rowStride: w, pixelStride: 1),
        u: (bytes: uvBytes, rowStride: w, pixelStride: 2),
      );

      expect(packed, isNotNull);
      expect(packed!.layout, YuvLayout.nv12);
      expect(packed.width, w);
      expect(packed.height, h);
      expect(packed.bytes.length, w * h + w * (h ~/ 2));
      expect(packed.bytes.sublist(0, w * h), yBytes);
      expect(packed.bytes.sublist(w * h), uvBytes);
    });

    test('NV21 (3 planes, pixelStride 2) uses V buffer as VU region', () {
      const w = 4, h = 4;
      final yBytes = Uint8List.fromList(List<int>.generate(w * h, (i) => i));
      // V plane byte 0 starts the VU-interleaved region (NV21 layout).
      final vuBuf = Uint8List.fromList(
        List<int>.generate(w * (h ~/ 2), (i) => 200 + i),
      );

      final packed = packYuv420(
        width: w,
        height: h,
        y: (bytes: yBytes, rowStride: w, pixelStride: 1),
        u: (bytes: vuBuf, rowStride: w, pixelStride: 2),
        v: (bytes: vuBuf, rowStride: w, pixelStride: 2),
      );

      expect(packed, isNotNull);
      expect(packed!.layout, YuvLayout.nv21);
      expect(packed.bytes.sublist(w * h), vuBuf);
    });

    test('I420 (3 planes, pixelStride 1) concatenates Y + U + V', () {
      const w = 4, h = 4;
      final yBytes = Uint8List.fromList(List<int>.generate(w * h, (i) => i));
      final uBytes = Uint8List.fromList(
        List<int>.generate((w ~/ 2) * (h ~/ 2), (i) => 50 + i),
      );
      final vBytes = Uint8List.fromList(
        List<int>.generate((w ~/ 2) * (h ~/ 2), (i) => 150 + i),
      );

      final packed = packYuv420(
        width: w,
        height: h,
        y: (bytes: yBytes, rowStride: w, pixelStride: 1),
        u: (bytes: uBytes, rowStride: w ~/ 2, pixelStride: 1),
        v: (bytes: vBytes, rowStride: w ~/ 2, pixelStride: 1),
      );

      expect(packed, isNotNull);
      expect(packed!.layout, YuvLayout.i420);
      expect(packed.bytes.length, w * h + (w ~/ 2) * (h ~/ 2) * 2);
      expect(packed.bytes.sublist(0, w * h), yBytes);
      expect(packed.bytes.sublist(w * h, w * h + (w ~/ 2) * (h ~/ 2)), uBytes);
      expect(packed.bytes.sublist(w * h + (w ~/ 2) * (h ~/ 2)), vBytes);
    });

    test('strips row-stride padding from Y plane', () {
      const w = 4, h = 2, stride = 8; // 4 bytes padding per row
      final yBuf = Uint8List(stride * h);
      for (int r = 0; r < h; r++) {
        for (int c = 0; c < w; c++) {
          yBuf[r * stride + c] = r * 10 + c; // padding bytes stay zero
        }
      }
      final uvBuf = Uint8List(w * (h ~/ 2));

      final packed = packYuv420(
        width: w,
        height: h,
        y: (bytes: yBuf, rowStride: stride, pixelStride: 1),
        u: (bytes: uvBuf, rowStride: w, pixelStride: 2),
      );

      expect(packed, isNotNull);
      // Row 0 of Y = [0,1,2,3], row 1 = [10,11,12,13]. No stride padding bytes.
      expect(packed!.bytes.sublist(0, w * h), [0, 1, 2, 3, 10, 11, 12, 13]);
    });

    test('tolerates a last row that omits trailing stride padding', () {
      // Real Android delivery: VU buffer length is rows*stride minus
      // the trailing padding of the final row.
      const w = 4, h = 4, stride = 6;
      const p = paddingByte;
      final yBuf = Uint8List.fromList([
        1, 2, 3, 4, p, p, //
        5, 6, 7, 8, p, p, //
        9, 10, 11, 12, p, p, //
        13, 14, 15, 16, // short final row
      ]);
      final uvBuf = Uint8List.fromList([
        100, 200, 101, 201, p, p, //
        102, 202, 103, 203, // short final row
      ]);

      final packed = packYuv420(
        width: w,
        height: h,
        y: (bytes: yBuf, rowStride: stride, pixelStride: 1),
        u: (bytes: uvBuf, rowStride: stride, pixelStride: 2),
      );

      expect(packed, isNotNull);
      expect(packed!.bytes, [
        1, 2, 3, 4, //
        5, 6, 7, 8, //
        9, 10, 11, 12, //
        13, 14, 15, 16, //
        100, 200, 101, 201, //
        102, 202, 103, 203, //
      ]);
    });

    test('rejects non-positive dimensions', () {
      final p = Uint8List(32);
      for (final (w, h) in [(0, 4), (4, 0), (-2, 4)]) {
        expect(
          packYuv420(
            width: w,
            height: h,
            y: (bytes: p, rowStride: 4, pixelStride: 1),
            u: (bytes: p, rowStride: 4, pixelStride: 2),
          ),
          isNull,
          reason: '${w}x$h',
        );
      }
    });

    test('odd size: repeats the last column and row into the padding', () {
      // 3x3 NV12: luma 1..9, chroma (U,V) = (10,20) (11,21) / (12,22) (13,23).
      // Packed to 4x4 with the third column and row repeated; the 2x2 chroma
      // block already covers the odd pixel, so it is copied as is.
      final packed = packYuv420(
        width: 3,
        height: 3,
        y: (
          bytes: Uint8List.fromList([1, 2, 3, 4, 5, 6, 7, 8, 9]),
          rowStride: 3,
          pixelStride: 1,
        ),
        u: (
          bytes: Uint8List.fromList([10, 20, 11, 21, 12, 22, 13, 23]),
          rowStride: 4,
          pixelStride: 2,
        ),
      )!;

      expect(packed.width, 4);
      expect(packed.height, 4);
      expect(packed.visibleWidth, 3);
      expect(packed.visibleHeight, 3);
      expect(packed.bytes, [
        1, 2, 3, 3, //
        4, 5, 6, 6, //
        7, 8, 9, 9, //
        7, 8, 9, 9, //
        10, 20, 11, 21, //
        12, 22, 13, 23, //
      ]);
    });

    test('even size: visible size equals the packed size', () {
      final packed = YuvTestFrame(
        layout: YuvLayout.nv12,
        width: 4,
        height: 2,
      ).pack()!;

      expect(packed.visibleWidth, packed.width);
      expect(packed.visibleHeight, packed.height);
    });

    test('into buffer produces bytes identical to the allocating form', () {
      const w = 8, h = 4;
      const stride = w + 2;
      final y = Uint8List.fromList(
        List.generate(stride * h, (i) => (i * 7) & 0xff),
      );
      final uv = Uint8List.fromList(
        List.generate(stride * (h ~/ 2), (i) => (i * 13) & 0xff),
      );
      final fresh = packYuv420(
        width: w,
        height: h,
        y: (bytes: y, rowStride: stride, pixelStride: 1),
        u: (bytes: uv, rowStride: stride, pixelStride: 2),
      )!;
      // Pre-fill the reused buffer with garbage: every byte must be written.
      final reuse = Uint8List(w * h * 3 ~/ 2)
        ..fillRange(0, w * h * 3 ~/ 2, 0xAB);
      final packed = packYuv420(
        width: w,
        height: h,
        y: (bytes: y, rowStride: stride, pixelStride: 1),
        u: (bytes: uv, rowStride: stride, pixelStride: 2),
        into: reuse,
      )!;
      expect(identical(packed.bytes, reuse), isTrue);
      expect(packed.bytes, fresh.bytes);
    });

    test('into buffer zero-fills tails of truncated source planes', () {
      const w = 8, h = 4;
      // Y plane one full row short; the missing row must come back zeroed
      // even when the reused buffer held stale bytes there.
      final y = Uint8List.fromList(List.filled(w * (h - 1), 9));
      final uv = Uint8List.fromList(List.filled(w * (h ~/ 2), 5));
      final reuse = Uint8List(w * h * 3 ~/ 2)
        ..fillRange(0, w * h * 3 ~/ 2, 0xAB);
      final packed = packYuv420(
        width: w,
        height: h,
        y: (bytes: y, rowStride: w, pixelStride: 1),
        u: (bytes: uv, rowStride: w, pixelStride: 2),
        into: reuse,
      )!;
      expect(packed.bytes.sublist(w * (h - 1), w * h), List.filled(w, 0));
    });

    test('into buffer with the wrong length throws', () {
      final p = Uint8List(64);
      expect(
        () => packYuv420(
          width: 4,
          height: 4,
          y: (bytes: p, rowStride: 4, pixelStride: 1),
          u: (bytes: p, rowStride: 4, pixelStride: 2),
          into: Uint8List(10),
        ),
        throwsArgumentError,
      );
    });
    test('into buffer at an odd size: every byte is written', () {
      for (final layout in YuvLayout.values) {
        final frame = YuvTestFrame(
          layout: layout,
          width: 5,
          height: 3,
          yRowStride: 64,
          chromaRowStride: 64,
        );
        final reuse = Uint8List(6 * 4 * 3 ~/ 2)
          ..fillRange(0, 6 * 4 * 3 ~/ 2, 0xAB);
        final packed = frame.pack(into: reuse)!;

        expect(identical(packed.bytes, reuse), isTrue, reason: '$layout');
        expect(packed.bytes, frame.expectedPacked(), reason: '$layout');
      }
    });

    test('into buffer at an odd size must fit the even-rounded size', () {
      final frame = YuvTestFrame(layout: YuvLayout.nv12, width: 3, height: 3);
      expect(
        () => frame.pack(into: Uint8List(3 * 3 * 3 ~/ 2)),
        throwsArgumentError,
      );
      expect(frame.pack(into: Uint8List(4 * 4 * 3 ~/ 2)), isNotNull);
    });

    test('odd size: a truncated luma plane zero-fills the padded rows', () {
      // 5x3 frame whose Y plane stops after two rows. The missing third row
      // and the padding row repeated from it come back zeroed, even over a
      // reused buffer holding stale bytes.
      const w = 5, h = 3, pw = 6, ph = 4;
      final y = Uint8List.fromList(List.filled(w * (h - 1), 9));
      final uv = Uint8List.fromList(List.filled(pw * (ph ~/ 2), 5));
      final reuse = Uint8List(pw * ph * 3 ~/ 2)
        ..fillRange(0, pw * ph * 3 ~/ 2, 0xAB);
      final packed = packYuv420(
        width: w,
        height: h,
        y: (bytes: y, rowStride: w, pixelStride: 1),
        u: (bytes: uv, rowStride: pw, pixelStride: 2),
        into: reuse,
      )!;

      expect(packed.bytes.sublist(0, pw * (h - 1)), List.filled(pw * 2, 9));
      expect(
        packed.bytes.sublist(pw * (h - 1), pw * ph),
        List.filled(pw * 2, 0),
      );
      expect(packed.bytes.sublist(pw * ph), List.filled(pw * ph ~/ 2, 5));
    });

    test('NV21 reads the final U sample from the U plane', () {
      // Android's V plane ends at its last V sample, one byte before the U
      // sample that completes the last VU pair, so that U must come from the
      // U plane. 4x4 frame, chroma memory V0 U0 V1 U1 / V2 U2 V3 U3.
      const w = 4, h = 4;
      final vu = Uint8List.fromList([200, 100, 201, 101, 202, 102, 203, 103]);
      final packed = packYuv420(
        width: w,
        height: h,
        y: (bytes: Uint8List(w * h), rowStride: w, pixelStride: 1),
        u: (bytes: Uint8List.sublistView(vu, 1), rowStride: w, pixelStride: 2),
        v: (
          bytes: Uint8List.sublistView(vu, 0, vu.length - 1),
          rowStride: w,
          pixelStride: 2,
        ),
      )!;

      expect(packed.bytes.sublist(w * h), vu);
    });

    test('NV21 at an even size keeps a zero final U sample when the U plane '
        'is too short for it', () {
      // The V plane stops at its last V sample and the U plane does not
      // reach the U that completes the pair. An even-size frame packs that
      // byte as zero, as 4.4.0 did, even over a reused buffer.
      const w = 4, h = 4;
      final v = Uint8List.fromList([200, 100, 201, 101, 202, 102, 203]);
      final reuse = Uint8List(w * h * 3 ~/ 2)
        ..fillRange(0, w * h * 3 ~/ 2, 0xAB);
      final packed = packYuv420(
        width: w,
        height: h,
        y: (bytes: Uint8List(w * h), rowStride: w, pixelStride: 1),
        // Six bytes: the final U sample would be the seventh.
        u: (
          bytes: Uint8List.fromList([100, 201, 101, 202, 102, 203]),
          rowStride: w,
          pixelStride: 2,
        ),
        v: (bytes: v, rowStride: w, pixelStride: 2),
        into: reuse,
      )!;

      expect(packed.bytes.sublist(w * h), [
        200, 100, 201, 101, //
        202, 102, 203, 0, //
      ]);
    });

    test('into buffer length follows the documented formula', () {
      // w * h * 3 ~/ 2 with width and height rounded up to even.
      for (final (width, height) in [(4, 4), (5, 4), (4, 5), (5, 5), (1, 1)]) {
        final frame = YuvTestFrame(
          layout: YuvLayout.nv12,
          width: width,
          height: height,
        );
        final w = width + (width & 1);
        final h = height + (height & 1);
        final into = Uint8List(w * h * 3 ~/ 2);

        final packed = frame.pack(into: into)!;
        expect(identical(packed.bytes, into), isTrue);
        expect(packed.bytes, frame.expectedPacked());
        for (final wrong in [into.length - 1, into.length + 1]) {
          expect(
            () => frame.pack(into: Uint8List(wrong)),
            throwsArgumentError,
            reason: '${width}x$height, $wrong bytes',
          );
        }
      }
    });
  });

  group('packYuv420 - every layout, size and row stride', () {
    // Sizes from VGA down to a single pixel, each dimension odd and even.
    const sizes = [
      (640, 480),
      (641, 481),
      (1280, 720),
      (3, 3),
      (1, 1),
      (2, 1),
      (1, 2),
      (5, 4),
      (4, 5),
      (7, 1),
      (1, 7),
    ];

    for (final layout in YuvLayout.values) {
      for (final (w, h) in sizes) {
        final int chromaRow = layout == YuvLayout.i420
            ? (w + 1) ~/ 2
            : 2 * ((w + 1) ~/ 2);
        final strides = <String, (int, int)>{
          'tight rows': (w, chromaRow),
          '64-aligned rows': (align64(w), align64(chromaRow)),
          '64-aligned rows + 64': (align64(w) + 64, align64(chromaRow) + 64),
        };
        for (final MapEntry(key: label, value: (ys, cs)) in strides.entries) {
          // Chroma planes that run to the end of their last row (CoreVideo)
          // and ones that stop at their last sample (Android), whatever the
          // layout.
          for (final end in ChromaEnd.values) {
            test('${layout.name} ${w}x$h, $label, ${end.name}', () {
              final frame = YuvTestFrame(
                layout: layout,
                width: w,
                height: h,
                yRowStride: ys,
                chromaRowStride: cs,
                chromaEnd: end,
                seed: w * 31 + h,
              );
              final packed = frame.pack()!;

              expect(packed.layout, layout);
              expect(packed.width, frame.packedWidth);
              expect(packed.height, frame.packedHeight);
              expect(packed.visibleWidth, w);
              expect(packed.visibleHeight, h);
              expect(packed.bytes, frame.expectedPacked());

              // What a YUV-to-BGR conversion of the packed buffer sees at
              // each visible pixel must be that pixel's own Y, U and V.
              for (int py = 0; py < h; py++) {
                for (int px = 0; px < w; px++) {
                  final got = packedSampleAt(
                    packed.bytes,
                    layout,
                    packed.width,
                    packed.height,
                    px,
                    py,
                  );
                  if (got != frame.sampleAt(px, py)) {
                    fail(
                      'pixel ($px, $py): got $got, '
                      'expected ${frame.sampleAt(px, py)}',
                    );
                  }
                }
              }
            });
          }
        }
      }
    }
  });
}
