import 'package:flutter/material.dart';

/// 0–105 号符号的条空宽度，一条一空交替；105 以前是数据与换集，后三个是三套字符集的起始符。
const _patterns = [
  '212222', '222122', '222221', '121223', '121322', '131222', '122213', '122312', '132212', '221213', //
  '221312', '231212', '112232', '122132', '122231', '113222', '123122', '123221', '223211', '221132',
  '221231', '213212', '223112', '312131', '311222', '321122', '321221', '312212', '322112', '322211',
  '212123', '212321', '232121', '111323', '131123', '131321', '112313', '132113', '132311', '211313',
  '231113', '231311', '112133', '112331', '132131', '113123', '113321', '133121', '313121', '211331',
  '231131', '213113', '213311', '213131', '311123', '311321', '331121', '312113', '312311', '332111',
  '314111', '221411', '431111', '111224', '111422', '121124', '121421', '141122', '141221', '112214',
  '112412', '122114', '122411', '142112', '142211', '241211', '221114', '413111', '241112', '134111',
  '111242', '121142', '121241', '114212', '124112', '124211', '411212', '421112', '421211', '212141',
  '214121', '412121', '111143', '111341', '131141', '114113', '114311', '411113', '411311', '113141',
  '114131', '311141', '411131', '211412', '211214', '211232',
];
const _stop = '2331112';
const _startB = 104;
const _startC = 105;

/// [text] 的 Code 128 条码，一条一空交替的宽度（以最窄的一条为 1）。
///
/// 位数是双数的纯数字两位一组（C 集），学校画的就是这种；其余一字一个（B 集）。
List<int> code128(String text) {
  if (text.isEmpty || text.codeUnits.any((u) => u < 32 || u > 126)) throw ArgumentError('条码里有不能编码的字符');
  final pairs = text.length.isEven && RegExp(r'^\d+$').hasMatch(text);
  final symbols = [
    if (pairs) ...[
      _startC,
      for (var i = 0; i < text.length; i += 2) int.parse(text.substring(i, i + 2)),
    ] else ...[
      _startB,
      for (final u in text.codeUnits) u - 32,
    ],
  ];
  var sum = symbols.first;
  for (var i = 1; i < symbols.length; i++) {
    sum += i * symbols[i];
  }
  return [
    for (final s in [...symbols, sum % 103])
      for (final w in _patterns[s].split('')) int.parse(w),
    for (final w in _stop.split('')) int.parse(w),
  ];
}

/// 条码，黑条，底由外面给成白色（深色主题下也要白底，否则扫不出）。
class Barcode extends StatelessWidget {
  const Barcode({super.key, required this.text, this.height = 64});

  final String text;
  final double height;

  @override
  Widget build(BuildContext context) => SizedBox(
        height: height,
        width: double.infinity,
        child: CustomPaint(painter: _Bars(code128(text), MediaQuery.devicePixelRatioOf(context))),
      );
}

class _Bars extends CustomPainter {
  _Bars(this.widths, this.ratio);

  final List<int> widths;
  final double ratio;

  @override
  void paint(Canvas canvas, Size size) {
    final modules = widths.fold(0, (a, b) => a + b);
    // 每条都落在整数个物理像素上，条宽的比例才准；余下的分在两边。
    final unit = (size.width * ratio / modules).floorToDouble().clamp(1.0, double.infinity) / ratio;
    var x = ((size.width - unit * modules) / 2 * ratio).roundToDouble() / ratio;
    final paint = Paint()
      ..color = const Color(0xFF000000)
      ..isAntiAlias = false;
    for (final (i, w) in widths.indexed) {
      if (i.isEven) canvas.drawRect(Rect.fromLTWH(x, 0, unit * w, size.height), paint);
      x += unit * w;
    }
  }

  @override
  bool shouldRepaint(_Bars old) => old.ratio != ratio || old.widths.join() != widths.join();
}
