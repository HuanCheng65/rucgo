import 'package:flutter/material.dart';

import 'motion.dart';
import 'motion_kit.dart';

/// 带数字的一小段字（余额、件数、倒计时）：变了的那几位滚过去，没变的不动。
///
/// 数涨了往上滚，跌了往下滚，看得出是涨是跌、动的是哪几位；金额、「3 项」「12:05」都能用。
/// 每一位在自己的一条竖带上滚：滚到一半又变了，从此刻的位置接着滚向新的那一位，不跳。
///
/// 按 [text] 从右往左对位，所以小数点后的位数要固定、单位要跟在数后面。涨跌从字里的数读，
/// 读不出来的（日期、时刻）按 [value] 比，都没有就当涨。只排一行，字体要是等宽数字
/// （`figure` 几种样式本身就是）。
///
/// 写法也变了的（`—` 换成分数、MB 换成 GB、小数位数不同）对不上位，整行新旧交替，不逐位滚。
///
/// 停着的时候就是一个普通的 [Text]；滚的时候只重画自己这一块，不重新排版。减少动态效果时
/// 直接换。读屏只念终值。
class RucNumberText extends StatelessWidget {
  const RucNumberText(this.text, {super.key, this.style, this.value, this.textAlign, this.suffix, this.suffixStyle});

  final String text;
  final TextStyle? style;
  final num? value;
  final TextAlign? textAlign;

  /// 紧跟在后面、样式不同、不参与滚动的一段（单位）。与数排在同一行字里，读屏连着念。
  final String? suffix;
  final TextStyle? suffixStyle;

  static final _figure = RegExp(r'[-−+]?\d[\d,]*(?:\.(\d+))?');

  /// 这行字的写法：数换成记号，只留小数有几位。
  static String _shapeOf(String s) => s.replaceAllMapped(_figure, (m) => '#${'.' * (m.group(1)?.length ?? 0)}');

  @override
  Widget build(BuildContext context) {
    final direction = Directionality.of(context);
    return RucSwitcher(
      fast: true,
      alignment: switch (textAlign) {
        TextAlign.center => Alignment.topCenter,
        TextAlign.right => Alignment.topRight,
        TextAlign.left => Alignment.topLeft,
        TextAlign.end => AlignmentDirectional.topEnd.resolve(direction),
        _ => AlignmentDirectional.topStart.resolve(direction),
      },
      child: _Rolling(this, key: ValueKey(_shapeOf(text))),
    );
  }
}

class _Rolling extends StatefulWidget {
  const _Rolling(this.of, {super.key});

  final RucNumberText of;

  @override
  State<_Rolling> createState() => _RollingState();
}

/// 一位的竖带。[at] 是此刻滚到哪一格（可以是半格），[to] 是要去的那一格。
class _Reel {
  _Reel(String char) : chars = {0: char};

  final Map<int, String> chars;
  double from = 0;
  int to = 0;

  double at(double t) => from + (to - from) * t;

  void roll(String char, bool up, double t) {
    from = at(t);
    to += up ? 1 : -1;
    chars[to] = char;
    // 滚过去了的不留着。
    chars.removeWhere((k, _) => (k - from).abs() > 1 && k != to);
  }

  void hold(double t) => from = at(t);
}

