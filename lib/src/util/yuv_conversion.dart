import 'dart:typed_data';

import 'packed_image_layout.dart';

/// A single YUV plane exposed by a camera plugin, decoupled from any specific
/// Flutter plugin's type (e.g. `CameraImage.Plane`).
///
/// - `bytes`: the plane's raw pixel buffer.
/// - `rowStride`: bytes between the start of consecutive rows (may exceed
///   the logical row width when the buffer is padded).
/// - `pixelStride`: bytes between consecutive pixel samples within a row.
///   1 for planar (I420 U/V). 2 for semi-planar (NV12/NV21 U/V). Always 1
///   for the Y plane.
typedef YuvPlane = ({Uint8List bytes, int rowStride, int pixelStride});

/// A single camera frame plane exposed by a camera plugin.
///
/// Structurally identical to [YuvPlane]. Dart records are compared by shape,
/// so the two names are interchangeable at call sites. Use [CameraPlane] when
/// the plane may be YUV *or* packed BGRA/RGBA (e.g. passing to
/// `cameraFrameToBgrMat`); use [YuvPlane] for the YUV-specific `packYuv420`.
typedef CameraPlane = ({Uint8List bytes, int rowStride, int pixelStride});

/// Memory layout of a packed YUV buffer produced by [packYuv420].
///
/// This enum is intentionally opencv-free: callers wrap [PackedYuv.bytes] in
/// whatever their image library expects. For opencv_dart, map the layout to
/// the matching `COLOR_YUV2BGR_*` / `COLOR_YUV2RGB_*` conversion code.
enum YuvLayout {
  /// Y plane followed by interleaved U,V,U,V,... (iOS, and macOS with
  /// camera_desktop 2.1+, when `ImageFormatGroup.yuv420` is requested).
  nv12,

  /// Y plane followed by interleaved V,U,V,U,... (most Android devices).
  nv21,

  /// Y plane, then full U plane, then full V plane (planar Android).
  i420,
}

/// A contiguous YUV buffer produced by [packYuv420], ready to hand to a
/// native colour-conversion routine.
///
/// The [bytes] buffer has length `width * height * 3 ~/ 2` and is laid out as
/// described by [layout]. [width] and [height] are the packed size: the size
/// of the luma (Y) plane inside [bytes], which [packYuv420] always makes
/// even. They are not the camera frame's size when that is odd: a frame with
/// an odd width or height gets one extra column or row, and [visibleWidth]
/// and [visibleHeight] give the frame's real size.
///
/// Build the image to decode from [width] x [height] (see [sourceLayout]).
/// The decoded image is [width] x [height] too, and the camera frame is its
/// top-left [visibleWidth] x [visibleHeight] pixels: the extra column is the
/// last one (`x == width - 1`) and the extra row is the last one
/// (`y == height - 1`). Crop the decoded image to the visible size when it
/// differs from [width] x [height].
class PackedYuv {
  /// Packed YUV bytes (Y plane first, chroma layout per [layout]).
  final Uint8List bytes;

  /// Memory layout of [bytes].
  final YuvLayout layout;

  /// Width of the packed luma plane in [bytes], in pixels. Always even when
  /// produced by [packYuv420]: one more than the camera frame's width when
  /// that is odd (see [visibleWidth]).
  final int width;

  /// Height of the packed luma plane in [bytes], in pixels. Always even when
  /// produced by [packYuv420]: one more than the camera frame's height when
  /// that is odd (see [visibleHeight]).
  final int height;

  /// Width of the camera frame inside the packed buffer, in pixels. Equals
  /// [width], or `width - 1` when the frame's width is odd.
  final int visibleWidth;

  /// Height of the camera frame inside the packed buffer, in pixels. Equals
  /// [height], or `height - 1` when the frame's height is odd.
  final int visibleHeight;

  /// Creates a packed YUV buffer description. [visibleWidth] and
  /// [visibleHeight] default to [width] and [height].
  const PackedYuv({
    required this.bytes,
    required this.layout,
    required this.width,
    required this.height,
    int? visibleWidth,
    int? visibleHeight,
  }) : visibleWidth = visibleWidth ?? width,
       visibleHeight = visibleHeight ?? height;

