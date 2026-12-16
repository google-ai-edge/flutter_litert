/// `packYuv420` exactly as flutter_litert 4.4.0 shipped it (commit 9b03465c,
/// lib/src/util/yuv_conversion.dart), renamed [packYuv420V440]. A reference
/// for the tests that pin what later releases must keep for even-size
/// frames. Do not edit the body: it is a copy.
library;

import 'dart:typed_data';

import 'package:flutter_litert/flutter_litert.dart';

PackedYuv? packYuv420V440({
  required int width,
  required int height,
  required YuvPlane y,
  required YuvPlane u,
  YuvPlane? v,
  Uint8List? into,
}) {
  if (width <= 0 || height <= 0 || (width & 1) != 0 || (height & 1) != 0) {
    return null;
  }

  final int ySize = width * height;
  final int uvSize = width * (height ~/ 2);
  if (into != null && into.length != ySize + uvSize) {
    throw ArgumentError.value(
      into.length,
      'into.length',
      'Expected ${ySize + uvSize} bytes for ${width}x$height YUV420.',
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
  );

  if (v == null) {
    // 2-plane NV12: planes[1] is the UV-interleaved chroma region.
    _copyPlaneRows(
      src: u.bytes,
      srcStride: u.rowStride,
      rowBytes: width,
      rows: height ~/ 2,
      dst: out,
      dstOffset: ySize,
    );
    return PackedYuv(
      bytes: out,
      layout: YuvLayout.nv12,
      width: width,
      height: height,
    );
  }

  if (u.pixelStride == 2) {
    // Android semi-planar (NV21). plane[2] points to the V byte, which is
    // the first byte of the VU-interleaved region when the device uses NV21.
    _copyPlaneRows(
      src: v.bytes,
      srcStride: v.rowStride,
      rowBytes: width,
      rows: height ~/ 2,
      dst: out,
      dstOffset: ySize,
    );
    return PackedYuv(
      bytes: out,
      layout: YuvLayout.nv21,
      width: width,
      height: height,
    );
  }

  // Planar I420.
  final int uvWidth = width ~/ 2;
  final int uvHeight = height ~/ 2;
  _copyPlaneRows(
    src: u.bytes,
    srcStride: u.rowStride,
    rowBytes: uvWidth,
    rows: uvHeight,
    dst: out,
    dstOffset: ySize,
  );
  _copyPlaneRows(
    src: v.bytes,
    srcStride: v.rowStride,
    rowBytes: uvWidth,
    rows: uvHeight,
    dst: out,
    dstOffset: ySize + uvWidth * uvHeight,
  );
  return PackedYuv(
    bytes: out,
    layout: YuvLayout.i420,
    width: width,
    height: height,
  );
}

void _copyPlaneRows({
  required Uint8List src,
  required int srcStride,
  required int rowBytes,
  required int rows,
  required Uint8List dst,
  required int dstOffset,
}) {
  // Truncated sources zero-fill the uncopied tail so output is identical
  // whether dst is freshly allocated (already zero) or a reused buffer.
  if (srcStride == rowBytes) {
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
    final int dStart = dstOffset + r * rowBytes;
    if (sStart >= src.length) {
      dst.fillRange(dStart, dstOffset + rows * rowBytes, 0);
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
