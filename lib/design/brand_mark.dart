import 'package:flutter/widgets.dart';

import 'brand_mark_path.dart';

/// 应用图标上的那枚白色标志：一个圆被「人」字切成三块。
///
/// 画在与圆一样大的方框里：方框边长就是圆的直径。
class BrandMark extends StatelessWidget {
  const BrandMark({super.key, required this.diameter, this.color = const Color(0xFFFFFFFF)});

  final double diameter;
  final Color color;

  /// 圆在 108 画布里的直径与圆心。与 tool/icon/generate.py 里的几何一致。
  static const canvasDiameter = 50.4;
  static const canvasCenter = 54.0;

  @override
  Widget build(BuildContext context) =>
      CustomPaint(size: Size.square(diameter), painter: _MarkPainter(color));
}

class _MarkPainter extends CustomPainter {
  const _MarkPainter(this.color);

  final Color color;

  static final Path _path = _parse(brandMarkPathData);

  @override
  void paint(Canvas canvas, Size size) {
    final scale = size.width / BrandMark.canvasDiameter;
    canvas
      ..save()
      ..scale(scale)
      ..translate(
        BrandMark.canvasDiameter / 2 - BrandMark.canvasCenter,
        BrandMark.canvasDiameter / 2 - BrandMark.canvasCenter,
      )
      ..drawPath(_path, Paint()..color = color)
      ..restore();
  }

  @override
  bool shouldRepaint(_MarkPainter oldDelegate) => oldDelegate.color != color;
}

/// 读生成的路径。生成脚本只写 M、L、Z，别的命令说明脚本改了而这里没跟上。
Path _parse(String data) {
  if (!data.startsWith('M')) throw FormatException('标志路径不是以 M 开头', data);
  final path = Path();
  final token = RegExp(r'([MLZ])([^MLZ]*)');
  for (final m in token.allMatches(data)) {
    final command = m[1]!;
    if (command == 'Z') {
      path.close();
      continue;
    }
    final xy = m[2]!.split(',');
    if (xy.length != 2) throw FormatException('标志路径里有读不懂的一段', m[0]);
    final x = double.parse(xy[0]);
    final y = double.parse(xy[1]);
    command == 'M' ? path.moveTo(x, y) : path.lineTo(x, y);
  }
  return path;
}
