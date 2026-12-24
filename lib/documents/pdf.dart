/// PDF 一页一页地读：文字页给文字，扫描页、有图表的页另给页面图。
library;

import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:pdfrx_engine/pdfrx_engine.dart';

/// PDF 的一页。
class PdfPageContent {
  const PdfPageContent({required this.number, required this.lines, required this.scanned, this.image});

  /// 第几页，从 1 起。
  final int number;

  /// 这一页的文字，去掉了空行。
  final List<String> lines;

  /// 几乎没有文字，内容在图里。空白页也算。
  final bool scanned;

  /// 页面图，JPEG。没有要、或文字已经够了的为空。
  final Uint8List? image;
}

/// 页面图的长边，与发给模型的图一样。
const _imageEdge = 1568;

/// 一页的字少于这么多，当作扫描页。
const _fewChars = 20;

Future<void>? _pdfium;

/// PDF 引擎，用之前等它准备好。
Future<void> pdfReady() async {
  try {
    await (_pdfium ??= pdfrxInitialize(tmpPath: Directory.systemTemp.path));
  } on Object {
    // 首次初始化失败时清空缓存，避免后续重试一直拿到同一个已失败的 Future。
    _pdfium = null;
    rethrow;
  }
}

Future<PdfDocument> _open(Uint8List bytes) async {
  await pdfReady();
  return PdfDocument.openData(bytes);
}

/// 一共几页。
Future<int> pdfPageCount(Uint8List bytes) async {
  final doc = await _open(bytes);
  try {
    return doc.pages.length;
  } finally {
    await doc.dispose();
  }
}

/// 读第 [first] 到 [last] 页，不给就是全部。[images] 为真时扫描页、有图表的页另给页面图。
Future<List<PdfPageContent>> readPdf(Uint8List bytes, {int first = 1, int? last, bool images = false}) async {
  final doc = await _open(bytes);
  try {
    final out = <PdfPageContent>[];
    for (final page in doc.pages.skip(first - 1).take((last ?? doc.pages.length) - first + 1)) {
      final text = await page.loadText();
      if (text == null) throw StateError('PDF 第 ${page.pageNumber} 页没有加载出来');
      final lines = [
        for (final raw in text.fullText.split(RegExp(r'\r?\n')))
          if (raw.trim() case final t when t.isNotEmpty) t,
      ];
      final scanned = lines.fold(0, (n, l) => n + l.length) < _fewChars;
      final drawn = images && (scanned || await _hasFigure(page, text.charRects));
      out.add(PdfPageContent(
        number: page.pageNumber,
        lines: lines,
        scanned: scanned,
        image: drawn ? await _jpeg(page) : null,
      ));
    }
    return out;
  } finally {
    await doc.dispose();
  }
}

Future<({Uint8List pixels, int width, int height})> _render(PdfPage page, double scale) async {
  final width = max(1, (page.width * scale).round());
  final height = max(1, (page.height * scale).round());
  final image = await page.render(fullWidth: width.toDouble(), fullHeight: height.toDouble());
  if (image == null) throw StateError('PDF 第 ${page.pageNumber} 页没有画出来');
  try {
    // 像素在 pdfium 手里，放掉以前先抄一份。
    return (pixels: Uint8List.fromList(image.pixels), width: image.width, height: image.height);
  } finally {
    image.dispose();
  }
}

Future<Uint8List> _jpeg(PdfPage page) async {
  final shot = await _render(page, _imageEdge / max(page.width, page.height));
  return Isolate.run(() => img.encodeJpg(
        img.Image.fromBytes(
          width: shot.width,
          height: shot.height,
          bytes: shot.pixels.buffer,
          numChannels: 4,
          order: img.ChannelOrder.bgra,
        ),
        quality: 85,
      ));
}

/// 这一页除了字以外，还有没有一块像样的图。引擎不说页面里有哪些对象，所以画一张小图：遮掉有字的
/// 地方，去掉横平竖直的线（表格、分隔线、坐标轴），剩下的连成片、够大的就是图。校徽、小图标不够大。
/// 底色铺满的表格会被当成图，多附一张图而已。
Future<bool> _hasFigure(PdfPage page, List<PdfRect> chars) async {
  final shot = await _render(page, 1);
  final (:width, :height, :pixels) = shot;
  final rects = [
    for (final r in chars)
      if (r.isNotEmpty) (r.left, page.height - r.top, r.right, page.height - r.bottom),
  ];
  return Isolate.run(() => figureIn(pixels, width: width, height: height, text: rects));
}

