import 'package:flutter/material.dart';

import '../../design/motion.dart';
import 'streaming_text.dart' show splitWordGroups, streamingGroupGap;

/// 助手输入框的控制器：语音识别出的字填进来时，按词一组依次淡入，与回答流式到来时
/// 同一种（每组 [Motion.enter]，组间 [streamingGroupGap]）。
///
/// 淡入直接画在输入框自己的文字上（[buildTextSpan]），不另叠一层：折行、滚动与输入框
/// 完全一致，淡完就是普通的文字，光标落在末尾。
class FadeInTextController extends TextEditingController {
  /// 淡入的那段从第几个字起。
  int _from = 0;

  /// 每组到第几个字为止、什么时候开始淡入（[_now] 的时间轴）。
  final _groups = <({int end, Duration at})>[];
  Duration _now = Duration.zero;

  bool get fading => _groups.isNotEmpty;

  /// 末组淡完的时刻。
  Duration get fadeEnd => _groups.isEmpty ? Duration.zero : _groups.last.at + Motion.enter;

  /// 把 [text] 接在已有的字后面，光标放到末尾。[animate] 为假时直接显示（减少动态效果）。
  /// 接着中文写的不加空格，接着英文写的隔一个空格。
  void fadeIn(String text, {required bool animate}) {
    final before = this.text.trimRight();
    final joiner = before.isEmpty || _cjkEnd.hasMatch(before) ? '' : ' ';
    final full = '$before$joiner$text';
    _groups.clear();
    value = TextEditingValue(text: full, selection: TextSelection.collapsed(offset: full.length));
    // 先换字再排组：换字时有组会被当成人自己改了字。
    _from = before.length + joiner.length;
    _now = Duration.zero;
    if (animate) {
      var at = Duration.zero;
      for (final end in splitWordGroups(full, _from)) {
        _groups.add((end: end, at: at));
        at += streamingGroupGap;
      }
    }
    notifyListeners();
  }

  static final _cjkEnd = RegExp(r'[　-〿㐀-鿿＀-￯]$');

  /// 往前走到 [now]（从 [fadeIn] 那一刻算起）。淡完以后不再有组。
  void advance(Duration now) {
    _now = now;
    if (now >= fadeEnd) _groups.clear();
    notifyListeners();
  }

  @override
  set value(TextEditingValue newValue) {
    // 人自己改了字：不再淡，照常显示。
    if (_groups.isNotEmpty && newValue.text != text) _groups.clear();
    super.value = newValue;
  }

  @override
  TextSpan buildTextSpan({required BuildContext context, TextStyle? style, required bool withComposing}) {
    if (_groups.isEmpty || text.length < _groups.last.end) {
      return super.buildTextSpan(context: context, style: style, withComposing: withComposing);
    }
    final color = style?.color ?? DefaultTextStyle.of(context).style.color!;
    final spans = <TextSpan>[TextSpan(text: text.substring(0, _from))];
    var at = _from;
    for (final g in _groups) {
      final t = ((_now - g.at).inMicroseconds / Motion.enter.inMicroseconds).clamp(0.0, 1.0);
      final alpha = Motion.enterCurve.transform(t);
      spans.add(TextSpan(text: text.substring(at, g.end), style: TextStyle(color: color.withValues(alpha: color.a * alpha))));
      at = g.end;
    }
    if (at < text.length) spans.add(TextSpan(text: text.substring(at)));
    return TextSpan(style: style, children: spans);
  }
}
