import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../entries.dart';
import '../../../design/menu.dart';
import '../../../design/motion_kit.dart';
import '../../../design/tokens.dart';
import '../../../l10n/l10n.dart';
import '../../../state/activities.dart';
import '../../../state/canteen.dart';
import '../../../state/dependencies.dart';
import '../../../state/smartcard.dart';
import '../../../state/sources.dart';
import '../../../state/today_settings.dart';
import '../../../state/usage_log.dart';
import '../../../systems/smartcard/smartcard.dart';
import '../../settings/today_settings_page.dart';
import '../minute_clock.dart';
import '../suggestions.dart';
import '../today_now.dart';
import 'tile_contents.dart' show tileGap;
import 'tile_specs.dart';
import 'tile_surface.dart';

/// 磁贴库与测试里换上示例：给了就直接画它，不按规则去算、不取数。
final suggestionsSampleProvider =
    Provider<List<Suggestion> Function(L10n)?>((ref) => null, name: 'suggestionsSample');

/// 建议磁贴此刻露面的卡，下拉刷新时页面按它们去重取背后的源。只是记下来给页面看，
/// 不通知谁。
class ShownSuggestions {
  List<Suggestion> cards = const [];
}

final shownSuggestions = Provider<ShownSuggestions>((ref) => ShownSuggestions(), name: 'shownSuggestions');

/// 「建议」磁贴：固定 4×2，看起来是两张并排的 2×2 卡（中间隔网格的间距，各自圆角、
/// 各自能点）。只放打分最高的两条；只有一条时铺满；一条都没有时用两张习惯快捷卡
/// 填满。不翻页。规则与打分见 `suggestions.dart`。
///
/// 长按一张卡：菜单标题是这类建议的名字，下面减少、关闭此类建议，最后一项进设置 ›
/// 今天 › 建议内容。看的时候长按这块不进编辑（长按给了卡上的菜单），编辑从页面底下
/// 的「编辑」进；编辑时这块照常能拖，点它进设置 › 今天。
class SuggestionsTile extends ConsumerStatefulWidget {
  const SuggestionsTile({super.key, required this.extent});

  final TileExtent extent;

  @override
  ConsumerState<SuggestionsTile> createState() => _SuggestionsTileState();
}

class _SuggestionsTileState extends ConsumerState<SuggestionsTile> {
  /// 时段随时间变（饭点、21 点以后）：仅在前台可见时每分钟重新算一次。
  late final _clock = ForegroundMinuteClock(() {
    if (mounted) setState(() {});
  });

  /// 上一次画出来的卡种。新露面的记一次「露面」：同一张卡一直在，不重复记。
  Set<SuggestionKind> _shown = const {};

  /// 上一次算出来的卡。看不见时照它画。
  List<Suggestion>? _cards;

