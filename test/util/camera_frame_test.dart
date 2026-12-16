import 'dart:typed_data';

import 'package:flutter_litert/flutter_litert.dart';
import 'package:flutter_test/flutter_test.dart';

import 'yuv_frames.dart';

void main() {
  group('PackedImageLayout', () {
    test('copyTo validates source and destination byte length', () {
      const layout = PackedImageLayout(
        rows: 2,
        cols: 3,
        channels: 4,
        format: PackedImageFormat.bgra8888,
      );
      final src = Uint8List.fromList(List<int>.generate(24, (i) => i));
      final dst = Uint8List(24);

      layout.copyTo(dst, src);

      expect(dst, src);
      expect(
        () => layout.copyTo(Uint8List(23), src),
        throwsA(isA<ArgumentError>()),
      );
      expect(
        () => layout.copyTo(dst, Uint8List(23)),
        throwsA(isA<ArgumentError>()),
      );
    });
  });

  group('CameraFrame.decodePlan', () {
    test(
      'BGRA uses stride columns and resize/rotate before colour conversion',
      () {
        final frame = CameraFrame(
          bytes: Uint8List(2 * 5 * 4),
          width: 3,
          height: 2,
          strideCols: 5,
          conversion: CameraFrameConversion.bgra2bgr,
          rotation: CameraFrameRotation.cw90,
        );

        final plan = frame.decodePlan();

        expect(plan.sourceLayout.rows, 2);
        expect(plan.sourceLayout.cols, 5);
        expect(plan.sourceLayout.channels, 4);
        expect(plan.sourceLayout.format, PackedImageFormat.bgra8888);
        expect(plan.sourceLayout.byteLength, frame.bytes.length);
        expect(plan.visibleWidth, 3);
        expect(plan.visibleHeight, 2);
        expect(plan.hasStridePadding, isTrue);
        expect(plan.conversion, CameraFrameConversion.bgra2bgr);
        expect(plan.rotation, CameraFrameRotation.cw90);
        expect(plan.order, CameraFrameDecodeOrder.resizeRotateThenColorConvert);
      },
    );

    test('RGBA reports no stride padding when stride matches width', () {
      final frame = CameraFrame(
        bytes: Uint8List(2 * 3 * 4),
        width: 3,
        height: 2,
        strideCols: 3,
        conversion: CameraFrameConversion.rgba2bgr,
      );

      final plan = frame.decodePlan();

      expect(plan.sourceLayout.format, PackedImageFormat.rgba8888);
      expect(plan.hasStridePadding, isFalse);
    });

    test('YUV uses packed luma/chroma layout and colour conversion first', () {
      final frame = CameraFrame(
        bytes: Uint8List(4 * 4 * 3 ~/ 2),
        width: 4,
        height: 4,
        strideCols: 4,
        conversion: CameraFrameConversion.yuv2bgrNv21,
        rotation: CameraFrameRotation.cw180,
      );

      final plan = frame.decodePlan();

      expect(plan.sourceLayout.rows, 6);
      expect(plan.sourceLayout.cols, 4);
      expect(plan.sourceLayout.channels, 1);
      expect(plan.sourceLayout.format, PackedImageFormat.yuv420Nv21);
      expect(plan.sourceLayout.byteLength, frame.bytes.length);
      expect(plan.visibleWidth, 4);
      expect(plan.visibleHeight, 4);
      expect(plan.hasStridePadding, isFalse);
      expect(plan.order, CameraFrameDecodeOrder.colorConvertThenResizeRotate);
    });

    test(
      'odd-size YUV decodes the padded buffer and reports the real size',
      () {
        // packYuv420 pads a 5x3 frame to 6x4: the Mat is built from the packed
        // size and cropped back to 5x3 after colour conversion.
        final frame = CameraFrame(
          bytes: Uint8List(6 * 4 * 3 ~/ 2),
          width: 6,
          height: 4,
          strideCols: 6,
          visibleWidth: 5,
          visibleHeight: 3,
          conversion: CameraFrameConversion.yuv2bgrNv12,
        );

        final plan = frame.decodePlan();

        expect(plan.sourceLayout.rows, 6);
        expect(plan.sourceLayout.cols, 6);
        expect(plan.sourceLayout.format, PackedImageFormat.yuv420Nv12);
        expect(plan.sourceLayout.byteLength, frame.bytes.length);
        expect(plan.visibleWidth, 5);
        expect(plan.visibleHeight, 3);
        // As in 4.4.0, never set for YUV: the visible size carries the
        // signal, and the source buffer must not be cropped.
        expect(plan.hasStridePadding, isFalse);
        expect(plan.order, CameraFrameDecodeOrder.colorConvertThenResizeRotate);
      },
    );

    test('YUV padded in one dimension only reports the smaller visible size '
        'and no stride padding', () {
      for (final (vw, vh) in [(5, 4), (6, 3)]) {
        final plan = CameraFrame(
          bytes: Uint8List(6 * 4 * 3 ~/ 2),
          width: 6,
          height: 4,
          strideCols: 6,
          visibleWidth: vw,
          visibleHeight: vh,
          conversion: CameraFrameConversion.yuv2bgrI420,
        ).decodePlan();

        expect(plan.visibleWidth, vw);
        expect(plan.visibleHeight, vh);
        expect(plan.hasStridePadding, isFalse, reason: '${vw}x$vh');
      }
    });

    test('an odd YUV frame is found from the visible size, in every layout, '
        'and never flags its source for cropping', () {
      for (final layout in YuvLayout.values) {
        for (final (w, h) in [(5, 3), (5, 4), (4, 3), (4, 4)]) {
          final yuv = YuvTestFrame(layout: layout, width: w, height: h);
          final frame = prepareCameraFrame(
            width: w,
            height: h,
            planes: yuv.planes,
          )!;
          final plan = frame.decodePlan();
          final reason = '${layout.name} ${w}x$h';

          // A consumer written against 4.4.0 crops the source image when
          // this flag is set. Cropping a YUV source would cut its chroma
          // rows off before colour conversion.
          expect(plan.hasStridePadding, isFalse, reason: reason);
          expect(
            plan.order,
            CameraFrameDecodeOrder.colorConvertThenResizeRotate,
            reason: reason,
          );

          // The converted image has the packed size; the visible size says
          // whether, and to what, to crop it.
          final int convertedWidth = plan.sourceLayout.cols;
          final int convertedHeight = plan.sourceLayout.rows * 2 ~/ 3;
          expect(convertedWidth, frame.width, reason: reason);
          expect(convertedHeight, frame.height, reason: reason);
          expect(plan.visibleWidth, w, reason: reason);
          expect(plan.visibleHeight, h, reason: reason);
          expect(
            plan.visibleWidth != convertedWidth ||
                plan.visibleHeight != convertedHeight,
            w.isOdd || h.isOdd,
            reason: reason,
          );
        }
      }
    });

    test('BGRA rows below the visible height report stride padding', () {
      final plan = CameraFrame(
        bytes: Uint8List(3 * 3 * 4),
        width: 3,
        height: 3,
        strideCols: 3,
        visibleHeight: 2,
        conversion: CameraFrameConversion.bgra2bgr,
      ).decodePlan();

      expect(plan.sourceLayout.rows, 3);
      expect(plan.visibleWidth, 3);
      expect(plan.visibleHeight, 2);
      expect(plan.hasStridePadding, isTrue);
    });

    test('visible size defaults to width and height', () {
      final frame = CameraFrame(
        bytes: Uint8List(2 * 3 * 4),
        width: 3,
        height: 2,
        strideCols: 3,
        conversion: CameraFrameConversion.bgra2bgr,
      );

      expect(frame.visibleWidth, 3);
      expect(frame.visibleHeight, 2);
    });
  });

  group('CameraFrame - where the padding of an odd YUV frame is', () {
    // The converted image of a 3x5 frame is 4x6. Marks each of its pixels:
    // 0 for the camera image, 1 for the added column, 2 for the added row,
    // 3 for the corner in both.
    const w = 4, h = 6, visibleW = 3, visibleH = 5;
    final converted = [
      for (int y = 0; y < h; y++)
        [
          for (int x = 0; x < w; x++)
            (x >= visibleW ? 1 : 0) + (y >= visibleH ? 2 : 0),
        ],
    ];

    /// [image] rotated the way OpenCV's `ROTATE_90_CLOCKWISE`, `ROTATE_180`
    /// and `ROTATE_90_COUNTERCLOCKWISE` rotate it.
    List<List<int>> rotate(List<List<int>> image, CameraFrameRotation? r) {
      final int rows = image.length, cols = image[0].length;
      return switch (r) {
        null => image,
        CameraFrameRotation.cw90 => [
          for (int y = 0; y < cols; y++)
            [for (int x = 0; x < rows; x++) image[rows - 1 - x][y]],
        ],
        CameraFrameRotation.cw180 => [
          for (int y = 0; y < rows; y++)
            [for (int x = 0; x < cols; x++) image[rows - 1 - y][cols - 1 - x]],
        ],
        CameraFrameRotation.cw270 => [
          for (int y = 0; y < cols; y++)
            [for (int x = 0; x < rows; x++) image[x][cols - 1 - y]],
        ],
      };
    }

    test('the packed frame carries the sizes the layout is built from', () {
      final yuv = YuvTestFrame(
        layout: YuvLayout.nv12,
        width: visibleW,
        height: visibleH,
      );
      final frame = prepareCameraFrame(
        width: visibleW,
        height: visibleH,
        planes: yuv.planes,
        rotation: CameraFrameRotation.cw90,
      )!;

      expect((frame.width, frame.height), (w, h));
      expect(frame.strideCols, w);
      expect((frame.visibleWidth, frame.visibleHeight), (visibleW, visibleH));
      // The luma of the added column and row repeats the last real ones.
      for (int y = 0; y < h; y++) {
        for (int x = 0; x < w; x++) {
          final int sx = x < visibleW ? x : visibleW - 1;
          final int sy = y < visibleH ? y : visibleH - 1;
          expect(frame.bytes[y * w + x], yuv.yuv.y[sy * visibleW + sx]);
        }
      }
    });

    test('before rotation it is the last column and the last row', () {
      for (int y = 0; y < h; y++) {
        for (int x = 0; x < w; x++) {
          expect(converted[y][x] & 1, x == w - 1 ? 1 : 0);
          expect(converted[y][x] & 2, y == h - 1 ? 2 : 0);
        }
      }
    });

    test('after rotating the whole converted image it moves as documented', () {
      // (where the added column is, where the added row is), each one of
      // 'first row', 'last row', 'first column', 'last column'.
      const documented = {
        null: ('last column', 'last row'),
        CameraFrameRotation.cw90: ('last row', 'first column'),
        CameraFrameRotation.cw180: ('first column', 'first row'),
        CameraFrameRotation.cw270: ('first row', 'last column'),
      };
      for (final MapEntry(key: rotation, value: (column, row))
          in documented.entries) {
        final image = rotate(converted, rotation);
        final int rows = image.length, cols = image[0].length;
        final bool swapped =
            rotation == CameraFrameRotation.cw90 ||
            rotation == CameraFrameRotation.cw270;
        expect((cols, rows), swapped ? (h, w) : (w, h), reason: '$rotation');

        bool isAt(String edge, int x, int y) => switch (edge) {
          'first row' => y == 0,
          'last row' => y == rows - 1,
          'first column' => x == 0,
          _ => x == cols - 1,
        };
        for (int y = 0; y < rows; y++) {
          for (int x = 0; x < cols; x++) {
            final reason = '$rotation ($x, $y)';
            expect(image[y][x] & 1 != 0, isAt(column, x, y), reason: reason);
            expect(image[y][x] & 2 != 0, isAt(row, x, y), reason: reason);
          }
        }
      }
    });
  });

  group('PackedYuv.sourceLayout', () {
    test('matches packed bytes for I420', () {
      final packed = PackedYuv(
        bytes: Uint8List(4 * 4 * 3 ~/ 2),
        layout: YuvLayout.i420,
        width: 4,
        height: 4,
      );

      final layout = packed.sourceLayout;

      expect(layout.rows, 6);
      expect(layout.cols, 4);
      expect(layout.channels, 1);
      expect(layout.format, PackedImageFormat.yuv420I420);
      expect(layout.byteLength, packed.bytes.length);
    });
    test('visible size defaults to width and height', () {
      final packed = PackedYuv(
        bytes: Uint8List(4 * 2 * 3 ~/ 2),
        layout: YuvLayout.nv12,
        width: 4,
        height: 2,
      );

      expect(packed.visibleWidth, 4);
      expect(packed.visibleHeight, 2);
    });

    test('an odd-size pack covers the even-rounded buffer', () {
      final packed = packYuv420(
        width: 5,
        height: 3,
        y: (bytes: Uint8List(15), rowStride: 5, pixelStride: 1),
        u: (bytes: Uint8List(12), rowStride: 6, pixelStride: 2),
      )!;

      final layout = packed.sourceLayout;

      expect(layout.rows, 6);
      expect(layout.cols, 6);
      expect(layout.byteLength, packed.bytes.length);
    });
  });
}
