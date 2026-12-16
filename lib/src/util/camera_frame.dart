import 'dart:typed_data';

import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, TargetPlatform;

import 'packed_image_layout.dart';
import 'transferable_bytes.dart';
import 'yuv_conversion.dart';

/// The colour conversion a [CameraFrame]'s bytes need before being used as a
/// 3-channel BGR image. Detector packages map this to an opencv `COLOR_*` code
/// at the point of decode, inside their existing detection isolate.
enum CameraFrameConversion {
  /// 4-channel packed BGRA to 3-channel BGR (camera_desktop 2.x on every
  /// desktop platform and 1.x on macOS; camera_avfoundation on iOS unless
  /// `ImageFormatGroup.yuv420` is requested).
  bgra2bgr,

  /// 4-channel packed RGBA to 3-channel BGR (camera_desktop 1.x on Linux and
  /// Windows).
  rgba2bgr,

  /// YUV420 semi-planar NV12 to BGR (iOS, and macOS with camera_desktop
  /// 2.1+, when `ImageFormatGroup.yuv420` is requested).
  yuv2bgrNv12,

  /// YUV420 semi-planar NV21 to BGR (common Android layout with
  /// `ImageFormatGroup.yuv420`).
  yuv2bgrNv21,

  /// YUV420 planar I420 to BGR (some Android devices with
  /// `ImageFormatGroup.yuv420`).
  yuv2bgrI420,
}

/// Optional rotation applied after colour conversion. Detector packages map
/// this to an opencv `ROTATE_*` code.
enum CameraFrameRotation {
  /// Rotate 90° clockwise.
  cw90,

  /// Rotate 180°.
  cw180,

  /// Rotate 90° counter-clockwise (270° clockwise).
  cw270,
}

/// Operation ordering for a backend-specific [CameraFrame] decoder.
///
/// Four-channel RGB(A) buffers can be resized/rotated before dropping alpha,
/// reducing colour-conversion work. Packed YUV buffers must be colour-converted
/// first because their source layout is not directly resizable as an image.
enum CameraFrameDecodeOrder {
  /// Resize/crop/rotate first, then convert to BGR/RGB/etc.
  resizeRotateThenColorConvert,

  /// Convert colour first, then resize/crop/rotate. The converted image has
  /// the packed size: [CameraFrameDecodePlan.sourceLayout]'s `cols` wide and
  /// `rows * 2 ~/ 3` high. When that is larger than
  /// [CameraFrameDecodePlan.visibleWidth] x
  /// [CameraFrameDecodePlan.visibleHeight] (a YUV frame of odd width or
  /// height), crop the converted image to its top-left visible size before
  /// resizing or rotating. Never crop the source buffer of this order: it is
  /// a single-channel YUV layout, not an image.
  colorConvertThenResizeRotate,
}

/// Backend-neutral instructions for decoding a [CameraFrame].
///
/// Detector packages map [conversion] and [rotation] to their image backend
/// constants (for example OpenCV `COLOR_*` and `ROTATE_*` values), while this
/// plan centralizes source-buffer layout, stride padding, and operation order.
class CameraFrameDecodePlan {
  /// The packed source layout to reconstruct before colour conversion. For
  /// YUV it describes the packed (even) size, which is larger than
  /// [visibleWidth] x [visibleHeight] for a frame of odd width or height.
  final PackedImageLayout sourceLayout;

  /// Logical image width before [rotation], excluding stride padding and the
  /// column `packYuv420` adds to an odd-width frame.
  final int visibleWidth;

  /// Logical image height before [rotation], excluding the row `packYuv420`
  /// adds to an odd-height frame.
  final int visibleHeight;

  /// Whether the source buffer of a BGRA/RGBA frame is larger than
  /// [visibleWidth] x [visibleHeight]: row-stride columns beyond the visible
  /// width, or rows below the visible height. When true, crop the source
  /// image to the visible size.
  ///
  /// Always false for YUV, as before 4.5.0, because a YUV source buffer must
  /// not be cropped before colour conversion. A YUV frame of odd width or
  /// height is padded all the same: compare [visibleWidth] and
  /// [visibleHeight] with the converted image's size, as
  /// [CameraFrameDecodeOrder.colorConvertThenResizeRotate] describes.
  final bool hasStridePadding;