  /// Source layout for reconstructing this packed YUV buffer in an image
  /// backend. It describes the packed size ([width] x [height]), not the
  /// visible size.
  PackedImageLayout get sourceLayout => PackedImageLayout(
    rows: height + height ~/ 2,
    cols: width,
    channels: 1,
    format: switch (layout) {
      YuvLayout.nv12 => PackedImageFormat.yuv420Nv12,
      YuvLayout.nv21 => PackedImageFormat.yuv420Nv21,
      YuvLayout.i420 => PackedImageFormat.yuv420I420,
    },
  );
}

/// Packs a YUV420 camera frame into a single contiguous buffer suitable for
/// native colour conversion (e.g. opencv's `cvtColor` with a
/// `COLOR_YUV2BGR_NV21` / `COLOR_YUV2BGR_NV12` / `COLOR_YUV2BGR_I420` code).
///
/// Auto-detects the source layout based on the plane count and the U plane's
/// `YuvPlane.pixelStride`:
///
/// - **2 planes: NV12.** iOS, and macOS with camera_desktop 2.1+, when
///   `ImageFormatGroup.yuv420` is requested.
/// - **3 planes, U pixelStride 2: NV21.** Most Android devices (semi-planar)
///   with `ImageFormatGroup.yuv420`; the V plane's buffer is used as the
///   VU-interleaved region start. Its last U sample, which that buffer stops
///   one byte short of, is read from the U plane.
/// - **3 planes, U pixelStride 1: I420.** Planar Android with
///   `ImageFormatGroup.yuv420`.
///
/// On Android only `ImageFormatGroup.yuv420` gives planes this function
/// takes. `ImageFormatGroup.nv21` is delivered by the camera plugins as a
/// single plane holding the whole NV21 buffer, which is not one of the
/// shapes above.
///
/// Row-stride padding is stripped so the returned buffer is tightly packed.
///
/// YUV420 shares one chroma sample between each 2x2 block of luma, so a
/// frame with an odd [width] or [height] is packed at the next even size:
/// its last luma column or row is repeated once. The result's
/// [PackedYuv.width] and [PackedYuv.height] are that packed size, and
/// [PackedYuv.visibleWidth] and [PackedYuv.visibleHeight] are [width] and
/// [height]; crop the decoded image to them.
///
/// The chroma planes of an odd-size frame come in two sizes. CoreVideo (iOS
/// and macOS) rounds the chroma size up: each plane holds `(n + 1) ~/ 2`
/// samples per row and that many rows, which already cover the added column
/// and row, and every row is `rowStride` bytes long. Such planes are copied
/// as they are. Android 6 to 11 rounds it down: each plane holds `n ~/ 2`
/// samples per row and that many rows, and ends at its last sample, while
/// its row stride is usually wide enough for more. (Android 12 and newer
/// refuse to expose the planes of an odd-size `YUV_420_888` image, so no
/// such frame arrives.) For an odd-size frame, the chroma samples a plane
/// really holds are therefore worked out from its data:
///
/// - a row that starts at or after the end of the plane's bytes is missing;
/// - when the last row that is there ends before its last expected sample,
///   every row holds only as many samples as that row;
/// - a row holds no more samples than fit in its `rowStride`.
///
/// Missing columns repeat the last column that is there and missing rows
/// repeat the last row that is there, so the edge pixels get their
/// neighbour's colour instead of row padding, another row's sample or zero.
/// A plane with no sample at all packs as zero chroma. One layout cannot be
/// recognised: rounded-down chroma columns in rows padded to at least the
/// rounded-up size, in a plane that runs to the end of its last row. The
/// last column's chroma is then read from the row padding.
///
/// An even-size frame is packed as before 4.5.0: a chroma plane that is too
/// short zero-fills the rest. The one difference is the last NV21 U sample
/// described above.
///
/// Typical usage with opencv_dart:
/// ```dart
/// final packed = packYuv420(
///   width: image.width,
///   height: image.height,
///   y: (bytes: image.planes[0].bytes,
///       rowStride: image.planes[0].bytesPerRow,
///       pixelStride: image.planes[0].bytesPerPixel ?? 1),
///   u: (bytes: image.planes[1].bytes,
///       rowStride: image.planes[1].bytesPerRow,
///       pixelStride: image.planes[1].bytesPerPixel ?? 1),
///   v: image.planes.length > 2
///     ? (bytes: image.planes[2].bytes,
///        rowStride: image.planes[2].bytesPerRow,
///        pixelStride: image.planes[2].bytesPerPixel ?? 1)
///     : null,
/// );
///
/// final code = switch (packed.layout) {
///   YuvLayout.nv12 => cv.COLOR_YUV2BGR_NV12,
///   YuvLayout.nv21 => cv.COLOR_YUV2BGR_NV21,
///   YuvLayout.i420 => cv.COLOR_YUV2BGR_I420,
/// };
/// final layout = packed.sourceLayout;
/// final yuvMat = cv.Mat.create(
///   rows: layout.rows,
///   cols: layout.cols,
///   type: cv.MatType.CV_8UC1,
/// );
/// layout.copyTo(yuvMat.data, packed.bytes);
/// final bgr = cv.cvtColor(yuvMat, code);
/// yuvMat.dispose();
/// ```
///
/// Returns null for unsupported shapes (non-positive [width] or [height]).
///
/// [into] optionally receives the packed bytes instead of allocating a
/// fresh buffer, which matters in per-frame camera loops: a 720p pack
/// otherwise allocates and zero-fills ~1.4 MB per call. Its length must be
/// exactly the packed size, with [width] and [height] rounded up to even:
///
/// ```dart
/// final w = width + (width & 1);
/// final h = height + (height & 1);
/// final into = Uint8List(w * h * 3 ~/ 2);
/// ```
///
/// Any other length throws [ArgumentError]. For an even-size frame this is
/// `width * height * 3 ~/ 2`, as before 4.5.0. For an odd-size frame a
/// buffer of `width * height * 3 ~/ 2` bytes is too small, so a call that
/// returned null before 4.5.0 (odd sizes were rejected before [into] was
/// looked at) now throws [ArgumentError] unless the buffer has the length
/// above.
/// Every byte is written (a truncated luma plane zero-fills its tail, and
/// so does a truncated chroma plane of an even-size frame), so a reused
/// buffer needs no clearing and the output is byte-identical to the
/// allocating form.
PackedYuv? packYuv420({
  required int width,
  required int height,
  required YuvPlane y,
  required YuvPlane u,
  YuvPlane? v,
  Uint8List? into,
}) {
  if (width <= 0 || height <= 0) return null;

  final int packedWidth = width + (width & 1);
  final int packedHeight = height + (height & 1);
  final int uvRows = packedHeight ~/ 2;
  final int ySize = packedWidth * packedHeight;
  final int uvSize = packedWidth * uvRows;
  if (into != null && into.length != ySize + uvSize) {
    throw ArgumentError.value(
      into.length,
      'into.length',
      'Expected ${ySize + uvSize} bytes for ${packedWidth}x$packedHeight '
          'YUV420.',
    );
  }
  final Uint8List out = into ?? Uint8List(ySize + uvSize);

  _copyPlaneRows(
    src: y.bytes,
    srcStride: y.rowStride,
    rowBytes: width,
    rows: height,
    dst: out,
    dstOffset: 0,
    dstStride: packedWidth,
  );
  if (packedWidth != width) {
    for (int r = 0; r < height; r++) {
      final int end = r * packedWidth + width;
      out[end] = out[end - 1];
    }
  }
  if (packedHeight != height) {
    final int last = (height - 1) * packedWidth;
    out.setRange(last + packedWidth, ySize, out, last);
  }

  // An even-size frame takes every chroma row and column from its planes.
  // An odd-size one takes the rows and columns its planes really hold and
  // repeats the last of them over the rest.
  final bool odd = packedWidth != width || packedHeight != height;
  final int uvCols = packedWidth ~/ 2;

  if (v == null) {
    // 2-plane NV12: planes[1] is the UV-interleaved chroma region.
    final (int realRows, int realCols) = odd
        ? _realChroma(
            u,
            sampleBytes: 2,
            firstBytes: 2,
            rows: uvRows,
            cols: uvCols,
          )
        : (uvRows, uvCols);
    _copyPlaneRows(
      src: u.bytes,
      srcStride: u.rowStride,
      rowBytes: 2 * realCols,
      rows: realRows,
      dst: out,
      dstOffset: ySize,
      dstStride: packedWidth,
    );
    _repeatChromaEdge(
      out,
      ySize,
      sampleBytes: 2,
      rows: uvRows,
      cols: uvCols,
      realRows: realRows,
      realCols: realCols,
    );
    return PackedYuv(
      bytes: out,
      layout: YuvLayout.nv12,
      width: packedWidth,
      height: packedHeight,
      visibleWidth: width,
      visibleHeight: height,
    );
  }

  if (u.pixelStride == 2) {
    // Android semi-planar (NV21). plane[2] points to the V byte, which is
    // the first byte of the VU-interleaved region when the device uses NV21.
    // A pair counts as there when its V byte is: see the last U below.
    final (int realRows, int realCols) = odd
        ? _realChroma(
            v,
            sampleBytes: 2,
            firstBytes: 1,
            rows: uvRows,
            cols: uvCols,
          )
        : (uvRows, uvCols);
    _copyPlaneRows(
      src: v.bytes,
      srcStride: v.rowStride,
      rowBytes: 2 * realCols,
      rows: realRows,
      dst: out,
      dstOffset: ySize,
      dstStride: packedWidth,
    );
    // The V plane ends at its last V sample, one byte before the U sample
    // that completes the final VU pair. Read that U from the U plane.
    if (realRows > 0) {
      final int lastU = (realRows - 1) * u.rowStride + 2 * realCols - 2;
      final int lastUInV = (realRows - 1) * v.rowStride + 2 * realCols - 1;
      if (lastUInV >= v.bytes.length) {
        final int at = ySize + (realRows - 1) * packedWidth + 2 * realCols - 1;
        if (lastU >= 0 && lastU < u.bytes.length) {
          out[at] = u.bytes[lastU];
        } else if (odd) {
          // The U plane does not hold it either. An even-size frame keeps
          // the zero it had before 4.5.0; an odd-size one repeats the U of
          // the pair to the left, or of the pair above.
          if (realCols > 1) {
            out[at] = out[at - 2];
          } else if (realRows > 1) {
            out[at] = out[at - packedWidth];
          }
        }
      }
    }
    _repeatChromaEdge(
      out,
      ySize,
      sampleBytes: 2,
      rows: uvRows,
      cols: uvCols,
      realRows: realRows,
      realCols: realCols,
    );
    return PackedYuv(
      bytes: out,
      layout: YuvLayout.nv21,
      width: packedWidth,
      height: packedHeight,
      visibleWidth: width,
      visibleHeight: height,
    );
  }

  // Planar I420.
  int chromaOffset = ySize;
  for (final YuvPlane plane in [u, v]) {
    final (int realRows, int realCols) = odd
        ? _realChroma(
            plane,
            sampleBytes: 1,
            firstBytes: 1,
            rows: uvRows,
            cols: uvCols,
          )
        : (uvRows, uvCols);
    _copyPlaneRows(
      src: plane.bytes,
      srcStride: plane.rowStride,
      rowBytes: realCols,
      rows: realRows,
      dst: out,
      dstOffset: chromaOffset,
      dstStride: uvCols,
    );
    _repeatChromaEdge(
      out,
      chromaOffset,
      sampleBytes: 1,
      rows: uvRows,
      cols: uvCols,
      realRows: realRows,
      realCols: realCols,
    );
    chromaOffset += uvCols * uvRows;
  }
  return PackedYuv(
    bytes: out,
    layout: YuvLayout.i420,
    width: packedWidth,
    height: packedHeight,
    visibleWidth: width,
    visibleHeight: height,
  );
}