class _RollingState extends State<_Rolling> with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(vsync: this, duration: Motion.enter, value: 1)
    ..addStatusListener((s) {
      if (s == AnimationStatus.completed && mounted) setState(() => _reels = null);
    });

  /// 从右往左的每一位。没在滚时为空。
  List<_Reel>? _reels;

  /// 滚之前的那行字；上一次还没滚完时，是那时候画到了多宽。
  (String, double?) _before = ('', null);
  _ReelPainter? _painter;

  /// 位数变了，这一行的左边动不动要看外面怎么摆它：靠左的不动，靠右的整段挪。量一次滚之前
  /// 与之后的左边，才知道各位原来在哪。1 是左边没动，0 是右边没动。
  double? _leftBefore;
  double? _follow;

  double? _left() {
    final box = context.findRenderObject();
    return box is RenderBox && box.attached && box.hasSize ? box.localToGlobal(Offset.zero).dx : null;
  }

  double _followOf(double shrunk) {
    if (_follow case final follow?) return follow;
    final before = _leftBefore, now = _left();
    if (shrunk == 0 || before == null || now == null) return 1;
    return _follow = (1 - (now - before) / shrunk).clamp(0.0, 1.0);
  }

  static List<String> _split(String s) => s.characters.toList().reversed.toList();

  static final _number = RegExp(r'-?\d[\d,]*(\.\d+)?');

  static num? _read(String s) {
    final m = _number.firstMatch(s)?.group(0);
    return m == null ? null : num.tryParse(m.replaceAll(',', ''));
  }

  @override
  void didUpdateWidget(_Rolling was) {
    super.didUpdateWidget(was);
    final old = was.of;
    final widget = this.widget.of;
    if (old.text == widget.text) return;
    if (Motion.reduced(context)) {
      _controller.value = 1;
      _reels = null;
      return;
    }
    final before = old.value ?? _read(old.text);
    final after = widget.value ?? _read(widget.text);
    final up = before == null || after == null || after >= before;
    final t = Motion.enterCurve.transform(_controller.value);
    final reels = _reels ?? [for (final c in _split(old.text)) _Reel(c)];
    final next = _split(widget.text);
    while (reels.length < next.length) {
      reels.add(_Reel(''));
    }
    for (final (i, reel) in reels.indexed) {
      final char = i < next.length ? next[i] : '';
      if (reel.chars[reel.to] == char) {
        reel.hold(t);
      } else {
        reel.roll(char, up, t);
      }
    }
    _before = (old.text, _reels == null ? null : _painter?.widthAt(t));
    _leftBefore = _left();
    _follow = null;
    _reels = reels;
    _controller.forward(from: 0);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final widget = this.widget.of;
    final reels = _reels;
    final inherited = DefaultTextStyle.of(context).style;
    final style = inherited.merge(widget.style);
    // 单位不随数字：大号数字收紧了字距，单位的字小，跟着收会挤在一起。
    final own = widget.suffixStyle;
    final suffixStyle = own == null
        ? style
        : inherited.merge(own).copyWith(
              letterSpacing: own.letterSpacing ?? inherited.letterSpacing ?? 0,
              fontFeatures: own.fontFeatures ?? inherited.fontFeatures ?? const [],
            );
    // 滚的时候这一行字还在，只是不画出来：大小、基线、读屏都照它。
    return CustomPaint(
      foregroundPainter: _painter = reels == null
          ? null
          : _ReelPainter(
              reels: reels,
              before: _before,
              follow: _followOf,
              turn: _controller,
              text: widget.text,
              suffix: widget.suffix == null ? null : TextSpan(text: widget.suffix, style: suffixStyle),
              style: style,
              scaler: MediaQuery.textScalerOf(context),
              direction: Directionality.of(context),
              align: widget.textAlign ?? TextAlign.start,
            ),
      child: Text.rich(
        TextSpan(children: [
          TextSpan(
            text: widget.text,
            style: reels == null ? widget.style : style.copyWith(color: Colors.transparent),
          ),
          if (widget.suffix case final suffix?) TextSpan(
              text: suffix,
              style: reels == null ? suffixStyle : suffixStyle.copyWith(color: Colors.transparent),
            ),
        ]),
        maxLines: 1,
        softWrap: false,
        overflow: TextOverflow.ellipsis,
        textAlign: widget.textAlign,
        // 省略号与行高照数字的样式，不照外面继承来的。
        style: widget.style,
      ),
    );
  }
}

class _ReelPainter extends CustomPainter {
  _ReelPainter({
    required this.reels,
    required this.before,
    required this.follow,
    required this.turn,
    required this.text,
    required this.suffix,
    required this.style,
    required this.scaler,
    required this.direction,
    required this.align,
  }) : super(repaint: turn);

  final List<_Reel> reels;
  final (String, double?) before;
  final double Function(double shrunk) follow;
  final Animation<double> turn;
  final String text;
  final TextSpan? suffix;
  final TextStyle style;
  final TextScaler scaler;
  final TextDirection direction;
  final TextAlign align;

  /// 一格滚多远，按字高的几成。
  static const _step = 0.5;

  /// 淡入淡出直接改字色，不另开图层。
  TextPainter _glyph(String s, [TextSpan? then, double alpha = 1]) => TextPainter(
        text: TextSpan(
          style: alpha == 1 ? style : style.copyWith(color: style.color?.withValues(alpha: style.color!.a * alpha)),
          children: [TextSpan(text: s), ?then],
        ),
        textDirection: direction,
        textScaler: scaler,
        maxLines: 1,
      )..layout();