  /// 上一次 _remember 看过的源对象引用，避免每分钟无变化时重复遍历当月流水。
  Object? _rememberedUpcoming;
  Object? _rememberedTrades;
  Object? _rememberedCanteens;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _clock.syncVisibility(context);
  }

  /// 画完以后，把手上已有的东西记成几样小结论。只看已经建出来的源，不为此去取。
  void _remember() {
    final prefs = ref.read(preferencesProvider);
    final now = ref.read(sourceClockProvider)();
    T? held<T>(FutureProvider<T> provider) => ref.read(provider.exists) ? ref.read(provider).value : null;
    // 为新活动查过活动列表：记下哪天查的、见过哪些活动。
    final upcoming = held(upcomingActivitiesProvider);
    if (upcoming != null && !identical(upcoming, _rememberedUpcoming)) {
      _rememberedUpcoming = upcoming;
      unawaited(rememberActivities(prefs, upcoming, now));
    }
    // 常去的食堂：手上有本月流水、又知道有哪些食堂时算一次。
    final trades = held(monthTradesProvider((thisMonth(), TradeKind.all)));
    final canteens = held(canteenCampusProvider(ref.read(todaySettingsProvider).campus))?.places;
    if (trades != null &&
        canteens != null &&
        (!identical(trades, _rememberedTrades) || !identical(canteens, _rememberedCanteens))) {
      _rememberedTrades = trades;
      _rememberedCanteens = canteens;
      final name = usualCanteen(trades, canteens);
      if (name != null && prefs.getString(UsageKeys.canteen) != name) {
        unawaited(prefs.setString(UsageKeys.canteen, name));
      }
    }
  }

  @override
  void dispose() {
    _clock.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    // 看不见（别的标签页在前面）时不重新算：算就可能为某条规则去取数，看不见的东西
    // 不该花请求。切回来时 TickerMode 一变就会重建。
    final visible = TickerMode.valuesOf(context).enabled;
    final cards = ref.watch(suggestionsSampleProvider)?.call(l10n) ??
        (visible || _cards == null ? _compute(l10n) : _cards!);
    _cards = cards;
    ref.read(shownSuggestions).cards = cards;
    if (ref.read(suggestionsSampleProvider) == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _remember();
      });
    }
    final kinds = {for (final c in cards) ?c.kind};
    if (!kinds.containsAll(_shown) || !_shown.containsAll(kinds)) {
      final fresh = kinds.difference(_shown);
      _shown = kinds;
      // 露面记在画完以后：建造途中不写别的 provider。
      if (fresh.isNotEmpty && ref.read(suggestionsSampleProvider) == null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          for (final k in fresh) {
            unawaited(ref.read(usageLogProvider.notifier).add(UsageAction.show, k.name));
          }
        });
      }
    }
    return RucMenuFocus(
      // 一条与两条是两种排法，整块交替；同样两张时哪张换了哪张自己交替。
      child: RucSwitcher(
        child: Row(
          key: ValueKey(cards.length),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final (i, card) in cards.indexed) ...[
              if (i > 0) const SizedBox(width: tileGap),
              Expanded(
                child: RucSwitcher(
                  child: _Card(key: ValueKey(card.kind ?? card.habitFeature ?? card.reason), card: card),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  List<Suggestion> _compute(L10n l10n) {
    final now = ref.watch(sourceClockProvider)();
    final settings = ref.watch(todaySettingsProvider);
    // 关了「按使用习惯推荐」：已有的记录也不用，按时间排。
    final log = settings.habit ? ref.watch(usageLogProvider) : const <UsageEvent>[];
    final nowKeys = {for (final i in nowItems(ref, l10n, now)) i.key};
    final ranked = rank(candidates(ref, l10n, now, nowKeys: nowKeys), log, now, l10n, level: settings.level);
    if (ranked.isNotEmpty) return ranked;
    return habitShortcuts(log, now, l10n, entries: ref.watch(appEntriesProvider));
  }
}

class _Card extends ConsumerWidget {
  const _Card({super.key, required this.card});

  final Suggestion card;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    // 网格给的点按：编辑时为空，那时按下去是拖。
    final board = TileTap.of(context);
    final nav = TodayNavScope.maybeOf(context);
    final log = ref.read(usageLogProvider.notifier);
    void open() {
      if (card.kind case final kind?) unawaited(log.add(UsageAction.tap, kind.name));
      if (card.habitFeature case final feature?) unawaited(log.add(UsageAction.open, feature));
      unawaited(card.open(context, nav!));
    }

    final body = TileTap(
      onTap: board == null || nav == null ? null : open,
      child: TileSurface(
        padding: const EdgeInsets.all(Gap.l),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 1, right: Gap.xs + 1),
                  child: Text('✦', style: TextStyle(fontSize: 14, height: 1.1, color: c.textPrimary)),
                ),
                Expanded(
                  child: Text(card.reason,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: t.rowMeta.copyWith(color: c.textPrimary, fontWeight: FontWeight.w600)),
                ),
              ],
            ),
            const Spacer(),
            _Body(body: card.body),
          ],
        ),
      ),
    );
    final kind = card.kind;
    if (kind == null) return body;
    return RucLongPressMenu(
      semanticLabel: card.reason,
      header: suggestionKindName(l10n, kind),
      groups: () {
        final less = ref.read(todaySettingsProvider).level(kind) == SuggestLevel.less;
        return [
          [
            // 已是「减少」时打勾，再点一次恢复正常。
            RucMenuItem(
              label: l10n.todayMenuLess,
              selected: less,
              onTap: () => setSuggestLevel(context, ref, kind, less ? SuggestLevel.normal : SuggestLevel.less),
            ),
            RucMenuItem(
              label: l10n.todayMenuOff,
              onTap: () => setSuggestLevel(context, ref, kind, SuggestLevel.off),
            ),
          ],
          [
            RucMenuItem(
              label: l10n.todayMenuSuggestSettings,
              onTap: () => TodaySettingsPage.openSuggestions(context),
            ),
          ],
        ];
      },
      builder: (context, openMenu) => GestureDetector(
        // 编辑时不出菜单：那时长按是拖动这一块。
        onLongPress: board == null ? null : openMenu,
        child: body,
      ),
    );
  }
}

class _Body extends StatelessWidget {
  const _Body({required this.body});

  final SuggestionBody body;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    final fact = t.cellTitle.copyWith(color: c.textSecondary);
    switch (body) {
      case FigureBody(:final name, :final figure, :final unit, fact: final f):
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.label),
            const SizedBox(height: Gap.xs),
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.baseline,
                textBaseline: TextBaseline.alphabetic,
                children: [
                  Text(figure, style: t.figureL.copyWith(fontSize: 28)),
                  if (unit != null) ...[
                    const SizedBox(width: Gap.xs),
                    Text(unit, style: t.unit),
                  ],
                ],
              ),
            ),
            if (f != null) ...[
              const SizedBox(height: Gap.xs),
              Text(f, maxLines: 1, overflow: TextOverflow.ellipsis, style: fact),
            ],
          ],
        );
      case RowsBody(:final rows):
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final (i, (name, value)) in rows.indexed) ...[
              if (i > 0) Divider(height: Gap.s + 1, thickness: 0.5, color: c.border),
              Row(
                children: [
                  Expanded(
                    child: Text(name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: t.label.copyWith(color: c.textPrimary)),
                  ),
                  const SizedBox(width: Gap.s),
                  Text(value, style: t.label),
                ],
              ),
            ],
          ],
        );
      case TextBody(:final title, fact: final f):
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(title, maxLines: 3, overflow: TextOverflow.ellipsis, style: t.barTitle),
            if (f != null) ...[
              const SizedBox(height: Gap.xs),
              Text(f, maxLines: 1, overflow: TextOverflow.ellipsis, style: fact),
            ],
          ],
        );
      case QuickBody(:final icon, :final name):
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(color: c.textPrimary, shape: BoxShape.circle),
              child: Icon(icon, size: 22, color: c.surface),
            ),
            const SizedBox(height: Gap.s),
            Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.button),
          ],
        );
    }
  }
}