/// How many of the [rows] x [cols] chroma samples of an odd-size frame
/// [plane] really holds, as (rows, columns), or (0, 0) when it holds none.
///
/// A sample takes [sampleBytes] bytes and counts as there when its first
/// [firstBytes] bytes are inside the plane. A row holds at most the samples
/// that fit in the row stride, a row that starts past the end of the plane
/// is missing, and when the last row that is there is shorter than the
/// others, no row holds more samples than it does: the plane then ends at
/// its last sample, which tells how many each row has.
(int, int) _realChroma(
  YuvPlane plane, {
  required int sampleBytes,
  required int firstBytes,
  required int rows,
  required int cols,
}) {
  final int stride = plane.rowStride;
  final int length = plane.bytes.length;
  if (stride <= 0 || length < firstBytes) return (0, 0);
  int realRows = (length - firstBytes) ~/ stride + 1;
  if (realRows > rows) realRows = rows;
  int realCols = stride ~/ sampleBytes;
  if (realCols > cols) realCols = cols;
  final int lastRowBytes = length - (realRows - 1) * stride;
  final int inLastRow = (lastRowBytes - firstBytes) ~/ sampleBytes + 1;
  if (inLastRow < realCols) realCols = inLastRow;
  return realCols == 0 ? (0, 0) : (realRows, realCols);
}