  /// Colour conversion required by the source bytes.
  final CameraFrameConversion conversion;

  /// Optional rotation to apply.
  final CameraFrameRotation? rotation;

  /// Safe operation order for the source layout.
  final CameraFrameDecodeOrder order;

  /// Creates a camera-frame decode plan.
  const CameraFrameDecodePlan({
    required this.sourceLayout,
    required this.visibleWidth,
    required this.visibleHeight,
    required this.hasStridePadding,
    required this.conversion,
    required this.rotation,
    required this.order,
  });
}

/// A camera frame packaged for off-thread colour conversion and inference.
///
/// Produced by [prepareCameraFrame]; consumed by detector packages'
/// `detectFromCameraFrame(...)` methods, which marshal [bytes] across isolate
/// boundaries via `TransferableTypedData` and perform the final `cvtColor` /
/// `rotate` inside their existing detection isolate (off the UI thread).
///
/// The [bytes] buffer is either a tightly-packed YUV420 buffer produced by
/// `packYuv420`, or the raw 4-channel plane of a desktop BGRA/RGBA frame.
///
/// - [width], [height]: the pixel dimensions before any [rotation]. For
///   BGRA/RGBA this is the logical image size (which may be smaller than the
///   buffer's stride width). For YUV this is the packed size, the size of
///   the luma plane inside [bytes], which is always even: it is one larger
///   than the camera image's width or height when that is odd.
/// - [visibleWidth], [visibleHeight]: the camera image's real size within
///   [width] x [height], before any [rotation]. They differ only for a YUV
///   frame with an odd width or height, which `packYuv420` pads by one
///   column or row. Use them, not [width] and [height], for the size of the
///   image a detector sees and for mapping its coordinates.
/// - [strideCols]: the Mat column count used when reconstructing a 4-channel
///   Mat from a BGRA/RGBA buffer (`rowStride ~/ 4`). For YUV frames this
///   equals [width], the packed width, since `packYuv420` produces a
///   tightly-packed buffer.
/// - [conversion]: which colour conversion to apply.
/// - [rotation]: optional post-conversion rotation, or null for none.
///
/// Where the padding of an odd-size YUV frame is: the colour-converted image
/// is [width] x [height], the camera image is its top-left [visibleWidth] x
/// [visibleHeight] pixels, the added column is the last one
/// (`x == width - 1`) and the added row is the last one
/// (`y == height - 1`). Crop to the visible size before rotating. A consumer
/// that rotates the whole converted image first finds the padding moved:
///
/// | [rotation] | added column is | added row is |
/// |---|---|---|
/// | null | the last column | the last row |
/// | [CameraFrameRotation.cw90] | the last row | the first column |
/// | [CameraFrameRotation.cw180] | the first column | the first row |
/// | [CameraFrameRotation.cw270] | the first row | the last column |
class CameraFrame {
  /// The packed pixel bytes, ready for colour conversion.
  final Uint8List bytes;

  /// Width in pixels (pre-rotation). For BGRA/RGBA this is the image width.
  /// For YUV this is the packed luma width, which is even: one more than
  /// [visibleWidth] when the camera image's width is odd.
  final int width;

  /// Height in pixels (pre-rotation). For BGRA/RGBA this is the image
  /// height. For YUV this is the packed luma height, which is even: one more
  /// than [visibleHeight] when the camera image's height is odd.
  final int height;

  /// Width of the camera image in pixels (pre-rotation). Equals [width]
  /// unless the frame was padded, as `packYuv420` pads a YUV frame of odd
  /// width by one column.
  final int visibleWidth;

