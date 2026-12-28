import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../update/release_notes.dart';
import '../../update/whats_new.dart';
import 'release_notes_view.dart';

/// [WhatsNewArt] 里的路径换成图：更新面板取更新渠道上的，关于页取打进包里的。
typedef WhatsNewImage = ImageProvider Function(String path);

/// 图文说明停在哪：磁贴那一层（[page] 为 null），或点开的第几页。最后一页是「其他更新」。
class WhatsNewController extends ValueNotifier<int?> {
  WhatsNewController() : super(null);

  bool get opened => value != null;
  void close() => value = null;
}

/// 图文版的更新说明，放在面板里。
///
/// 一项功能一块磁贴；点开时磁贴长成大图，下面是几条短说明，左右滑到下一项。返回时大图
/// 缩回它那块磁贴。减少动态效果时直接切换。
///
/// 高度由磁贴决定，两层一样高，屏幕矮时跟着面板缩、各自能滚。
class WhatsNewView extends StatefulWidget {
  const WhatsNewView({super.key, required this.content, required this.image, required this.controller});

  final WhatsNew content;
  final WhatsNewImage image;
  final WhatsNewController controller;

  @override
  State<WhatsNewView> createState() => _WhatsNewViewState();
}

/// 磁贴与图照这个宽度的面板做（390 宽的屏幕），更宽更窄时等比缩放。
const _designWidth = 350.0;
const _heroHeight = 200.0;
const _dotsHeight = 24.0;
const _rowHeight = 52.0;
final _radius = Radii.concentric(Radii.sheet, Gap.m);

double _rowOf(List<WhatsNewFeature> row) => switch (row.first.size) {
      WhatsNewSize.wide => 116,
      WhatsNewSize.tall => 208,
      WhatsNewSize.small => 100,
    };

class _WhatsNewViewState extends State<WhatsNewView> with SingleTickerProviderStateMixin {
  late final _c = AnimationController(vsync: this, duration: Motion.page, reverseDuration: Motion.enter)
    ..addStatusListener(_onStatus);
  late final _t = CurvedAnimation(parent: _c, curve: Motion.pageCurve, reverseCurve: Motion.backCurve);

  final _stack = GlobalKey();
  final _heroKey = GlobalKey();
  late final _tileKeys = [for (final _ in _features) GlobalKey()];

  List<WhatsNewFeature> get _features => widget.content.features;

  /// 点开后的翻页；停在磁贴那一层时没有。
  PageController? _pages;
  int _page = 0;

