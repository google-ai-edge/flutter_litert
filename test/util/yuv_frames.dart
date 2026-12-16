/// Synthetic YUV420 camera frames shaped like the ones camera plugins
/// deliver, plus independent references for what `packYuv420` must produce
/// from them. Shared by the YUV and camera-frame tests.
library;

import 'dart:typed_data';

import 'package:flutter_litert/flutter_litert.dart';

/// Value of every row-stride padding byte, so padding that leaks into a
/// packed buffer shows up as a wrong byte.
const int paddingByte = 0xEE;

/// The next multiple of 64 at or above [n], the row alignment CoreVideo and
/// most Android camera HALs use.
int align64(int n) => (n + 63) & ~63;

/// Where a synthetic chroma plane's bytes stop.
enum ChromaEnd {
  /// At the end of the last row, padding included: `rowStride * rows` bytes,
  /// as CoreVideo planes are passed on by camera_avfoundation and
  /// camera_desktop.
  fullRows,

  /// At the last sample of the last row, as an Android `ByteBuffer` does.
  lastSample,
}

/// One synthetic camera frame: its planes as a camera plugin hands them over,
/// and the unpadded chroma memory those planes view.
class YuvTestFrame {
  YuvTestFrame._({
    required this.layout,
    required this.width,
    required this.height,
    required this.planes,
    required this.yRowStride,
    required this.chromaRowStride,
    required this.chromaWidth,
    required this.chromaHeight,
    required this.yuv,
  });