  /// Height of the camera image in pixels (pre-rotation). Equals [height]
  /// unless the frame was padded, as `packYuv420` pads a YUV frame of odd
  /// height by one row.
  final int visibleHeight;

  /// Mat column count when reconstructing a Mat from [bytes]. For BGRA/RGBA
  /// this is `rowStride ~/ 4` and may exceed [width] (in which case the
  /// consumer should crop to [width] × [height]). For YUV this equals
  /// [width], the packed width, and the Mat has `height + height ~/ 2` rows.
  final int strideCols;

  /// Colour conversion to apply.
  final CameraFrameConversion conversion;

  /// Optional rotation to apply after conversion, or null for none.
  final CameraFrameRotation? rotation;

  /// Creates a camera frame. [visibleWidth] and [visibleHeight] default to
  /// [width] and [height].
  const CameraFrame({
    required this.bytes,
    required this.width,
    required this.height,
    required this.strideCols,
    required this.conversion,
    this.rotation,
    int? visibleWidth,
    int? visibleHeight,
  }) : visibleWidth = visibleWidth ?? width,
       visibleHeight = visibleHeight ?? height;

  /// Builds backend-neutral decode instructions for this frame.
  ///
  /// Image backends should allocate their source buffer from
  /// [CameraFrameDecodePlan.sourceLayout] and use
  /// [PackedImageLayout.copyTo] instead of list-element reconstruction APIs.
  ///
  /// The plan's `visibleWidth` and `visibleHeight` are this frame's
  /// [visibleWidth] and [visibleHeight]. For a YUV frame of odd width or
  /// height they are smaller than the converted image, which has the packed
  /// size [width] x [height]: crop the converted image to them. The plan's
  /// `hasStridePadding` stays false for every YUV frame.
  CameraFrameDecodePlan decodePlan() {
    switch (conversion) {
      case CameraFrameConversion.bgra2bgr:
      case CameraFrameConversion.rgba2bgr:
        return CameraFrameDecodePlan(
          sourceLayout: PackedImageLayout(
            rows: height,
            cols: strideCols,
            channels: 4,
            format: conversion == CameraFrameConversion.bgra2bgr
                ? PackedImageFormat.bgra8888
                : PackedImageFormat.rgba8888,
          ),
          visibleWidth: visibleWidth,
          visibleHeight: visibleHeight,
          hasStridePadding:
              strideCols != visibleWidth || height != visibleHeight,
          conversion: conversion,
          rotation: rotation,
          order: CameraFrameDecodeOrder.resizeRotateThenColorConvert,
        );

      case CameraFrameConversion.yuv2bgrNv12:
      case CameraFrameConversion.yuv2bgrNv21:
      case CameraFrameConversion.yuv2bgrI420:
        final format = switch (conversion) {
          CameraFrameConversion.yuv2bgrNv12 => PackedImageFormat.yuv420Nv12,
          CameraFrameConversion.yuv2bgrNv21 => PackedImageFormat.yuv420Nv21,
          CameraFrameConversion.yuv2bgrI420 => PackedImageFormat.yuv420I420,
          _ => PackedImageFormat.yuv420Nv12,
        };
        return CameraFrameDecodePlan(
          sourceLayout: PackedImageLayout(
            rows: height + height ~/ 2,
            cols: width,
            channels: 1,
            format: format,
          ),
          visibleWidth: visibleWidth,
          visibleHeight: visibleHeight,
          hasStridePadding: false,
          conversion: conversion,
          rotation: rotation,
          order: CameraFrameDecodeOrder.colorConvertThenResizeRotate,
        );
    }
  }
}

