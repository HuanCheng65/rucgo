import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../../design/motion.dart';
import '../../design/tokens.dart';
import '../../agent/citations.dart';
import 'answer_table.dart';
import '../browser/browser.dart';
import 'answer_markdown.dart';
import 'citation_views.dart';

/// 流式到来的回答：新来的字按词一组（中文一到三个字，英文一个词）依次淡入，每组用
/// [Motion.enter]，代替一个字一个字地跳出来。
///
/// 回答按 Markdown 排（认哪些见 answer_markdown.dart）。淡入按排出来的
/// 文字算，不按原文：标记本身不占位置，写了一半的标记先照写完的样子排，所以排出来
/// 的文字只往后长。
///
/// 还没轮到的字已经排进版面、只是透明：每一组都在自己最终的位置上出现，折行不会在
/// 半路变。模型常常一下吐出一大段，排队等着的组越多，相邻两组的间隔越短，不会越落
/// 越远。答完、全都显示出来以后可以选中文字、点链接。减少动态效果时直接显示。
///
/// 来源标注（`[n_3]`）画成句末的数字角标（[CiteMark]），号由 [citations] 给；不是来
/// 源、找不到的编号不画。角标与它前面的字一起淡入。
class StreamingText extends StatefulWidget {
  const StreamingText({
    super.key,
    required this.text,
    required this.style,
    required this.streaming,
    this.citations,
    this.onCite,
    this.compact = false,
    this.onPick,
    this.picked,
  });

  final String text;
  final TextStyle style;

  /// 还在往后长。
  final bool streaming;

  /// 这次回答引用到的来源；为空时标注一个都不画。
  final Citations? citations;

  /// 点了第几号角标。
  final ValueChanged<int>? onCite;

  /// 放在气泡里：按内容缩窄，段间近一点，长按留给气泡，不能选字。
  final bool compact;

  /// 点了一段、列表的一项、表格的一行：给的是它的文字。
  final ValueChanged<String>? onPick;

  /// 点中的那一处，衬一层底。
  final String? picked;

  @override
  State<StreamingText> createState() => _StreamingTextState();
}

/// 相邻两组开始淡入的间隔：没有积压时这么长，积压多了逐步缩短到 [_minGap]。语音识
/// 出的字填进输入框时也按这个间隔（见 `fade_in_text.dart`）。
const streamingGroupGap = Duration(milliseconds: 36);
const _minGap = Duration(milliseconds: 8);

/// 列表记号占的宽度，也是每一级缩进的宽度：项里接着的段落与项的字对齐。
const _markerWidth = 22.0;

class _StreamingTextState extends State<StreamingText> with SingleTickerProviderStateMixin {
  /// 已经排进来的文字被切成的组：到排出来的文字的第几个字为止、什么时候开始淡入。
  final _groups = <({int end, Duration at})>[];

  /// 以下各组已经完全显示。
  int _settled = 0;

  late List<AnswerBlock> _blocks;

  /// 排出来的文字：各块的文字接在一起。淡入的位置都按它算。
  late String _plain;

  late final Ticker _ticker = createTicker(_tick);
  Duration _now = Duration.zero;

  /// 链接的点按识别器，跟着重画与页面释放。
  final _taps = <TapGestureRecognizer>[];

  /// 流式淡入期间已完全定稿的块（整块都在 [_settled] 之前）：每帧重画时直接复用，
  /// 不再重建 TextSpan 与重排整篇已稳定的历史段落。
  final _settledBlocks = <int, Widget>{};
  Object? _settledThemeKey;

  @override
  void initState() {
    super.initState();
    _parse();
    // 进来时已有的字（翻回旧对话、页面重建）直接显示，不再淡一遍。
    _settled = _plain.length;
  }

  void _parse() {
    _blocks = parseAnswer(widget.text, streaming: widget.streaming);
    _plain = _blocks.map((b) => b.text).join();
    _settledBlocks.clear();
  }