  /// Builds a [width] x [height] frame in [layout] with seeded pseudo-random
  /// samples. [yRowStride] and [chromaRowStride] default to the tight row
  /// size.
  ///
  /// - [YuvLayout.nv12]: two planes, Y and interleaved CbCr, each
  ///   `rowStride * rows` bytes long (camera_avfoundation on iOS, and
  ///   camera_desktop 2.1+ on macOS).
  /// - [YuvLayout.nv21]: three planes as Android's `YUV_420_888` exposes a
  ///   semi-planar VU buffer: U and V view the same memory one byte apart,
  ///   with pixel stride 2. Like the Android `ByteBuffer`s, every plane ends
  ///   at its last sample instead of at the end of its last row, so the V
  ///   plane stops one byte before the final U sample.
  /// - [YuvLayout.i420]: three planes with pixel stride 1, each ending at
  ///   its last sample.
  ///
  /// [chromaWidth] and [chromaHeight] are the chroma samples per row and the
  /// chroma rows the source holds. They default to `(width + 1) ~/ 2` and
  /// `(height + 1) ~/ 2`, the size rounded up; pass `width ~/ 2` or
  /// `height ~/ 2` for a source that rounds down. [chromaEnd] overrides
  /// where the chroma planes stop (the default is the one described per
  /// layout above).
  factory YuvTestFrame({
    required YuvLayout layout,
    required int width,
    required int height,
    int? yRowStride,
    int? chromaRowStride,
    int? chromaWidth,
    int? chromaHeight,
    ChromaEnd? chromaEnd,
    int seed = 1,
  }) {
    final int cw = chromaWidth ?? (width + 1) ~/ 2;
    final int ch = chromaHeight ?? (height + 1) ~/ 2;
    final int step = layout == YuvLayout.i420 ? 1 : 2;
    final int ys = yRowStride ?? width;
    final int cs = chromaRowStride ?? step * cw;
    final ChromaEnd end =
        chromaEnd ??
        (layout == YuvLayout.nv12 ? ChromaEnd.fullRows : ChromaEnd.lastSample);
    // A small linear congruential generator whose products stay exact in
    // JavaScript doubles, so web runs see the same samples as the VM.
    int state = seed % 65537;
    int next() {
      state = (state * 75 + 74) % 65537;
      return state & 0xff;
    }

    // Unpadded samples, indexed [plane][row * cols + col].
    final yuv = (
      y: Uint8List.fromList(List.generate(width * height, (_) => next())),
      u: Uint8List.fromList(List.generate(cw * ch, (_) => next())),
      v: Uint8List.fromList(List.generate(cw * ch, (_) => next())),
    );

    Uint8List padded(int rows, int rowStride) =>
        Uint8List(rows * rowStride)
          ..fillRange(0, rows * rowStride, paddingByte);

    final Uint8List yFull = padded(height, ys);
    for (int r = 0; r < height; r++) {
      yFull.setRange(r * ys, r * ys + width, yuv.y, r * width);
    }

    // Bytes from a chroma plane's first sample to where it stops, for a
    // plane whose last sample is [sampleBytes] long.
    int chromaLength(int sampleBytes) {
      if (cw == 0 || ch == 0) return 0;
      return switch (end) {
        ChromaEnd.fullRows => cs * ch,
        ChromaEnd.lastSample => cs * (ch - 1) + step * (cw - 1) + sampleBytes,
      };
    }

    final List<CameraPlane> planes;
    switch (layout) {
      case YuvLayout.nv12:
        final cbcr = padded(ch, cs);
        for (int r = 0; r < ch; r++) {
          for (int c = 0; c < cw; c++) {
            cbcr[r * cs + 2 * c] = yuv.u[r * cw + c];
            cbcr[r * cs + 2 * c + 1] = yuv.v[r * cw + c];
          }
        }
        planes = [
          (bytes: yFull, rowStride: ys, pixelStride: 1),
          (
            bytes: _view(cbcr, 0, chromaLength(2)),
            rowStride: cs,
            pixelStride: 2,
          ),
        ];
      case YuvLayout.nv21:
        // One spare byte, so that the U view of a frame with no chroma can
        // still start one byte in.
        final vu = Uint8List(cs * ch + 1)
          ..fillRange(0, cs * ch + 1, paddingByte);
        for (int r = 0; r < ch; r++) {
          for (int c = 0; c < cw; c++) {
            vu[r * cs + 2 * c] = yuv.v[r * cw + c];
            vu[r * cs + 2 * c + 1] = yuv.u[r * cw + c];
          }
        }
        // Each plane runs from its first sample to its last one, or one byte
        // short of the end of the shared memory.
        final int full = chromaLength(1);
        final int planeLength = end == ChromaEnd.fullRows && full > 0
            ? full - 1
            : full;
        planes = [
          (
            bytes: _view(yFull, 0, ys * (height - 1) + width),
            rowStride: ys,
            pixelStride: 1,
          ),
          (bytes: _view(vu, 1, planeLength), rowStride: cs, pixelStride: 2),
          (bytes: _view(vu, 0, planeLength), rowStride: cs, pixelStride: 2),
        ];
      case YuvLayout.i420:
        Uint8List chroma(Uint8List samples) {
          final out = padded(ch, cs);
          for (int r = 0; r < ch; r++) {
            out.setRange(r * cs, r * cs + cw, samples, r * cw);
          }
          return _view(out, 0, chromaLength(1));
        }
        planes = [
          (
            bytes: _view(yFull, 0, ys * (height - 1) + width),
            rowStride: ys,
            pixelStride: 1,
          ),
          (bytes: chroma(yuv.u), rowStride: cs, pixelStride: 1),
          (bytes: chroma(yuv.v), rowStride: cs, pixelStride: 1),
        ];
    }

    return YuvTestFrame._(
      layout: layout,
      width: width,
      height: height,
      planes: planes,
      yRowStride: ys,
      chromaRowStride: cs,
      chromaWidth: cw,
      chromaHeight: ch,
      yuv: yuv,
    );
  }

  /// An odd-size `YUV_420_888` frame as Android 6 to 11 delivers it:
  /// `width ~/ 2` chroma samples per row and `height ~/ 2` chroma rows, each
  /// chroma plane exactly
  /// `chromaStride * (height ~/ 2 - 1) + pixelStride * (width ~/ 2 - 1) + 1`
  /// bytes long. [layout] is [YuvLayout.nv21] (pixel stride 2) or
  /// [YuvLayout.i420] (pixel stride 1). Both dimensions must be at least 2,
  /// so that there is a chroma sample.
  factory YuvTestFrame.android({
    required YuvLayout layout,
    required int width,
    required int height,
    int? yRowStride,
    int? chromaRowStride,
    int seed = 1,
  }) {
    assert(layout != YuvLayout.nv12 && width >= 2 && height >= 2);
    final frame = YuvTestFrame(
      layout: layout,
      width: width,
      height: height,
      yRowStride: yRowStride,
      chromaRowStride: chromaRowStride,
      chromaWidth: width ~/ 2,
      chromaHeight: height ~/ 2,
      chromaEnd: ChromaEnd.lastSample,
      seed: seed,
    );
    final int step = layout == YuvLayout.i420 ? 1 : 2;
    final int length =
        frame.chromaRowStride * (height ~/ 2 - 1) + step * (width ~/ 2 - 1) + 1;
    assert(frame.planes[1].bytes.length == length);
    assert(frame.planes[2].bytes.length == length);
    return frame;
  }