/// Convenience wrapper around [prepareCameraFrame] that accepts any object
/// duck-typed to `package:camera`'s `CameraImage` (i.e. exposing `width`,
/// `height`, and a `planes` iterable of objects with `bytes`, `bytesPerRow`,
/// and `bytesPerPixel` getters).
///
/// This keeps `flutter_litert` free of a hard dependency on `package:camera`
/// while letting callers pass a `CameraImage` directly:
///
/// ```dart
/// camera.startImageStream((CameraImage image) async {
///   final frame = prepareCameraFrameFromImage(image);
///   if (frame == null) return;
///   final faces = await detector.detectFacesFromCameraFrame(frame);
/// });
/// ```
///
/// Throws at runtime (`NoSuchMethodError` / `TypeError`) if [cameraImage] does
/// not expose the expected shape; this is an acceptable tradeoff vs. either
/// adding a `camera` dep here or asking every caller to write a plane mapper.
///
/// When [isBgra] is null, a single-plane frame's byte order comes from the
/// image's `format.raw`: `'BGRA'` or the integer 1111970369 selects BGRA, and
/// `'RGBA'` or `'rgba8888'` selects RGBA. camera_desktop 2.x reports `'BGRA'`
/// on every desktop platform, camera_avfoundation reports 1111970369
/// (`kCVPixelFormatType_32BGRA`) on iOS, camera_desktop 1.x reported `'RGBA'`
/// on Linux and Windows, and camera_web 0.3.6+ reports `'rgba8888'`. Any
/// other value, including a missing `format`, falls back to BGRA on macOS and
/// RGBA elsewhere. An explicit [isBgra] always wins.
///
/// A single plane that reports no `bytesPerPixel` is taken for a 4-channel
/// plane when its `bytesPerRow` is a multiple of 4 and at least `4 * width`,
/// and its bytes reach the last pixel
/// (`bytesPerRow * (height - 1) + 4 * width`). This is the BGRA frame
/// camera_avfoundation delivers on iOS, by default and for
/// `ImageFormatGroup.bgra8888`: one plane of `bytesPerRow * height` bytes
/// with no `bytesPerPixel`. That shape was read from the source of
/// camera_avfoundation 0.11.1 and has not been run on an iPhone. Any other
/// single plane without a `bytesPerPixel` returns null, and a plane that
/// reports one is passed on with it, both as before 4.5.0.
///
/// See [prepareCameraFrame] for parameter semantics.
CameraFrame? prepareCameraFrameFromImage(
  Object cameraImage, {
  CameraFrameRotation? rotation,
  bool? isBgra,
}) {
  // ignore: avoid_dynamic_calls
  final dynamic dyn = cameraImage;
  final int width = dyn.width as int;
  final int height = dyn.height as int;
  final Iterable<dynamic> rawPlanes = dyn.planes as Iterable<dynamic>;
  final planes = <CameraPlane>[];
  bool noPixelStride = false;
  for (final dynamic p in rawPlanes) {
    final Uint8List bytes = p.bytes as Uint8List;
    final int rowStride = p.bytesPerRow as int;
    final int? bytesPerPixel = p.bytesPerPixel as int?;
    noPixelStride = bytesPerPixel == null;
    planes.add((
      bytes: bytes,
      rowStride: rowStride,
      pixelStride: bytesPerPixel ?? 1,
    ));
  }
  if (planes.length == 1 &&
      noPixelStride &&
      _holdsFourBytePixels(planes[0], width, height)) {
    planes[0] = (
      bytes: planes[0].bytes,
      rowStride: planes[0].rowStride,
      pixelStride: 4,
    );
  }
  return prepareCameraFrame(
    width: width,
    height: height,
    planes: planes,
    rotation: rotation,
    isBgra: isBgra ?? _defaultIsBgra(dyn),
  );
}

/// Whether [plane], the only plane of a [width] x [height] image that reports
/// no pixel stride, can hold 4 bytes per pixel: its row stride is a whole
/// number of 4-byte pixels and at least [width] of them, and its bytes reach
/// the last pixel of the last row.
bool _holdsFourBytePixels(CameraPlane plane, int width, int height) =>
    width > 0 &&
    height > 0 &&
    plane.rowStride % 4 == 0 &&
    plane.rowStride >= 4 * width &&
    plane.bytes.length >= plane.rowStride * (height - 1) + 4 * width;