/// [pixels] 是 BGRA，一个像素一点（1/72 英寸）；[text] 是各个字的左上右下。
bool figureIn(
  Uint8List pixels, {
  required int width,
  required int height,
  required List<(double, double, double, double)> text,
}) {
  // 出现最多的颜色当底色：深色底的讲义也认得。
  final seen = <int, int>{};
  int at(int i) => pixels[i * 4] >> 4 | (pixels[i * 4 + 1] >> 4) << 4 | (pixels[i * 4 + 2] >> 4) << 8;
  for (var i = 0; i < width * height; i++) {
    seen.update(at(i), (n) => n + 1, ifAbsent: () => 1);
  }
  final base = seen.entries.reduce((a, b) => a.value >= b.value ? a : b).key;
  int gap(int c) => [
        for (final shift in const [0, 4, 8]) ((c >> shift & 15) - (base >> shift & 15)).abs(),
      ].reduce(max);
  final ink = Uint8List(width * height);
  for (var i = 0; i < ink.length; i++) {
    if (gap(at(i)) > 1) ink[i] = 1;
  }
  for (final (left, top, right, bottom) in text) {
    for (var y = max(0, top.floor() - 2); y < min(height, bottom.ceil() + 2); y++) {
      ink.fillRange(
        y * width + (left.floor() - 2).clamp(0, width),
        y * width + (right.ceil() + 2).clamp(0, width),
        0,
      );
    }
  }
  _dropLines(ink, width, height);

  // 以 12 点见方的格子为单位连片，够宽也够高的才算。
  const cell = 12;
  final columns = (width / cell).ceil(), rows = (height / cell).ceil();
  final filled = List.filled(columns * rows, false);
  for (var i = 0; i < ink.length; i++) {
    if (ink[i] == 1) filled[(i ~/ width) ~/ cell * columns + (i % width) ~/ cell] = true;
  }
  for (var start = 0; start < filled.length; start++) {
    if (!filled[start]) continue;
    filled[start] = false;
    var (l, r, t, b) = (columns, 0, rows, 0);
    final open = [start];
    while (open.isNotEmpty) {
      final i = open.removeLast();
      final (x, y) = (i % columns, i ~/ columns);
      (l, r, t, b) = (min(l, x), max(r, x), min(t, y), max(b, y));
      for (var ny = max(0, y - 1); ny <= min(rows - 1, y + 1); ny++) {
        for (var nx = max(0, x - 1); nx <= min(columns - 1, x + 1); nx++) {
          final next = ny * columns + nx;
          if (!filled[next]) continue;
          filled[next] = false;
          open.add(next);
        }
      }
    }
    if ((r - l + 1) * cell >= 96 && (b - t + 1) * cell >= 72) return true;
  }
  return false;
}

/// 去掉细的横线、竖线：一个方向上连着 24 点以上，另一个方向上不到 4 点。
void _dropLines(Uint8List ink, int width, int height) {
  final drop = <int>[];
  void scan(int lanes, int length, int Function(int lane, int i) index) {
    for (var lane = 0; lane < lanes; lane++) {
      var from = 0;
      for (var i = 0; i <= length; i++) {
        if (i < length && ink[index(lane, i)] == 1) continue;
        if (i - from >= 24) {
          for (var k = from; k < i; k++) {
            // 横过来量有多厚。
            var thick = 1;
            for (var d = 1; lane - d >= 0 && thick < 4 && ink[index(lane - d, k)] == 1; d++) {
              thick++;
            }
            for (var d = 1; lane + d < lanes && thick < 4 && ink[index(lane + d, k)] == 1; d++) {
              thick++;
            }
            if (thick < 4) drop.add(index(lane, k));
          }
        }
        from = i + 1;
      }
    }
  }

  scan(height, width, (y, x) => y * width + x);
  scan(width, height, (x, y) => y * width + x);
  for (final i in drop) {
    ink[i] = 0;
  }
}
