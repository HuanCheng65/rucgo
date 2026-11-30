import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../../design/motion.dart';

/// 流式到来的回答：新来的字按词一组（中文一到三个字，英文一个词）依次淡入，每组用
/// [Motion.enter]，代替一个字一个字地跳出来。
///
/// 还没轮到的字已经排进版面、只是透明：每一组都在自己最终的位置上出现，折行不会在
/// 半路变。模型常常一下吐出一大段，排队等着的组越多，相邻两组的间隔越短，不会越落
/// 越远。答完、全都显示出来以后换成可选中的文字。减少动态效果时直接显示。
class StreamingText extends StatefulWidget {
  const StreamingText({super.key, required this.text, required this.style, required this.streaming});

  final String text;
  final TextStyle style;

  /// 还在往后长。
  final bool streaming;

  @override
  State<StreamingText> createState() => _StreamingTextState();
}

/// 相邻两组开始淡入的间隔：没有积压时这么长，积压多了逐步缩短到 [_minGap]。
const _gap = Duration(milliseconds: 36);
const _minGap = Duration(milliseconds: 8);

class _StreamingTextState extends State<StreamingText> with SingleTickerProviderStateMixin {
  /// 已经排进来的文字被切成的组：到第几个字为止、什么时候开始淡入。
  final _groups = <({int end, Duration at})>[];

  /// 以下各组已经完全显示，合成一段。
  int _settled = 0;

  late final Ticker _ticker = createTicker(_tick);
  Duration _now = Duration.zero;

  @override
  void initState() {
    super.initState();
    // 进来时已有的字（翻回旧对话、页面重建）直接显示，不再淡一遍。
    _settled = widget.text.length;
  }

  @override
  void didUpdateWidget(StreamingText old) {
    super.didUpdateWidget(old);
    final text = widget.text;
    final known = _groups.isEmpty ? _settled : _groups.last.end;
    if (text.length < known || !text.startsWith(old.text.substring(0, known.clamp(0, old.text.length)))) {
      // 不是在原来后面接着长（正文被挪走、换了一段）：不再逐组淡入，整段照现在的显示。
      _groups.clear();
      _settled = text.length;
      _ticker.stop();
      return;
    }
    if (text.length == known) return;
    if (Motion.reduced(context)) {
      _groups.clear();
      _settled = text.length;
      return;
    }
    var at = _groups.isEmpty ? _now : _groups.last.at;
    for (final end in _split(text, known)) {
      final backlog = _groups.where((g) => g.at > _now).length;
      final gap = _gap - Duration(milliseconds: backlog * 2);
      at = at + (gap < _minGap ? _minGap : gap);
      if (at < _now) at = _now;
      _groups.add((end: end, at: at));
    }
    if (!_ticker.isActive) {
      _now = Duration.zero;
      _ticker.start();
      // 计时从零重来：已排进来的这些按新的零点挪一挪。
      final base = _groups.first.at;
      for (var i = 0; i < _groups.length; i++) {
        _groups[i] = (end: _groups[i].end, at: _groups[i].at - base);
      }
    }
  }

  void _tick(Duration elapsed) {
    setState(() {
      _now = elapsed;
      while (_groups.isNotEmpty && _now - _groups.first.at >= Motion.enter) {
        _settled = _groups.removeAt(0).end;
      }
    });
    if (_groups.isEmpty) _ticker.stop();
  }

  @override
  void dispose() {
    _ticker.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final text = widget.text;
    if (!widget.streaming && _groups.isEmpty) return SelectableText(text, style: widget.style);
    final color = widget.style.color!;
    final spans = <TextSpan>[TextSpan(text: text.substring(0, _settled))];
    var from = _settled;
    for (final g in _groups) {
      final t = ((_now - g.at).inMicroseconds / Motion.enter.inMicroseconds).clamp(0.0, 1.0);
      final alpha = Motion.enterCurve.transform(t);
      spans.add(TextSpan(
        text: text.substring(from, g.end),
        style: TextStyle(color: color.withValues(alpha: color.a * alpha)),
      ));
      from = g.end;
    }
    return Text.rich(TextSpan(style: widget.style, children: spans));
  }
}

/// 从第 [from] 个字起切组，返回每组的结束位置。中文一到三个字一组（按二、三、一轮
/// 着来，读起来不机械），英文与数字一个词一组；标点与空白跟在前一组后面。
List<int> _split(String text, int from) {
  final ends = <int>[];
  var pos = from;
  var cjk = 0;
  var sizes = 0;
  const pattern = [2, 3, 1];
  var word = false;
  for (final ch in text.substring(from).characters) {
    final kind = _kind(ch);
    final start = pos;
    pos += ch.length;
    switch (kind) {
      case _Kind.cjk:
        if (word) {
          ends.add(start);
          word = false;
        }
        cjk++;
        if (cjk >= pattern[sizes % pattern.length]) {
          ends.add(pos);
          cjk = 0;
          sizes++;
        }
      case _Kind.word:
        if (cjk > 0) {
          ends.add(start);
          cjk = 0;
          sizes++;
        }
        word = true;
      case _Kind.trailing:
        // 标点、空白贴着前一组：上一组刚结束就并进去。
        if (ends.isNotEmpty && ends.last == start && cjk == 0 && !word) {
          ends.last = pos;
        } else if (word) {
          ends.add(pos);
          word = false;
        }
    }
  }
  if (ends.isEmpty || ends.last != pos) ends.add(pos);
  return ends;
}

enum _Kind { cjk, word, trailing }

final _letter = RegExp(r'[A-Za-z0-9]');

_Kind _kind(String ch) {
  if (_letter.hasMatch(ch)) return _Kind.word;
  final code = ch.runes.first;
  final cjk = (code >= 0x4E00 && code <= 0x9FFF) || (code >= 0x3400 && code <= 0x4DBF) || (code >= 0x20000 && code <= 0x2FFFF);
  return cjk ? _Kind.cjk : _Kind.trailing;
}
