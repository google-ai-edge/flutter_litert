import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter_litert/flutter_litert.dart';
import 'package:flutter_test/flutter_test.dart';

import 'yuv_frames.dart';

void main() {
  test('cameraFrameRpcFields -> cameraFrameFromRpcMessage round-trips', () {
    final frame = CameraFrame(
      bytes: Uint8List.fromList(List<int>.generate(48, (i) => i)),
      width: 4,
      height: 4,
      strideCols: 4,
      conversion: CameraFrameConversion.yuv2bgrNv21,
      rotation: CameraFrameRotation.cw90,
    );

    final map = cameraFrameRpcFields(frame, {'maxDim': 640});
    expect(map['maxDim'], 640);
    expect(map['conversion'], CameraFrameConversion.yuv2bgrNv21.index);
    expect(map['rotation'], CameraFrameRotation.cw90.index);

    final bytes = (map['bytes'] as TransferableTypedData)
        .materialize()
        .asUint8List();
    final rebuilt = cameraFrameFromRpcMessage(map, bytes);
    expect(rebuilt.width, 4);
    expect(rebuilt.height, 4);
    expect(rebuilt.strideCols, 4);
    expect(rebuilt.conversion, CameraFrameConversion.yuv2bgrNv21);
    expect(rebuilt.rotation, CameraFrameRotation.cw90);
    expect(rebuilt.bytes, frame.bytes);
  });

  test('null rotation round-trips', () {
    final frame = CameraFrame(
      bytes: Uint8List(12),
      width: 2,
      height: 2,
      strideCols: 2,
      conversion: CameraFrameConversion.bgra2bgr,
      rotation: null,
    );
    final map = cameraFrameRpcFields(frame);
    expect(map['rotation'], isNull);
    final bytes = (map['bytes'] as TransferableTypedData)
        .materialize()
        .asUint8List();
    final rebuilt = cameraFrameFromRpcMessage(map, bytes);
    expect(rebuilt.rotation, isNull);
    expect(rebuilt.conversion, CameraFrameConversion.bgra2bgr);
  });
  test('visible size of a padded YUV frame round-trips', () {
    final frame = CameraFrame(
      bytes: Uint8List(6 * 4 * 3 ~/ 2),
      width: 6,
      height: 4,
      strideCols: 6,
      visibleWidth: 5,
      visibleHeight: 3,
      conversion: CameraFrameConversion.yuv2bgrNv12,
    );
    final map = cameraFrameRpcFields(frame);
    final bytes = (map['bytes'] as TransferableTypedData)
        .materialize()
        .asUint8List();
    final rebuilt = cameraFrameFromRpcMessage(map, bytes);

    expect(rebuilt.width, 6);
    expect(rebuilt.height, 4);
    expect(rebuilt.visibleWidth, 5);
    expect(rebuilt.visibleHeight, 3);
    expect(rebuilt.decodePlan().visibleWidth, 5);
    expect(rebuilt.decodePlan().visibleHeight, 3);
    expect(rebuilt.decodePlan().hasStridePadding, isFalse);
  });

  test('a message without visible size defaults to width and height', () {
    // Sent by a caller that builds the message itself, without
    // cameraFrameRpcFields.
    final rebuilt = cameraFrameFromRpcMessage({
      'width': 4,
      'height': 2,
      'strideCols': 4,
      'conversion': CameraFrameConversion.yuv2bgrNv12.index,
      'rotation': null,
    }, Uint8List(12));

    expect(rebuilt.visibleWidth, 4);
    expect(rebuilt.visibleHeight, 2);
    expect(rebuilt.decodePlan().hasStridePadding, isFalse);
  });

  group('cameraFrameFromRpcMessage - visible size', () {
    /// A 6x4 YUV message with [visible] merged in.
    Map<String, Object?> message(Map<String, Object?> visible) => {
      'width': 6,
      'height': 4,
      'strideCols': 6,
      'conversion': CameraFrameConversion.yuv2bgrNv12.index,
      'rotation': null,
      ...visible,
    };
    final bytes = Uint8List(6 * 4 * 3 ~/ 2);

    test('accepts every size from 1 to the packed size', () {
      for (int vw = 1; vw <= 6; vw++) {
        for (int vh = 1; vh <= 4; vh++) {
          final frame = cameraFrameFromRpcMessage(
            message({'visibleWidth': vw, 'visibleHeight': vh}),
            bytes,
          );
          expect((frame.visibleWidth, frame.visibleHeight), (vw, vh));
          expect((frame.width, frame.height), (6, 4));
        }
      }
    });

    test('one visible dimension may be absent', () {
      final onlyWidth = cameraFrameFromRpcMessage(
        message({'visibleWidth': 5}),
        bytes,
      );
      expect((onlyWidth.visibleWidth, onlyWidth.visibleHeight), (5, 4));

      final onlyHeight = cameraFrameFromRpcMessage(
        message({'visibleHeight': 3, 'visibleWidth': null}),
        bytes,
      );
      expect((onlyHeight.visibleWidth, onlyHeight.visibleHeight), (6, 3));
    });

    test('rejects a visible size larger than the packed size', () {
      expect(
        () => cameraFrameFromRpcMessage(message({'visibleWidth': 7}), bytes),
        throwsA(
          isA<RangeError>()
              .having((e) => e.name, 'name', 'visibleWidth')
              .having((e) => e.invalidValue, 'invalidValue', 7)
              .having((e) => e.end, 'end', 6),
        ),
      );
      expect(
        () => cameraFrameFromRpcMessage(message({'visibleHeight': 5}), bytes),
        throwsA(
          isA<RangeError>()
              .having((e) => e.name, 'name', 'visibleHeight')
              .having((e) => e.invalidValue, 'invalidValue', 5)
              .having((e) => e.end, 'end', 4),
        ),
      );
    });

    test('rejects a zero or negative visible size', () {
      for (final bad in [0, -1, -6]) {
        for (final field in ['visibleWidth', 'visibleHeight']) {
          expect(
            () => cameraFrameFromRpcMessage(message({field: bad}), bytes),
            throwsA(
              isA<RangeError>()
                  .having((e) => e.name, 'name', field)
                  .having((e) => e.start, 'start', 1),
            ),
            reason: '$field: $bad',
          );
        }
      }
    });

    test('rejects a visible size that is not an int, like other fields', () {
      expect(
        () => cameraFrameFromRpcMessage(message({'visibleWidth': '5'}), bytes),
        throwsA(isA<TypeError>()),
      );
      expect(
        () => cameraFrameFromRpcMessage(message({'visibleHeight': 3.5}), bytes),
        throwsA(isA<TypeError>()),
      );
    });

    test('a frame with no padding round-trips whatever its size', () {
      // Width and height are not validated, as in 4.4.0, so a degenerate
      // frame whose visible size equals them must not start to throw.
      for (final (w, h) in [(0, 0), (0, 4), (-2, 3), (1, 1)]) {
        final frame = CameraFrame(
          bytes: Uint8List(0),
          width: w,
          height: h,
          strideCols: w,
          conversion: CameraFrameConversion.bgra2bgr,
        );
        final rebuilt = cameraFrameFromRpcMessage(
          cameraFrameRpcFields(frame),
          frame.bytes,
        );
        expect((rebuilt.width, rebuilt.height), (w, h));
        expect((rebuilt.visibleWidth, rebuilt.visibleHeight), (w, h));
      }
    });

    test('prepared frames of every shape round-trip', () {
      final yuv = YuvTestFrame(layout: YuvLayout.nv21, width: 5, height: 3);
      final frames = [
        prepareCameraFrame(width: 5, height: 3, planes: yuv.planes)!,
        prepareCameraFrame(
          width: 5,
          height: 3,
          planes: [
            (bytes: Uint8List(8 * 4 * 3), rowStride: 32, pixelStride: 4),
          ],
        )!,
      ];
      for (final frame in frames) {
        final rebuilt = cameraFrameFromRpcMessage(
          cameraFrameRpcFields(frame),
          frame.bytes,
        );
        expect(rebuilt.width, frame.width);
        expect(rebuilt.height, frame.height);
        expect(rebuilt.strideCols, frame.strideCols);
        expect(rebuilt.visibleWidth, frame.visibleWidth);
        expect(rebuilt.visibleHeight, frame.visibleHeight);
        expect(rebuilt.conversion, frame.conversion);
      }
    });
  });
}