/// Fills the chroma samples of a [rows] x [cols] region at [offset] in [dst]
/// that lie outside its first [realRows] rows and [realCols] columns: each
/// row repeats its last real sample, then the rows below repeat the last
/// real row. A region with no real sample is zero-filled. Does nothing when
/// every sample is real.
void _repeatChromaEdge(
  Uint8List dst,
  int offset, {
  required int sampleBytes,
  required int rows,
  required int cols,
  required int realRows,
  required int realCols,
}) {
  final int rowBytes = cols * sampleBytes;
  if (realRows == 0) {
    dst.fillRange(offset, offset + rows * rowBytes, 0);
    return;
  }
  if (realCols < cols) {
    for (int r = 0; r < realRows; r++) {
      final int row = offset + r * rowBytes;
      for (int i = row + realCols * sampleBytes; i < row + rowBytes; i++) {
        dst[i] = dst[i - sampleBytes];
      }
    }
  }
  final int last = offset + (realRows - 1) * rowBytes;
  for (int r = realRows; r < rows; r++) {
    final int row = offset + r * rowBytes;
    dst.setRange(row, row + rowBytes, dst, last);
  }
}

void _copyPlaneRows({
  required Uint8List src,
  required int srcStride,
  required int rowBytes,
  required int rows,
  required Uint8List dst,
  required int dstOffset,
  int? dstStride,
}) {
  final int dStride = dstStride ?? rowBytes;
  // Truncated sources zero-fill the uncopied tail so output is identical
  // whether dst is freshly allocated (already zero) or a reused buffer.
  if (srcStride == rowBytes && dStride == rowBytes) {
    final int total = rowBytes * rows;
    final int copy = total <= src.length ? total : src.length;
    dst.setRange(dstOffset, dstOffset + copy, src);
    if (copy < total) {
      dst.fillRange(dstOffset + copy, dstOffset + total, 0);
    }
    return;
  }
  for (int r = 0; r < rows; r++) {
    final int sStart = r * srcStride;
    final int dStart = dstOffset + r * dStride;
    if (sStart >= src.length) {
      dst.fillRange(dStart, dstOffset + rows * dStride, 0);
      return;
    }
    final int available = src.length - sStart;
    final int copy = available < rowBytes ? available : rowBytes;
    dst.setRange(dStart, dStart + copy, src, sStart);
    if (copy < rowBytes) {
      dst.fillRange(dStart + copy, dStart + rowBytes, 0);
    }
  }
}
