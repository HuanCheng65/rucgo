import 'package:flutter/material.dart';

import '../../../design/tokens.dart';

/// 一块磁贴实际拿到几格宽、几格高。内容按它排，不分固定的几档。
///
/// 几种形状各有各的排法：
/// - **一格**（1×1）：一个数，或者图标加名字。
/// - **一行**（高 1、宽过 1）：一行说完，宽了就多带一点。
/// - **细长**（宽 1、高过 1）：竖着排。
/// - **方块**（宽 2、高 2 以上）：一个大数或一件事。
/// - **宽块**（宽 3 以上、高 2 以上）：一张清单，高多少就列多少行。
class TileExtent {
  const TileExtent(this.w, this.h);

  final int w;
  final int h;

  bool get single => w == 1 && h == 1;
  bool get row => h == 1 && w > 1;
  bool get tall => w == 1 && h > 1;
  bool get block => w == 2 && h >= 2;
  bool get wide => w >= 3 && h >= 2;
}

/// 一块磁贴此刻有多要紧。
///
/// - **平常**：白底，就是平时的样子。
/// - **注意**：值得留意但不急，标签变成人大红。
/// - **紧急**：现在就该处理，整块反色（见 [RucColors.inverse]）。红色留给余额，
///   紧急不用红底。
///
/// 叠放总是翻到最要紧的那一层。
enum TileLevel { calm, attention, urgent }

/// 这块磁贴此刻的轻重，由网格给出；磁贴里的标签据此换样子。
class TileLevelScope extends InheritedWidget {
  const TileLevelScope({super.key, required this.level, required super.child});

  final TileLevel level;

  static TileLevel of(BuildContext context) {
    final scope = context.dependOnInheritedWidgetOfExactType<TileLevelScope>();
    if (scope == null) throw StateError('磁贴要放在网格（TileBoard）里，网格给出它的轻重');
    return scope.level;
  }

  @override
  bool updateShouldNotify(TileLevelScope old) => level != old.level;
}

/// 这一层是智能叠放临时插进来的建议，标签旁标「建议」。
class TileSuggestion extends InheritedWidget {
  const TileSuggestion({super.key, required this.suggested, required super.child});

  final bool suggested;

  static bool of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<TileSuggestion>()?.suggested ?? false;

  @override
  bool updateShouldNotify(TileSuggestion old) => suggested != old.suggested;
}

/// 点磁贴做什么。由网格给，磁贴里的 [TileSurface] 拿来接住点按并画出水波纹。
///
/// 编辑时为空：那时按下去是拖动，不是打开。
class TileTap extends InheritedWidget {
  const TileTap({super.key, required this.onTap, required super.child});

  final VoidCallback? onTap;

  static VoidCallback? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<TileTap>()?.onTap;

  @override
  bool updateShouldNotify(TileTap oldWidget) => onTap != oldWidget.onTap;
}

/// 磁贴的底。颜色由各磁贴定：余额是人大红，下一节课用这门课的颜色。
///
/// 一块磁贴里可以有不止一块底（日程是「下一件」与「之后的」两块），每块都接点按，
/// 点哪块都是打开这块磁贴。
class TileSurface extends StatelessWidget {
  const TileSurface({
    super.key,
    this.color,
    this.padding = const EdgeInsets.all(Gap.l + 2),
    required this.child,
  });

  final Color? color;
  final EdgeInsets padding;
  final Widget child;

  @override
  Widget build(BuildContext context) => Material(
        color: color ?? context.colors.surface,
        shape: rucShape(Radii.card),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: TileTap.of(context),
          child: Padding(padding: padding, child: child),
        ),
      );
}

/// 磁贴左上角那行小字。
class TileLabel extends StatelessWidget {
  const TileLabel(this.text, {super.key, this.color});

  final String text;
  final Color? color;

  @override
  Widget build(BuildContext context) => Text(text,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: context.type.label.copyWith(color: color));
}

/// 一个大数，地方小就缩小，不折行。
class TileFigure extends StatelessWidget {
  const TileFigure(this.child, {super.key});

  final Widget child;

  @override
  Widget build(BuildContext context) => FittedBox(
      fit: BoxFit.scaleDown, alignment: Alignment.centerLeft, child: child);
}

/// 高度定死的磁贴里放一列不定高的东西：放不下的部分裁掉，不报溢出。
///
/// 清单的行数已经按高度算过（见各磁贴里的 `rows`），这里只兜住字号放大之类算不准
/// 的那一点。
class TileClip extends StatelessWidget {
  const TileClip({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => ClipRect(
        child: OverflowBox(
          alignment: Alignment.topLeft,
          maxHeight: double.infinity,
          child: child,
        ),
      );
}