/// The single-plane byte order [prepareCameraFrameFromImage] assumes when the
/// caller passes no `isBgra`, read from the image's `format.raw`.
bool _defaultIsBgra(dynamic cameraImage) {
  Object? raw;
  try {
    // ignore: avoid_dynamic_calls
    raw = cameraImage.format?.raw;
  } on NoSuchMethodError {
    // `format` is optional on a CameraImage-shaped object, so a missing
    // `format` or `raw` falls through to the platform default.
  }
  return switch (raw) {
    // 1111970369 is kCVPixelFormatType_32BGRA ('BGRA'), what
    // camera_avfoundation reports for its BGRA frames.
    'BGRA' || 1111970369 => true,
    'RGBA' || 'rgba8888' => false,
    _ => defaultTargetPlatform == TargetPlatform.macOS,
  };
}

/// Prepare a [CameraFrame] descriptor from raw camera planes, for use with a
/// detector package's `detectFromCameraFrame(...)` method.
///
/// Auto-detects the layout based on plane count and pixel stride:
/// - **1 plane, `pixelStride >= 4`** -> packed BGRA (or RGBA if [isBgra] is
///   false). The `planes` buffer is referenced directly; no copy.
/// - **2 planes** -> NV12 (iOS, and macOS with camera_desktop 2.1+, when
///   `ImageFormatGroup.yuv420` is requested). Repacked tightly via
///   `packYuv420`.
/// - **3 planes** -> NV21 or I420 (auto-detected from U pixel stride; Android
///   with `ImageFormatGroup.yuv420`). Repacked tightly via `packYuv420`.
///
/// On Android only `ImageFormatGroup.yuv420` is supported. With
/// `ImageFormatGroup.nv21` the camera plugins deliver a single plane with
/// `bytesPerPixel` 1 holding the whole NV21 buffer, which returns null like
/// any other single plane with a `pixelStride` below 4.
///
/// A YUV frame with an odd width or height is padded to even by `packYuv420`:
/// the returned frame's [CameraFrame.width], [CameraFrame.height] and
/// [CameraFrame.strideCols] are the packed size, one larger than the [width]
/// or [height] passed in, and its [CameraFrame.visibleWidth] and
/// [CameraFrame.visibleHeight] are the [width] and [height] passed in.
///
/// Returns null for unsupported shapes (empty planes, a single plane with
/// `pixelStride` below 4, non-positive width/height for YUV420).
///
/// [isBgra] selects BGRA (default; camera_desktop 2.x on every desktop
/// platform) vs. RGBA (camera_desktop 1.x on Linux and Windows) for the
/// single-plane path; it is ignored for YUV input.
///
/// camera_avfoundation reports no `bytesPerPixel`, so the mapping below gives
/// its BGRA plane (iOS, unless `ImageFormatGroup.yuv420` is requested) a
/// `pixelStride` of 1, and this function returns null for it.
/// [prepareCameraFrameFromImage] recognises that plane; a caller that maps
/// the planes itself must pass a `pixelStride` of 4 for it.
///
/// Typical usage:
/// ```dart
/// camera.startImageStream((CameraImage image) async {
///   final frame = prepareCameraFrame(
///     width: image.width,
///     height: image.height,
///     planes: [
///       for (final p in image.planes)
///         (bytes: p.bytes, rowStride: p.bytesPerRow,
///          pixelStride: p.bytesPerPixel ?? 1),
///     ],
///   );
///   if (frame == null) return;
///   final faces = await detector.detectFacesFromCameraFrame(frame);
/// });
/// ```
CameraFrame? prepareCameraFrame({
  required int width,
  required int height,
  required List<CameraPlane> planes,
  CameraFrameRotation? rotation,
  bool isBgra = true,
}) {
  if (planes.isEmpty) return null;

  // Desktop single-plane 4-channel BGRA/RGBA.
  if (planes.length == 1 && planes[0].pixelStride >= 4) {
    final p = planes[0];
    return CameraFrame(
      bytes: p.bytes,
      width: width,
      height: height,
      strideCols: p.rowStride ~/ 4,
      conversion: isBgra
          ? CameraFrameConversion.bgra2bgr
          : CameraFrameConversion.rgba2bgr,
      rotation: rotation,
    );
  }

  // YUV420 (2 planes for NV12, 3 for NV21 or I420).
  if (planes.length < 2) return null;
  final y = planes[0];
  final u = planes[1];
  final v = planes.length > 2 ? planes[2] : null;

  final packed = packYuv420(width: width, height: height, y: y, u: u, v: v);
  if (packed == null) return null;

  return CameraFrame(
    bytes: packed.bytes,
    width: packed.width,
    height: packed.height,
    strideCols: packed.width,
    visibleWidth: packed.visibleWidth,
    visibleHeight: packed.visibleHeight,
    conversion: switch (packed.layout) {
      YuvLayout.nv12 => CameraFrameConversion.yuv2bgrNv12,
      YuvLayout.nv21 => CameraFrameConversion.yuv2bgrNv21,
      YuvLayout.i420 => CameraFrameConversion.yuv2bgrI420,
    },
    rotation: rotation,
  );
}