  final YuvLayout layout;
  final int width;
  final int height;
  final List<CameraPlane> planes;
  final int yRowStride;
  final int chromaRowStride;

  /// Chroma samples per row, and chroma rows, that the source holds.
  final int chromaWidth;
  final int chromaHeight;

  /// The frame's samples without any padding: [width] x [height] luma and
  /// [chromaWidth] x [chromaHeight] of each chroma plane.
  final ({Uint8List y, Uint8List u, Uint8List v}) yuv;

  /// [width] and [height] rounded up to even: the packed buffer's size.
  int get packedWidth => width + (width & 1);
  int get packedHeight => height + (height & 1);

  /// Packs this frame with `packYuv420`.
  PackedYuv? pack({Uint8List? into}) => packYuv420(
    width: width,
    height: height,
    y: planes[0],
    u: planes[1],
    v: planes.length > 2 ? planes[2] : null,
    into: into,
  );

  /// The (U, V) sample that covers chroma position ([row], [col]) of the
  /// packed buffer: the source's own sample there, or the nearest one it
  /// holds when it has fewer rows or columns. (0, 0) when the source holds
  /// no chroma at all.
  (int, int) chromaAt(int row, int col) {
    if (chromaWidth == 0 || chromaHeight == 0) return (0, 0);
    final int r = row < chromaHeight ? row : chromaHeight - 1;
    final int c = col < chromaWidth ? col : chromaWidth - 1;
    return (yuv.u[r * chromaWidth + c], yuv.v[r * chromaWidth + c]);
  }

  /// The YUV sample of visible pixel ([x], [y]), read from the unpadded
  /// samples: what any correct decode of the frame sees there.
  (int, int, int) sampleAt(int x, int y) {
    final (int u, int v) = chromaAt(y ~/ 2, x ~/ 2);
    return (yuv.y[y * width + x], u, v);
  }

  /// The packed bytes `packYuv420` must return, built pixel by pixel: the
  /// last luma column and row repeated into the padding of an odd-sized
  /// frame, then the chroma samples in [layout] order.
  Uint8List expectedPacked() {
    final int pw = packedWidth, ph = packedHeight;
    final int cw = pw ~/ 2, ch = ph ~/ 2;
    final out = <int>[];
    for (int r = 0; r < ph; r++) {
      final int sr = r < height ? r : height - 1;
      for (int c = 0; c < pw; c++) {
        out.add(yuv.y[sr * width + (c < width ? c : width - 1)]);
      }
    }
    final us = <int>[], vs = <int>[];
    for (int r = 0; r < ch; r++) {
      for (int c = 0; c < cw; c++) {
        final (int u, int v) = chromaAt(r, c);
        us.add(u);
        vs.add(v);
      }
    }
    switch (layout) {
      case YuvLayout.nv12:
        for (int i = 0; i < cw * ch; i++) {
          out
            ..add(us[i])
            ..add(vs[i]);
        }
      case YuvLayout.nv21:
        for (int i = 0; i < cw * ch; i++) {
          out
            ..add(vs[i])
            ..add(us[i]);
        }
      case YuvLayout.i420:
        out
          ..addAll(us)
          ..addAll(vs);
    }
    return Uint8List.fromList(out);
  }
}

/// The YUV sample at pixel ([x], [y]) of a packed [width] x [height] buffer,
/// read the way OpenCV's `COLOR_YUV2BGR_NV12`, `_NV21` and `_I420` read it.
(int, int, int) packedSampleAt(
  Uint8List bytes,
  YuvLayout layout,
  int width,
  int height,
  int x,
  int y,
) {
  final int luma = bytes[y * width + x];
  final int ySize = width * height;
  switch (layout) {
    case YuvLayout.nv12:
      final int i = ySize + (y ~/ 2) * width + (x ~/ 2) * 2;
      return (luma, bytes[i], bytes[i + 1]);
    case YuvLayout.nv21:
      final int i = ySize + (y ~/ 2) * width + (x ~/ 2) * 2;
      return (luma, bytes[i + 1], bytes[i]);
    case YuvLayout.i420:
      final int i = (y ~/ 2) * (width ~/ 2) + x ~/ 2;
      return (luma, bytes[ySize + i], bytes[ySize + ySize ~/ 4 + i]);
  }
}

Uint8List _view(Uint8List bytes, int start, int length) =>
    Uint8List.sublistView(bytes, start, start + length);