  @override
  void didUpdateWidget(StreamingText old) {
    super.didUpdateWidget(old);
    if (widget.text == old.text && widget.streaming == old.streaming) return;
    final before = _plain;
    _parse();
    final plain = _plain;
    final known = _groups.isEmpty ? _settled : _groups.last.end;
    if (plain.length < known || !plain.startsWith(before.substring(0, known.clamp(0, before.length)))) {
      // 不是在原来后面接着长（正文被挪走、换了一段）：不再逐组淡入，整段照现在的显示。
      _groups.clear();
      _settled = plain.length;
      _ticker.stop();
      return;
    }
    if (plain.length == known) return;
    // 只有正在写的才逐组淡入：读出来的、换上的整段直接显示。
    if (Motion.reduced(context) || !(widget.streaming || old.streaming || _groups.isNotEmpty)) {
      _groups.clear();
      _settled = plain.length;
      return;
    }
    var at = _groups.isEmpty ? _now : _groups.last.at;
    var backlog = _groups.where((g) => g.at > _now).length;
    for (final end in splitWordGroups(plain, known)) {
      final gap = streamingGroupGap - Duration(milliseconds: backlog * 2);
      at = at + (gap < _minGap ? _minGap : gap);
      if (at < _now) at = _now;
      _groups.add((end: end, at: at));
      if (at > _now) backlog++;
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

  void _releaseTaps() {
    for (final tap in _taps) {
      tap.dispose();
    }
    _taps.clear();
  }

  @override
  void dispose() {
    _ticker.dispose();
    _releaseTaps();
    super.dispose();
  }

  /// 排出来的文字里第 [at] 个字此刻的不透明度。
  double _alphaAt(int at) {
    if (at < _settled) return 1;
    for (final g in _groups) {
      if (at < g.end) return _alphaOf(g);
    }
    return 1;
  }

  double _alphaOf(({int end, Duration at}) g) {
    final t = ((_now - g.at).inMicroseconds / Motion.enter.inMicroseconds).clamp(0.0, 1.0);
    return Motion.enterCurve.transform(t);
  }

  /// 排出来的文字 [from, to) 按淡入的组切开，各段的不透明度。
  Iterable<(int, int, double)> _pieces(int from, int to) sync* {
    var at = from;
    if (at < _settled) {
      final end = to < _settled ? to : _settled;
      yield (at, end, 1);
      at = end;
    }
    for (final g in _groups) {
      if (at >= to) return;
      if (g.end <= at) continue;
      final end = to < g.end ? to : g.end;
      yield (at, end, _alphaOf(g));
      at = end;
    }
    if (at < to) yield (at, to, 1);
  }

  /// 从排出来的文字第 [start] 个字起的几段。[tint] 不给时用正文的颜色。
  List<InlineSpan> _spans(List<AnswerRun> runs, int start, {required bool done, Color? tint}) {
    final color = tint ?? widget.style.color!;
    final link = context.colors.brand;
    final spans = <InlineSpan>[];
    var offset = start;
    for (final run in runs) {
      final runStart = offset;
      offset += run.text.length;
      if (run.cite case final String ref) {
        final n = widget.citations?.number(ref);
        if (n == null) continue;
        final onCite = widget.onCite;
        // 连接符让角标不会单独掉到下一行；角标与它所在的那一组一起淡入。
        spans
          ..add(TextSpan(text: AnswerRun.citeText.substring(0, 1)))
          ..add(WidgetSpan(
            alignment: PlaceholderAlignment.middle,
            child: Opacity(
              opacity: done ? 1 : _alphaAt(runStart + 1),
              child: CiteMark(number: n, onTap: onCite == null ? null : () => onCite(n)),
            ),
          ));
        continue;
      }
      final ink = run.link == null ? color : link;
      final style = TextStyle(
        fontWeight: run.bold ? FontWeight.w700 : null,
        fontFamily: run.code ? 'monospace' : null,
        fontSize: run.code ? widget.style.fontSize! - 1 : null,
        decoration: run.link == null ? null : TextDecoration.underline,
      );
      if (done) {
        final url = run.link;
        final tap = url == null ? null : (TapGestureRecognizer()..onTap = () => openInApp(context, url, run.text));
        if (tap != null) _taps.add(tap);
        spans.add(TextSpan(text: run.text, style: style.copyWith(color: ink, decorationColor: ink), recognizer: tap));
        continue;
      }
      for (final (from, to, alpha) in _pieces(runStart, offset)) {
        final faded = ink.withValues(alpha: ink.a * alpha);
        spans.add(TextSpan(
          text: _plain.substring(from, to),
          style: style.copyWith(color: faded, decorationColor: faded),
        ));
      }
    }
    return spans;
  }

  Widget _line(List<InlineSpan> spans, TextStyle style) => Text.rich(
        TextSpan(style: style, children: spans),
        textWidthBasis: widget.compact ? TextWidthBasis.longestLine : TextWidthBasis.parent,
      );

  Widget _table(AnswerTable table, int start, {required bool done}) {
    final cells = <List<AnswerCell>>[];
    var offset = start;
    for (final (r, row) in table.rows.indexed) {
      final tint = r == 0 ? context.colors.textSecondary : null;
      cells.add([
        for (final runs in row)
          () {
            final from = offset;
            offset += runs.fold(0, (n, r) => n + r.text.length);
            return (runs: runs, spans: _spans(runs, from, done: done, tint: tint));
          }(),
      ]);
    }
    final columns = table.columns((ref) => widget.citations?.number(ref) != null);
    if (columns.isEmpty) return const SizedBox.shrink();
    return AnswerTableView(
      rows: [for (final row in cells) [for (final i in columns) row[i]]],
      style: widget.style,
      compact: widget.compact,
      onRow: widget.onPick == null ? null : (r) => widget.onPick!(_rowText(table.rows[r])),
      pickedRow: widget.picked == null ? null : table.rows.indexWhere((row) => _rowText(row) == widget.picked),
    );
  }

  static String _rowText(List<List<AnswerRun>> row) => [
        for (final cell in row) cell.where((r) => r.cite == null).map((r) => r.text).join().trim(),
      ].where((t) => t.isNotEmpty).join('，');

  @override
  Widget build(BuildContext context) {
    final done = !widget.streaming && _groups.isEmpty;
    _releaseTaps();
    final base = widget.style;
    final color = base.color!;
    final link = context.colors.brand;
    final themeKey = Object.hash(base, color, link, widget.citations, widget.onCite);
    if (done || _settledThemeKey != themeKey) {
      _settledBlocks.clear();
      _settledThemeKey = themeKey;
    }
    final children = <Widget>[];
    var offset = 0;
    for (final (i, block) in _blocks.indexed) {
      final start = offset;
      final blockEnd = start + block.text.length;
      if (!done && blockEnd <= _settled) {
        final cached = _settledBlocks[i];
        if (cached != null) {
          offset = blockEnd;
          children.add(cached);
          continue;
        }
      }
      offset = blockEnd;
      Widget line = switch (block.kind) {
        AnswerBlockKind.rule => Divider(height: 1, thickness: 1, color: context.colors.border),
        AnswerBlockKind.heading => _line(
            _spans(block.runs, start, done: done),
            base.copyWith(fontSize: base.fontSize! + (block.level <= 2 ? 2 : 0), fontWeight: FontWeight.w600, height: 1.4),
          ),
        AnswerBlockKind.code => Container(
            decoration: ShapeDecoration(color: context.colors.surfaceMuted, shape: rucShape(Radii.inner)),
            clipBehavior: Clip.antiAlias,
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.all(Gap.m),
              child: Text.rich(TextSpan(style: base.copyWith(height: 1.5), children: _spans(block.runs, start, done: done))),
            ),
          ),
        AnswerBlockKind.table => _table(block.table!, start, done: done),
        AnswerBlockKind.text => _line(_spans(block.runs, start, done: done), base),
      };
      if (block.marker case final String marker) {
        final alpha = done ? 1.0 : _alphaAt(start);
        line = Row(
          mainAxisSize: widget.compact ? MainAxisSize.min : MainAxisSize.max,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: _markerWidth,
              child: Text(marker, style: base.copyWith(color: color.withValues(alpha: color.a * alpha))),
            ),
            Flexible(fit: widget.compact ? FlexFit.loose : FlexFit.tight, child: line),
          ],
        );
      }
      final previous = i == 0 ? null : _blocks[i - 1];
      final listy = block.marker != null || block.indent > 0;
      final previousListy = previous != null && (previous.marker != null || previous.indent > 0);
      final gap = switch ((previous, block.kind)) {
        (null, _) => 0.0,
        (_, AnswerBlockKind.heading) => widget.compact ? Gap.m : Gap.xl,
        // 标题贴着它下面的内容。
        (AnswerBlock(kind: AnswerBlockKind.heading), _) => Gap.s,
        _ => widget.compact || listy && previousListy ? Gap.s : Gap.m,
      };
      if (block.quoted) {
        line = Container(
          padding: const EdgeInsetsDirectional.only(start: Gap.m),
          decoration: BoxDecoration(
            border: BorderDirectional(start: BorderSide(color: context.colors.border, width: 2)),
          ),
          child: line,
        );
      }
      if (widget.onPick case final onPick? when block.kind != AnswerBlockKind.rule && block.kind != AnswerBlockKind.table) {
        final text = block.plain().trim();
        line = PickFrame(
          picked: text == widget.picked,
          child: GestureDetector(behavior: HitTestBehavior.opaque, onTap: () => onPick(text), child: line),
        );
      }
      final built = Padding(
        padding: EdgeInsets.only(top: gap, left: block.indent * _markerWidth),
        child: line,
      );
      if (!done && blockEnd <= _settled) _settledBlocks[i] = built;
      children.add(built);
    }
    if (widget.compact) return Column(crossAxisAlignment: CrossAxisAlignment.start, children: children);
    final column = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children);
    return done ? SelectionArea(child: column) : column;
  }
}

/// 点中的那一段衬的底，比字往外多出一圈，不占地方。
class PickFrame extends StatelessWidget {
  const PickFrame({super.key, required this.picked, required this.child});

  final bool picked;
  final Widget child;

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
        tween: Tween(end: picked ? 1 : 0),
        duration: Motion.press,
        curve: Motion.pressCurve,
        builder: (context, t, child) => CustomPaint(
          painter: _PickPainter(context.colors.background.withValues(alpha: t)),
          child: child,
        ),
        child: child,
      );
}

class _PickPainter extends CustomPainter {
  const _PickPainter(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    if (color.a == 0) return;
    final rect = const EdgeInsets.symmetric(horizontal: Gap.m, vertical: Gap.xs + 2).inflateRect(Offset.zero & size);
    canvas.drawRRect(RRect.fromRectAndRadius(rect, const Radius.circular(Radii.inner)), Paint()..color = color);
  }

  @override
  bool shouldRepaint(_PickPainter old) => old.color != color;
}

/// 从第 [from] 个字起切组，返回每组的结束位置。中文一到三个字一组（按二、三、一轮
/// 着来，读起来不机械），英文与数字一个词一组；标点与空白跟在前一组后面。
List<int> splitWordGroups(String text, int from) {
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