  /// 正在飞的那块磁贴的位置。「其他更新」没有图，不飞。
  Rect? _from;
  Rect? _to;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onController);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 大图先取好，点开时不必等。取不到的到时候只有底色。
    for (final f in _features) {
      final art = _artOf(context, f);
      precacheImage(widget.image(art.tile), context, onError: (_, _) {});
      precacheImage(widget.image(art.hero), context, onError: (_, _) {});
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onController);
    _t.dispose();
    _c.dispose();
    _pages?.dispose();
    super.dispose();
  }

  Rect? _rectOf(GlobalKey key) {
    final box = key.currentContext?.findRenderObject() as RenderBox?;
    final stack = _stack.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || stack == null || !box.hasSize) return null;
    return box.localToGlobal(Offset.zero, ancestor: stack) & box.size;
  }

  void _onController() {
    final to = widget.controller.value;
    if (to == null) {
      if (_pages == null || _c.status == AnimationStatus.reverse) return;
      setState(() {
        final flies = _page < _features.length;
        _from = flies ? _rectOf(_tileKeys[_page]) : null;
        _to = flies ? _rectOf(_heroKey) : null;
      });
      if (Motion.reduced(context)) {
        _c.value = 0;
      } else {
        _c.reverse();
      }
    } else if (_pages != null && to == _page && _c.status == AnimationStatus.reverse) {
      // 正往回收又点了同一块：从半路接着放大。
      setState(() {});
      _c.forward();
    } else if (_pages == null || _c.status == AnimationStatus.reverse) {
      final width = (_stack.currentContext!.findRenderObject()! as RenderBox).size.width - Gap.m * 2;
      setState(() {
        final old = _pages;
        // 还挂在这一帧的 PageView 上，拆下来以后再收。
        WidgetsBinding.instance.addPostFrameCallback((_) => old?.dispose());
        _pages = PageController(initialPage: to);
        _page = to;
        _from = to < _features.length ? _rectOf(_tileKeys[to]) : null;
        _to = _from == null ? null : const Offset(Gap.m, 0) & Size(width, _heroHeight * width / _designWidth);
      });
      if (Motion.reduced(context)) {
        _c.value = 1;
      } else {
        _c.forward(from: 0);
      }
    }
  }

  void _onStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed) {
      setState(() => _from = _to = null);
    } else if (status == AnimationStatus.dismissed) {
      setState(() {
        _from = _to = null;
        final old = _pages;
        _pages = null;
        // 还挂在这一帧的 PageView 上，拆下来以后再收。
        WidgetsBinding.instance.addPostFrameCallback((_) => old?.dispose());
      });
    }
  }

  void _onPage(int page) {
    setState(() => _page = page);
    if (widget.controller.opened) widget.controller.value = page;
  }

  @override
  Widget build(BuildContext context) {
    final rows = widget.content.rows;
    final more = widget.content.moreCount > 0;
    return LayoutBuilder(builder: (context, constraints) {
      final scale = (constraints.maxWidth - Gap.m * 2) / _designWidth;
      final rowHeight = math.max(_rowHeight, MediaQuery.textScalerOf(context).scale(_rowHeight / 2) + Gap.l);
      final tiles = rows.fold(0.0, (h, r) => h + _rowOf(r) * scale) + Gap.s * (rows.length - 1);
      final natural = tiles + (more ? Gap.s + rowHeight : 0) + Gap.xs;
      return SizedBox(
        // 只有一两项时磁贴很矮，留够看大图和说明的地方。
        height: math.min(constraints.maxHeight, math.max(natural, 420 * scale)),
        child: AnimatedBuilder(
          animation: _t,
          builder: (context, _) => _layers(context, scale, rowHeight),
        ),
      );
    });
  }

  Widget _layers(BuildContext context, double scale, double rowHeight) {
    final t = _t.value;
    final open = _pages != null;
    final from = _from;
    final to = _to;
    final flying = open && from != null && to != null;
    return Stack(
      key: _stack,
      clipBehavior: Clip.hardEdge,
      children: [
        Positioned.fill(
          child: IgnorePointer(
            ignoring: open,
            child: ExcludeSemantics(
              excluding: open,
              child: ExcludeFocus(
                excluding: open,
                child: Opacity(
                  opacity: 1 - const Interval(0, 0.35).transform(t),
                  child: _grid(context, scale, rowHeight, away: flying ? _page : null),
                ),
              ),
            ),
          ),
        ),
        if (open)
          Positioned.fill(
            child: IgnorePointer(
              ignoring: !widget.controller.opened,
              child: _pager(context, scale, t, flying: flying),
            ),
          ),
        if (flying)
          Positioned.fromRect(
            rect: Rect.lerp(from, to, t)!,
            child: IgnorePointer(child: ExcludeSemantics(child: _flight(context, _features[_page], t))),
          ),
      ],
    );
  }

  /// [away] 那块正飞在上面，原处空着，不然会看见两块。
  Widget _grid(BuildContext context, double scale, double rowHeight, {int? away}) {
    var i = 0;
    Widget tile(WhatsNewFeature f) {
      final at = i++;
      return Opacity(
        opacity: at == away ? 0 : 1,
        child: _TileButton(
          key: _tileKeys[at],
          feature: f,
          image: widget.image,
          onTap: () => widget.controller.value = at,
        ),
      );
    }

    final l10n = L10n.of(context);
    final c = context.colors;
    final moreCount = widget.content.moreCount;
    return ListView(
      padding: const EdgeInsets.fromLTRB(Gap.m, 0, Gap.m, Gap.xs),
      children: [
        for (final (n, row) in widget.content.rows.indexed)
          Padding(
            padding: EdgeInsets.only(top: n == 0 ? 0 : Gap.s),
            child: SizedBox(
              height: _rowOf(row) * scale,
              child: switch (row) {
                [final only] => tile(only),
                [final a, final b] => Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: Gap.s,
                    children: [Expanded(child: tile(a)), Expanded(child: tile(b))],
                  ),
                [final a, ...final rest] => Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: Gap.s,
                    children: [
                      Expanded(child: tile(a)),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          spacing: Gap.s,
                          children: [for (final f in rest) Expanded(child: tile(f))],
                        ),
                      ),
                    ],
                  ),
                [] => throw StateError('空的一行'),
              },
            ),
          ),
        if (moreCount > 0)
          Padding(
            padding: const EdgeInsets.only(top: Gap.s),
            child: RucPressScale(
              scale: 0.97,
              child: Material(
                color: c.surfaceMuted,
                shape: rucShape(_radius),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: () => widget.controller.value = _features.length,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(minHeight: rowHeight),
                    child: Padding(
                      padding: const EdgeInsets.only(left: Gap.l, right: Gap.m),
                      child: Row(
                        children: [
                          Expanded(child: Text(l10n.updateMore, style: context.type.rowTitle)),
                          Text(l10n.updateMoreCount(moreCount), style: context.type.rowMeta),
                          const SizedBox(width: Gap.xs),
                          Icon(Icons.chevron_right_rounded, size: 20, color: c.textTertiary),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _pager(BuildContext context, double scale, double t, {required bool flying}) {
    final count = _features.length + (widget.content.moreCount > 0 ? 1 : 0);
    final shown = const Interval(0.6, 1).transform(t);
    Widget text(Widget child) => Opacity(
          opacity: shown,
          child: Transform.translate(offset: Offset(0, 12 * (1 - shown)), child: child),
        );
    return Column(
      children: [
        Expanded(
          child: PageView(
            controller: _pages,
            onPageChanged: _onPage,
            children: [
              for (final (i, f) in _features.indexed)
                _FeaturePage(
                  key: ValueKey(i),
                  heroKey: i == _page ? _heroKey : null,
                  heroHeight: _heroHeight * scale,
                  hero: Opacity(
                    opacity: flying && i == _page ? 0 : 1,
                    child: _Surface(feature: f, child: _picture(context, f, hero: true)),
                  ),
                  text: text(_FeatureText(feature: f)),
                ),
              if (count > _features.length)
                text(_MorePage(sections: widget.content.more)),
            ],
          ),
        ),
        if (count > 1)
          Opacity(
            opacity: shown,
            child: SizedBox(height: _dotsHeight, child: _Dots(count: count, pages: _pages!, at: _page)),
          ),
      ],
    );
  }

  Widget _picture(BuildContext context, WhatsNewFeature f, {required bool hero}) {
    final art = _artOf(context, f);
    return _Picture(image: widget.image(hero ? art.hero : art.tile));
  }

  /// 磁贴长成大图的途中：底色同一个，磁贴里的图淡去，大图淡入。
  Widget _flight(BuildContext context, WhatsNewFeature f, double t) => _Surface(
        feature: f,
        child: Stack(
          fit: StackFit.expand,
          children: [
            Opacity(
              opacity: 1 - const Interval(0, 0.35).transform(t),
              child: _TileFace(feature: f, image: widget.image),
            ),
            Opacity(opacity: const Interval(0.2, 0.55).transform(t), child: _picture(context, f, hero: true)),
          ],
        ),
      );
}

WhatsNewArt _artOf(BuildContext context, WhatsNewFeature f) =>
    Theme.of(context).brightness == Brightness.dark ? f.dark : f.light;

class _Surface extends StatelessWidget {
  const _Surface({required this.feature, required this.child});

  final WhatsNewFeature feature;
  final Widget child;

  @override
  Widget build(BuildContext context) => Material(
        color: Color(_artOf(context, feature).color),
        shape: rucShape(_radius),
        clipBehavior: Clip.antiAlias,
        child: child,
      );
}

/// 按宽铺满、对齐左上角的图。没取到时什么都不画，露出底色。
class _Picture extends StatelessWidget {
  const _Picture({required this.image, this.fallback});

  final ImageProvider image;

  /// 取不到时换成它。
  final Widget? fallback;

  @override
  Widget build(BuildContext context) => Image(
        image: image,
        fit: BoxFit.cover,
        alignment: Alignment.topLeft,
        excludeFromSemantics: true,
        errorBuilder: (_, _, _) => fallback ?? const SizedBox.expand(),
        frameBuilder: (context, child, frame, synchronous) => synchronous
            ? child
            : AnimatedOpacity(
                opacity: frame == null ? 0 : 1,
                duration: Motion.enter,
                curve: Motion.enterCurve,
                child: child,
              ),
      );
}

/// 一块磁贴上的图与名字。
class _TileFace extends StatelessWidget {
  const _TileFace({required this.feature, required this.image});

  final WhatsNewFeature feature;
  final WhatsNewImage image;

  @override
  Widget build(BuildContext context) {
    final art = _artOf(context, feature);
    final name = Align(
      alignment: Alignment.topLeft,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, Gap.m, Gap.s, 0),
        child: Text(
          feature.title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          // 名字底下就是图，字放大太多会压上去。
          textScaler: MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.3),
          style: context.type.button.copyWith(color: Color(art.ink)),
        ),
      ),
    );
    return Stack(
      fit: StackFit.expand,
      children: [
        _Picture(image: image(art.tile), fallback: feature.titled ? null : name),
        if (feature.titled) name,
      ],
    );
  }
}

class _TileButton extends StatelessWidget {
  const _TileButton({super.key, required this.feature, required this.image, required this.onTap});

  final WhatsNewFeature feature;
  final WhatsNewImage image;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Semantics(
        button: true,
        label: feature.title,
        onTap: onTap,
        excludeSemantics: true,
        child: RucPressScale(
          scale: 0.97,
          child: _Surface(
            feature: feature,
            child: Stack(
              fit: StackFit.expand,
              children: [
                _TileFace(feature: feature, image: image),
                Material(type: MaterialType.transparency, child: InkWell(onTap: onTap)),
              ],
            ),
          ),
        ),
      );
}

class _FeaturePage extends StatelessWidget {
  const _FeaturePage({super.key, this.heroKey, required this.heroHeight, required this.hero, required this.text});

  final Key? heroKey;
  final double heroHeight;
  final Widget hero;
  final Widget text;

  @override
  Widget build(BuildContext context) => ListView(
        padding: const EdgeInsets.symmetric(horizontal: Gap.m),
        children: [
          SizedBox(key: heroKey, height: heroHeight, child: hero),
          Padding(padding: const EdgeInsets.fromLTRB(Gap.s, Gap.l, Gap.s, Gap.s), child: text),
        ],
      );
}

class _FeatureText extends StatelessWidget {
  const _FeatureText({required this.feature});

  final WhatsNewFeature feature;

  @override
  Widget build(BuildContext context) => _Section(title: feature.headline, items: feature.items);
}

class _MorePage extends StatelessWidget {
  const _MorePage({required this.sections});

  final List<ReleaseNoteSection> sections;

  @override
  Widget build(BuildContext context) => ListView(
        padding: const EdgeInsets.fromLTRB(Gap.xl, Gap.xs, Gap.xl, Gap.s),
        children: [
          for (final (i, s) in sections.indexed)
            Padding(
              padding: EdgeInsets.only(top: i == 0 ? 0 : Gap.xxl),
              child: _Section(title: s.title, items: s.items),
            ),
        ],
      );
}

class _Section extends StatelessWidget {
  const _Section({required this.title, required this.items});

  final String title;
  final List<ReleaseNoteItem> items;

  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(header: true, child: Text(title, style: context.type.heading)),
          for (final (i, item) in items.indexed)
            Padding(
              padding: EdgeInsets.only(top: i == 0 ? Gap.s + 2 : Gap.s),
              child: ReleaseNoteItemView(item),
            ),
        ],
      );
}

/// 页点跟着手走：翻到一半，当前那颗缩回一半、下一颗长出一半，与「今天」叠放的磁贴同一种。
class _Dots extends StatelessWidget {
  const _Dots({required this.count, required this.pages, required this.at});

  final int count;
  final PageController pages;

  /// 翻页还没排版时停在第几页。
  final int at;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
        child: AnimatedBuilder(
          animation: pages,
          builder: (context, _) {
            final page = pages.hasClients && pages.position.hasContentDimensions ? pages.page! : at.toDouble();
            return Row(
              mainAxisAlignment: MainAxisAlignment.center,
              spacing: 6,
              children: [
                for (var i = 0; i < count; i++)
                  if ((1 - (page - i).abs()).clamp(0.0, 1.0) case final near)
                    Container(
                      width: 6 + 12 * near,
                      height: 6,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(3),
                        color: context.colors.textPrimary.withValues(alpha: 0.2 + 0.7 * near),
                      ),
                    ),
              ],
            );
          },
        ),
      );
}
