import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../design/tokens.dart';
import 'answer_markdown.dart';
import 'citation_views.dart';

/// 一格：[runs] 量宽度，[spans] 是画出来的（途中带着淡入）。
typedef AnswerCell = ({List<AnswerRun> runs, List<InlineSpan> spans});

/// 回答里的表格：行与行之间一条细线，不画外框。
///
/// 每列先按内容给宽，放不下时窄的列照旧、宽的列折行；折到 [_narrow] 还放不下的，整张表横着滑。
class AnswerTableView extends StatelessWidget {
  const AnswerTableView({super.key, required this.rows, required this.style, required this.compact, this.onRow, this.pickedRow});

  /// 第一行是表头，每行的格数相同。
  final List<List<AnswerCell>> rows;
  final TextStyle style;

  /// 放在气泡里：按内容缩窄，滑动时不越出气泡。
  final bool compact;

  /// 点了第几行；表头不算。
  final ValueChanged<int>? onRow;
  final int? pickedRow;

  /// 折行的列至少这么宽，约八个字。
  static const _narrow = 128.0;
  static const _gap = Gap.l;

  /// 一个角标连同它前面的空，按两位数算。
  static const _mark = CiteMark.size + Gap.s;

  @override
  Widget build(BuildContext context) {
    final cell = style.copyWith(fontSize: style.fontSize! - 1, height: 1.5);
    final head = cell.copyWith(fontWeight: FontWeight.w500);
    final line = BorderSide(color: context.colors.border);
    return LayoutBuilder(
      builder: (context, constraints) {
        final widths = _fit(
          [for (var i = 0; i < rows.first.length; i++) _natural(context, i, cell)],
          constraints.maxWidth,
        );
        return SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          clipBehavior: compact ? Clip.hardEdge : Clip.none,
          child: Table(
            columnWidths: {for (final (i, w) in widths.indexed) i: FixedColumnWidth(w)},
            children: [
              for (final (r, row) in rows.indexed)
                TableRow(
                  decoration: r == rows.length - 1 && r != pickedRow
                      ? null
                      : BoxDecoration(
                          color: r > 0 && r == pickedRow ? context.colors.background : null,
                          // 底色往两边多出一点，字不贴边。
                          boxShadow: r > 0 && r == pickedRow
                              ? [for (final dx in const [-Gap.m, Gap.m]) BoxShadow(color: context.colors.background, offset: Offset(dx, 0))]
                              : null,
                          border: r == rows.length - 1 ? null : Border(bottom: line),
                        ),
                  children: [
                    for (final (i, c) in row.indexed)
                      _tappable(
                        r,
                        Padding(
                        padding: EdgeInsetsDirectional.only(
                          top: r == 0 ? 0 : Gap.s,
                          bottom: Gap.s,
                          end: i == row.length - 1 ? 0 : _gap,
                        ),
                        child: Text.rich(TextSpan(style: r == 0 ? head : cell, children: c.spans)),
                      )),
                  ],
                ),
            ],
          ),
        );
      },
    );
  }

  Widget _tappable(int row, Widget child) => switch (onRow) {
        final onRow? when row > 0 => TableCell(
            verticalAlignment: TableCellVerticalAlignment.intrinsicHeight,
            child: GestureDetector(behavior: HitTestBehavior.opaque, onTap: () => onRow(row), child: child),
          ),
        _ => child,
      };

  /// 第 [column] 列不折行要多宽，含与下一列的间隔。
  double _natural(BuildContext context, int column, TextStyle style) {
    final painter = TextPainter(textDirection: Directionality.of(context), textScaler: MediaQuery.textScalerOf(context));
    var width = 0.0;
    for (final row in rows) {
      final runs = row[column].runs;
      painter
        ..text = TextSpan(
          style: style,
          children: [
            for (final r in runs)
              if (r.cite == null)
                TextSpan(
                  text: r.text,
                  style: TextStyle(fontWeight: r.bold ? FontWeight.w700 : null, fontFamily: r.code ? 'monospace' : null),
                ),
          ],
        )
        ..layout();
      final marks = row[column].spans.whereType<WidgetSpan>().length;
      width = math.max(width, painter.width + marks * _mark);
    }
    painter.dispose();
    // 量出来的零头不算进去会多折一行。
    return width.ceilToDouble() + 1 + (column == rows.first.length - 1 ? 0 : _gap);
  }

  /// 把 [natural] 排进 [max]：不够宽时从最宽的列让起，每列不窄于 [_narrow]。
  List<double> _fit(List<double> natural, double max) {
    final total = natural.fold(0.0, (a, b) => a + b);
    if (total <= max) {
      // 页面里撑满整行，多出来的给最后一列，细线才拉到头。
      return compact ? natural : [...natural.take(natural.length - 1), natural.last + max - total];
    }
    final sorted = [...natural]..sort();
    var rest = max;
    var cap = _narrow;
    for (final (i, w) in sorted.indexed) {
      final share = rest / (sorted.length - i);
      if (w > share) {
        cap = math.max(share, _narrow);
        break;
      }
      rest -= w;
    }
    return [for (final w in natural) math.min(w, cap)];
  }
}