/// Builds the isolate-request field map for a [CameraFrame] payload, merged with
/// any [extra] per-op fields (e.g. `maxDim`, `mode`, `outputFormat`).
///
/// [frame]'s bytes are wrapped for zero-copy transfer on native (via
/// `TransferableTypedData`) and passed through unchanged on web. Reconstruct on
/// the isolate side with [cameraFrameFromRpcMessage].
Map<String, dynamic> cameraFrameRpcFields(
  CameraFrame frame, [
  Map<String, dynamic> extra = const {},
]) => {
  'bytes': transferableBytes(frame.bytes),
  'width': frame.width,
  'height': frame.height,
  'strideCols': frame.strideCols,
  'visibleWidth': frame.visibleWidth,
  'visibleHeight': frame.visibleHeight,
  'conversion': frame.conversion.index,
  'rotation': frame.rotation?.index,
  ...extra,
};

/// Reconstructs a [CameraFrame] from an isolate-request [message] built by
/// [cameraFrameRpcFields] and the already-materialized [bytes].
///
/// The pure-Dart counterpart of each detector's OpenCV decode: the
/// `cameraFrameToBgrMat`-style step that follows stays per-detector (they own
/// the opencv dependency), this only rebuilds the backend-neutral descriptor.
///
/// `visibleWidth` and `visibleHeight` are optional in [message]: a message
/// without them, as built before 4.5.0, decodes with the visible size equal
/// to `width` and `height`. When present, each must equal its packed
/// counterpart or lie between 1 and it; any other value throws a
/// [RangeError], because a decoder would crop outside the image. A missing
/// or wrongly typed required field throws a [TypeError] and an unknown
/// `conversion` or `rotation` index a [RangeError], as before.
CameraFrame cameraFrameFromRpcMessage(Map message, Uint8List bytes) {
  final int? rotationIndex = message['rotation'] as int?;
  final int width = message['width'] as int;
  final int height = message['height'] as int;
  return CameraFrame(
    bytes: bytes,
    width: width,
    height: height,
    strideCols: message['strideCols'] as int,
    visibleWidth: _visibleSize(message['visibleWidth'], width, 'visibleWidth'),
    visibleHeight: _visibleSize(
      message['visibleHeight'],
      height,
      'visibleHeight',
    ),
    conversion: CameraFrameConversion.values[message['conversion'] as int],
    rotation: rotationIndex == null
        ? null
        : CameraFrameRotation.values[rotationIndex],
  );
}

/// The visible size [value] of an RPC message, checked against the [packed]
/// size it must fit in. Null (absent) and [packed] itself always pass, so a
/// frame with no padding decodes whatever its size.
int? _visibleSize(Object? value, int packed, String name) {
  final int? visible = value as int?;
  if (visible == null || visible == packed) return visible;
  RangeError.checkValueInInterval(visible, 1, packed, name);
  return visible;
}