  /// 滚动期间不变的只排一次：整行的位置、不动的那几位。每帧只排正在淡入淡出的字。
  late final TextPainter _whole = _glyph(text, suffix);
  late final List<double> _x = [
    for (final (at, _) in _offsets(text)) _whole.getOffsetForCaret(TextPosition(offset: at), Rect.zero).dx,
  ];
  final _still = <String, TextPainter>{};

  /// 单位单独画：位数变了时它跟着数一起挪。
  late final TextPainter? _unit = suffix == null
      ? null
      : (TextPainter(text: suffix, textDirection: direction, textScaler: scaler, maxLines: 1)..layout());

  /// 数占多宽（不含单位）：滚完以后，与开始滚的时候。
  late final double _now = _whole.getOffsetForCaret(TextPosition(offset: text.length), Rect.zero).dx;
  late final double _then = before.$2 ?? _glyph(before.$1).width;

  double widthAt(double t) => _now + (_then - _now) * (1 - t);

  static Iterable<(int, String)> _offsets(String s) sync* {
    var at = 0;
    for (final c in s.characters) {
      yield (at, c);
      at += c.length;
    }
  }

  @override
  void paint(Canvas canvas, Size size) {
    final t = Motion.enterCurve.transform(turn.value);
    // 排不下、要省略号的极窄处不逐位滚。
    if (_whole.width > size.width + 0.5) {
      final cut = _glyph(text, suffix)
        ..ellipsis = '…'
        ..layout(maxWidth: size.width);
      cut.paint(canvas, Offset.zero);
      cut.dispose();
      return;
    }
    final free = size.width - _whole.width;
    final left = switch (align) {
      TextAlign.center => free / 2,
      TextAlign.right => free,
      TextAlign.end when direction == TextDirection.ltr => free,
      TextAlign.start when direction == TextDirection.rtl => free,
      _ => 0.0,
    };
    final height = _whole.height;
    final base = _whole.computeDistanceToActualBaseline(TextBaseline.alphabetic);
    // 位数变了：各位从原来的地方滑到新的地方，不是先跳过去再滚。
    final moved = widthAt(t) - _now;
    canvas.translate(moved * (free < 0.5 ? follow(_then - _now) : 1 - left / free), 0);
    if (_unit case final unit?) {
      unit.paint(canvas, Offset(left + _now, base - unit.computeDistanceToActualBaseline(TextBaseline.alphabetic)));
    }
    // 多出来、正在退场的几位接着往左排。
    var edge = left;
    for (final (i, reel) in reels.indexed) {
      final pos = reel.at(t);
      double? dx = i < _x.length ? left + _x[_x.length - 1 - i] : null;
      for (final MapEntry(key: k, value: char) in reel.chars.entries) {
        final away = k - pos;
        final alpha = (1 - away.abs()).clamp(0.0, 1.0);
        if (char.isEmpty || alpha == 0) continue;
        final p = alpha == 1 ? _still[char] ??= _glyph(char) : _glyph(char, null, alpha);
        dx ??= edge -= p.width;
        p.paint(
          canvas,
          Offset(dx, base - p.computeDistanceToActualBaseline(TextBaseline.alphabetic) + away * height * _step),
        );
        if (alpha < 1) p.dispose();
      }
    }
  }

  @override
  bool shouldRepaint(_ReelPainter old) => true;
}

/// 一个整数：还没有时不画，第一次有了淡入，之后变了按位滚过去（见 [RucNumberText]）。
///
/// 第一次有数时直接显示终值、淡入，不从 0 滚上来：那等于说「刚刚涨了这么多」，是错的。
class RucRollingNumber extends StatelessWidget {
  const RucRollingNumber({
    super.key,
    required this.value,
    required this.style,
    this.unit,
    this.unitStyle,
  });

  final int? value;
  final TextStyle style;

  /// 跟在数字后面的单位，空一格。
  final String? unit;
  final TextStyle? unitStyle;

  @override
  Widget build(BuildContext context) {
    final value = this.value;
    return RucSwitcher(
      alignment: AlignmentDirectional.topStart.resolve(Directionality.of(context)),
      child: value == null
          ? const SizedBox.shrink(key: ValueKey(false))
          : RucNumberText(
              '$value',
              key: const ValueKey(true),
              style: style,
              suffix: unit == null ? null : ' $unit',
              suffixStyle: unitStyle,
            ),
    );
  }
}
