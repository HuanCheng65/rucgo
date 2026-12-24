/// 网页里的图交给模型以前的处理：解码、缩小、太长的切成几段、转成 JPEG。
///
/// 各家多模态接口的建议都是长边不超过一千五六百像素（再大也会被服务端缩小，只多花
/// 流量）。通知常是一整张长图，整张缩到长边 [imageEdge] 以内宽只剩一两百像素，字认不
/// 出来：这种按宽缩小，再按 [imageEdge] 的高度切成几段，最多 [maxPieces] 段。
library;

import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:image/image.dart' as img;

/// 发给模型的每一段，长边不超过这么多像素。
const imageEdge = 1568;

/// 长图最多切成几段；更长的整体再缩小。
const maxPieces = 4;

/// 原图超过这么大不取。
const maxImageBytes = 10 * 1024 * 1024;

/// 处理好的图：原图的宽高与切好的几段 JPEG。
class ShrunkImage {
  const ShrunkImage({required this.width, required this.height, required this.pieces});

  final int width;
  final int height;
  final List<Uint8List> pieces;
}

/// 在另一个 isolate 里处理，大图解码要上百毫秒，不卡界面。认不出格式（如 SVG）为空。
///
/// HEIC 这类 image 包不认、系统认的，先交给系统解码。
Future<ShrunkImage?> shrinkImage(Uint8List bytes) async {
  final shrunk = await Isolate.run(() => shrinkImageSync(bytes));
  if (shrunk != null) return shrunk;
  final Uint8List png;
  try {
    final codec = await ui.instantiateImageCodec(bytes);
    final image = (await codec.getNextFrame()).image;
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    codec.dispose();
    png = data!.buffer.asUint8List();
  } on Object {
    return null;
  }
  return Isolate.run(() => shrinkImageSync(png));
}

/// 图片的宽高，只读文件头。认不出格式的抛出。
Future<({int width, int height})> imageSize(Uint8List bytes) async {
  final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
  final descriptor = await ui.ImageDescriptor.encoded(buffer);
  final size = (width: descriptor.width, height: descriptor.height);
  descriptor.dispose();
  buffer.dispose();
  return size;
}

ShrunkImage? shrinkImageSync(Uint8List bytes) {
  final decoded = img.decodeImage(bytes);
  if (decoded == null) return null;
  final w = decoded.width;
  final h = decoded.height;
  // 不太长的：长边缩到 imageEdge 以内，一段。长的：宽缩到 imageEdge 以内，太长的再
  // 整体缩到 maxPieces 段放得下，然后切段。
  var scale = min(1.0, imageEdge / max(w, h));
  if (h > w && h * min(1.0, imageEdge / w) > imageEdge * 1.5) {
    scale = min(1.0, min(imageEdge / w, imageEdge * maxPieces / h));
  }
  final sw = max(1, (w * scale).round());
  final sh = max(1, (h * scale).round());
  final resized =
      scale < 1 ? img.copyResize(decoded, width: sw, height: sh, interpolation: img.Interpolation.average) : decoded;
  return ShrunkImage(width: w, height: h, pieces: [
    if (sh <= imageEdge)
      img.encodeJpg(resized, quality: 85)
    else
      for (var y = 0; y < sh; y += imageEdge)
        img.encodeJpg(img.copyCrop(resized, x: 0, y: y, width: sw, height: min(imageEdge, sh - y)), quality: 85),
  ]);
}

/// 测试看图能力用的小图：白底黑字写着 [number]，PNG。
Uint8List numberImage(int number) {
  final image = img.Image(width: 240, height: 120)..clear(img.ColorRgb8(255, 255, 255));
  img.drawString(image, '$number', font: img.arial48, color: img.ColorRgb8(0, 0, 0));
  return img.encodePng(image);
}
