/// 设置 › 模型 › 用量：配置的模型服务花了多少、花在哪。
///
/// 主角是钱：知道价格的按价格算；一个都不知道价格时整页换成 token 数。用途分两组，用户自己
/// 用的与自动运行的——后者平时看不见。
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show HapticFeedback, TextInputType;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../agent/model_prices.dart';
import '../../agent/model_usage.dart';
import '../../capabilities/permissions.dart';
import '../../design/components.dart';
import '../../design/menu.dart';
import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../miniapp/apps.dart' show miniAppByCaller;
import '../../miniapp/builder/build_screen.dart';
import '../../miniapp/manage/app_page.dart';
import '../../miniapp/manage/manage_parts.dart' show pushManage;
import '../../miniapp/manage/permission_pages.dart';
import '../../miniapp/user_apps.dart';
import '../../state/assistant.dart';
import '../../state/chat_history.dart';
import '../../state/dependencies.dart';
import '../../state/model_usage.dart';
import '../../state/assistant_prefill.dart' show chatToShowProvider;
import '../../plugins/optional.dart' show OptionalPlugin, OptionalSettings;
import '../../state/plugins.dart';
import '../../state/reminders.dart' show notificationsAllowedProvider;
import '../../state/tasks.dart';
import '../async_view.dart';
import '../browser/browser_actions.dart' show openInSystemBrowser;
import '../mail/mail_prefs_page.dart';
import '../settings/settings_widgets.dart';
import '../today/tiles/tile_specs.dart' show TodayNav;
import 'assistant_model_page.dart' show SettingsInputRow;
import 'assistant_page.dart';
import 'assistant_settings_page.dart' show ThinkingPage;
import 'spawned_page.dart' show SpawnedPage;
import 'tasks_page.dart';

/// 页面上的一项用途。
enum UsageKind {
  chat,
  build,
  apps,
  write,
  translate,
  add,
  test,
  other,
  task,
  mail,

  /// 一个能开关的自带插件到点自己跑的。
  plugin,
  otherAutomatic;

  bool get automatic => index >= task.index;
}

/// 一项用途。[plugin] 是 [UsageKind.plugin] 的哪一个，停用了也还列着。
@immutable
class UsageSource {
  const UsageSource(this.kind, [this.plugin]);

  factory UsageSource.of(ModelUse use, List<OptionalPlugin> plugins) => switch (use.kind) {
    ModelUseKind.chat => const UsageSource(UsageKind.chat),
    ModelUseKind.build => const UsageSource(UsageKind.build),
    ModelUseKind.apps => const UsageSource(UsageKind.apps),
    ModelUseKind.write => const UsageSource(UsageKind.write),
    ModelUseKind.translate => const UsageSource(UsageKind.translate),
    ModelUseKind.add => const UsageSource(UsageKind.add),
    ModelUseKind.test => const UsageSource(UsageKind.test),
    ModelUseKind.voice || ModelUseKind.other => const UsageSource(UsageKind.other),
    ModelUseKind.task => const UsageSource(UsageKind.task),
    ModelUseKind.mail => const UsageSource(UsageKind.mail),
    ModelUseKind.trigger => switch (plugins.where((p) => use.id?.startsWith('${p.id}.') ?? false).firstOrNull) {
      final plugin? when plugin.settings != null => UsageSource(UsageKind.plugin, plugin),
      _ => const UsageSource(UsageKind.otherAutomatic),
    },
  };

  final UsageKind kind;
  final OptionalPlugin? plugin;

  String label(L10n l10n) => switch (kind) {
    UsageKind.chat => l10n.usageChat,
    UsageKind.build => l10n.usageBuild,
    UsageKind.apps => l10n.usageApps,
    UsageKind.write => l10n.usageWrite,
    UsageKind.translate => l10n.usageTranslate,
    UsageKind.add => l10n.usageAdd,
    UsageKind.test => l10n.usageTest,
    UsageKind.task => l10n.tasksTitle,
    UsageKind.mail => l10n.usageMail,
    UsageKind.plugin => plugin!.settings!.title(l10n),
    UsageKind.other || UsageKind.otherAutomatic => l10n.usageOther,
  };

  @override
  bool operator ==(Object other) => other is UsageSource && other.kind == kind && other.plugin?.id == plugin?.id;

  @override
  int get hashCode => Object.hash(kind, plugin?.id);
}

/// 「12.3 万」「5238 万」「1.24 亿」；英文用 12.3K 这类写法。
String tokenCount(L10n l10n, int n) {
  if (!l10n.localeName.startsWith('zh')) return NumberFormat.compact(locale: l10n.localeName).format(n);
  if (n < 10000) return '$n';
  if (n < 1000000) return '${NumberFormat('0.#').format(n / 10000)} 万';
  if (n < 100000000) return '${(n / 10000).round()} 万';
  return '${NumberFormat('0.##').format(n / 100000000)} 亿';
}

/// 「¥5.56」「不足 ¥0.01」。
String costText(L10n l10n, double yuan) => yuan <= 0
    ? '¥0'
    : yuan < 0.01
    ? l10n.usageUnder
    : '¥${yuan.toStringAsFixed(2)}';

/// 一批账按 [prices] 算出来的数。
class UsageSum {
  UsageSum(Iterable<UsageRecord> records, PriceBook prices) {
    for (final r in records) {
      if (r.seconds > 0) {
        seconds += r.seconds;
        continue;
      }
      tokens += r.tokens;
      input += r.input;
      cached += r.cached;
      output += r.output;
      if (prices.partsOf(r) case final cost?) {
        this.cost = (this.cost ?? const UsageCost()) + cost;
      } else {
        unpriced = true;
      }
    }
  }

  /// 知道价格的那些花了多少；一个都不知道为空。
  UsageCost? cost;
  var tokens = 0;
  var input = 0;
  var cached = 0;
  var output = 0;
  var seconds = 0;

  /// 有不知道价格的。
  var unpriced = false;

  bool get isEmpty => tokens == 0;

  String text(L10n l10n) {
    if (cost case final cost?) return costText(l10n, cost.total);
    return isEmpty ? '¥0' : l10n.usageTokens(tokenCount(l10n, tokens));
  }
}

typedef _Loaded = ({List<UsageRecord> records, PriceBook prices});

class UsagePage extends ConsumerStatefulWidget {
  const UsagePage({super.key});

  static Future<void> open(BuildContext context) =>
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const UsagePage()));

  @override
  ConsumerState<UsagePage> createState() => _UsagePageState();
}

class _UsagePageState extends ConsumerState<UsagePage> {
  late final DateTime _now = ref.read(assistantClockProvider)();
  late DateTime _month = DateTime(_now.year, _now.month);

  /// 只看这一天；0 是整个月。
  int _day = 0;

  void _go(int months) => setState(() {
    _month = DateTime(_month.year, _month.month + months);
    _day = 0;
  });

  Future<void> _setCap(int? yuan) async {
    await ref.read(usageCapProvider.notifier).set(yuan);
    if (yuan == null || !mounted) return;
    final container = ProviderScope.containerOf(context);
    final scheduler = ref.read(reminderSchedulerProvider);
    if (!scheduler.settings.permissionAsked) {
      await scheduler.settings.setPermissionAsked();
      if (!await scheduler.port.enabled()) await scheduler.port.request();
      container.invalidate(notificationsAllowedProvider);
    }
    await remindOfUsage(container);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final prices = ref.watch(modelPricesProvider);
    final month = ref.watch(usageMonthProvider(_month));
    final cap = ref.watch(usageCapProvider);
    final AsyncValue<_Loaded> loaded = switch ((month, prices)) {
      (AsyncData(value: final records), AsyncData(value: final book)) => AsyncData((records: records, prices: book)),
      (AsyncError(:final error, :final stackTrace), _) || (_, AsyncError(:final error, :final stackTrace)) =>
        AsyncError(error, stackTrace),
      _ => const AsyncLoading(),
    };
    final whole = switch (loaded) {
      AsyncData(:final value) => UsageSum(value.records, value.prices),
      _ => null,
    };
    return PopScope(
      canPop: _day == 0,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) setState(() => _day = 0);
      },
      child: Scaffold(
        body: RucPage(
          title: l10n.usageTitle,
          padding: const EdgeInsets.only(bottom: Gap.xxl),
          children: [
            // 放在一个 Column 里，一屏以外的也造出来：从设置搜索跳来时才找得到那一行。
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _MonthBar(
                  month: _month,
                  day: _day,
                  now: _now,
                  first: ref.watch(usageFirstProvider).value,
                  onGo: _go,
                ),
                RucAsync(
                  value: loaded,
                  onRetry: () => ref
                    ..invalidate(usageMonthProvider)
                    ..invalidate(modelPricesProvider),
                  data: (v) => _Month(
                    month: _month,
                    day: _day,
                    records: v.records,
                    prices: v.prices,
                    onDay: (d) {
                      HapticFeedback.selectionClick();
                      setState(() => _day = d);
                    },
                  ),
                ),
                // 一个价格都不知道时算不出钱，提醒也没有意义。
                RucExpand(
                  open: _day == 0 && (whole == null || whole.isEmpty || whole.cost != null),
                  builder: (context) => SettingsGroup(
                    footer: l10n.usageNote,
                    children: [
                      RucMenu(
                        semanticLabel: l10n.usageCap,
                        groups: [
                          [
                            for (final yuan in [null, ...UsageCap.choices])
                              RucMenuItem(
                                label: yuan == null ? l10n.usageCapNone : l10n.usageCapValue(yuan),
                                selected: yuan == cap,
                                onTap: () => unawaited(_setCap(yuan)),
                              ),
                          ],
                        ],
                        triggerBuilder: (context, toggle) => SettingsTile(
                          title: l10n.usageCap,
                          value: cap == null ? l10n.usageCapNone : l10n.usageCapValue(cap),
                          popup: true,
                          onTap: toggle,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

String _monthName(L10n l10n, DateTime month, DateTime now) =>
    (month.year == now.year ? DateFormat.MMM(l10n.localeName) : DateFormat.yMMM(l10n.localeName)).format(month);

String _dayName(L10n l10n, DateTime day) => DateFormat.MMMd(l10n.localeName).format(day);

/// 「12月」与前后翻的两个箭头。
class _MonthBar extends StatelessWidget {
  const _MonthBar({required this.month, required this.day, required this.now, required this.first, required this.onGo});

  final DateTime month;
  final int day;
  final DateTime now;

  /// 最早记到哪个月。
  final DateTime? first;
  final ValueChanged<int> onGo;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    Widget arrow(IconData icon, String label, int to, bool enabled) => IconButton(
      tooltip: label,
      onPressed: enabled ? () => onGo(to) : null,
      icon: Icon(icon, size: 24),
      color: c.textPrimary,
      disabledColor: c.textTertiary.withValues(alpha: 0.4),
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(pageInset + Gap.xs, 0, Gap.s, 0),
      child: Row(
        children: [
          Expanded(
            child: RucSwitcher(
              fast: true,
              child: Text(
                key: ValueKey((month, day)),
                day == 0 ? _monthName(l10n, month, now) : _dayName(l10n, DateTime(month.year, month.month, day)),
                style: context.type.label,
              ),
            ),
          ),
          arrow(Icons.chevron_left_rounded, l10n.usagePrevious, -1, first != null && month.isAfter(first!)),
          arrow(Icons.chevron_right_rounded, l10n.usageNext, 1, month.isBefore(DateTime(now.year, now.month))),
        ],
      ),
    );
  }
}

/// 自动运行的颜色。主动使用的用正文色。
Color _automaticColor(BuildContext context) =>
    Theme.of(context).brightness == Brightness.dark ? const Color(0xFFD69448) : const Color(0xFFC27C2C);

class _Month extends ConsumerWidget {
  const _Month({
    required this.month,
    required this.day,
    required this.records,
    required this.prices,
    required this.onDay,
  });

  final DateTime month;
  final int day;
  final List<UsageRecord> records;
  final PriceBook prices;
  final ValueChanged<int> onDay;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final shown = day == 0 ? records : [for (final r in records) if (r.at.day == day) r];
    final total = UsageSum(shown, prices);
    final whole = UsageSum(records, prices);
    final models = <(String, String), List<UsageRecord>>{};
    final voice = <UsageRecord>[];
    for (final r in records) {
      r.seconds > 0 ? voice.add(r) : (models[(r.host, r.model)] ??= []).add(r);
    }
    final plugins = ref.watch(optionalPluginsProvider);
    void push(Widget page) => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));

    Widget group(bool automatic) {
      final by = <UsageSource, List<UsageRecord>>{};
      for (final r in shown) {
        if (r.seconds > 0) continue;
        final source = UsageSource.of(r.use, plugins);
        if (source.kind.automatic == automatic) (by[source] ??= []).add(r);
      }
      final rows = [for (final e in by.entries) (e.key, UsageSum(e.value, prices))]
        ..sort((a, b) => _compare(a.$2, b.$2));
      if (rows.isEmpty) return const SizedBox.shrink();
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _GroupHead(
            color: automatic ? _automaticColor(context) : c.textPrimary,
            label: automatic ? l10n.usageAutomatic : l10n.usageByYou,
            value: UsageSum(by.values.expand((r) => r), prices).text(l10n),
          ),
          for (final (i, (source, sum)) in rows.indexed)
            RucGroupedItem(
              first: i == 0,
              last: i == rows.length - 1,
              child: _AmountRow(
                title: source.label(l10n),
                amount: sum.text(l10n),
                onTap: () => push(UsageSourcePage(source: source, month: month)),
              ),
            ),
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _Total(sum: total),
        RucExpand(open: day == 0, builder: (_) => const _Balance()),
        _Chart(month: month, day: day, records: records, prices: prices, byTokens: whole.cost == null, onDay: onDay),
        // 换看一天、回到整个月：明细换一批，淡换，不逐行收放。
        RucSwitcher(
          fast: true,
          resize: true,
          child: Column(
            key: ValueKey((month, day)),
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              group(false),
              group(true),
              if (day == 0 && (models.isNotEmpty || voice.isNotEmpty))
                SettingsGroup(
                  label: l10n.usageModels,
                  footer: !whole.unpriced
                      ? null
                      : whole.cost == null
                      ? l10n.usageUnpriced
                      : l10n.usageSomeUnpriced,
                  children: [
                    for (final ((host, model), sum) in [
                      for (final e in models.entries) (e.key, UsageSum(e.value, prices)),
                    ]..sort((a, b) => _compare(a.$2, b.$2)))
                      _AmountRow(
                        title: model,
                        amount: sum.text(l10n),
                        onTap: () => push(ModelUsagePage(host: host, model: model, month: month)),
                      ),
                    if (voice.isNotEmpty)
                      _AmountRow(title: l10n.usageVoice, amount: _duration(l10n, UsageSum(voice, prices).seconds)),
                  ],
                ),
            ],
          ),
        ),
      ],
    );
  }
}

/// 花得多的在前；不知道价格的按 token 排在后面。
int _compare(UsageSum a, UsageSum b) {
  final byCost = (b.cost?.total ?? -1).compareTo(a.cost?.total ?? -1);
  return byCost != 0 ? byCost : b.tokens.compareTo(a.tokens);
}

String _duration(L10n l10n, int seconds) =>
    seconds < 60 ? l10n.usageUnderMinute : l10n.usageMinutes((seconds / 60).round());

class _Total extends StatelessWidget {
  const _Total({required this.sum});

  final UsageSum sum;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: pageInset + Gap.xs),
    child: FittedBox(
      fit: BoxFit.scaleDown,
      alignment: Alignment.centerLeft,
      child: RucNumberText(sum.text(L10n.of(context)), style: context.type.figureL.copyWith(fontSize: 44, height: 1.1)),
    ),
  );
}

/// 「DeepSeek 余额 ¥23.58 ↗」，点开充值页。用别的服务时没有这一行。
class _Balance extends ConsumerWidget {
  const _Balance();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final balance = ref.watch(modelBalanceProvider);
    final (text, onTap) = switch (balance) {
      AsyncData(value: final b?) => (
        l10n.usageBalance('${b.dollars ? r'$' : '¥'}${b.amount.toStringAsFixed(2)}'),
        () => unawaited(openInSystemBrowser(context, Uri.parse('https://platform.deepseek.com/top_up'))),
      ),
      AsyncError() when !balance.isLoading => (l10n.usageBalanceFailed, () => ref.invalidate(modelBalanceProvider)),
      _ => ('', () {}),
    };
    return RucExpand(
      open: text.isNotEmpty,
      builder: (_) => Align(
        alignment: Alignment.centerLeft,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: pageInset - Gap.s + Gap.xs),
          child: InkWell(
            onTap: onTap,
            borderRadius: BorderRadius.circular(Radii.inner),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 44),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: Gap.s),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(child: Text(text, style: context.type.rowMeta.copyWith(color: c.textSecondary))),
                    const SizedBox(width: Gap.xs),
                    Icon(
                      balance.hasError ? Icons.refresh_rounded : Icons.north_east_rounded,
                      size: 16,
                      color: c.textTertiary,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 每天一根：下面是主动使用，上面是自动运行。点一根只看那天，再点一次回到整月。
class _Chart extends StatelessWidget {
  const _Chart({
    required this.month,
    required this.day,
    required this.records,
    required this.prices,
    required this.byTokens,
    required this.onDay,
  });

  final DateTime month;
  final int day;
  final List<UsageRecord> records;
  final PriceBook prices;
  final bool byTokens;
  final ValueChanged<int> onDay;

  static const _height = 132.0;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final days = DateTime(month.year, month.month + 1, 0).day;
    final byYou = List.filled(days, 0.0);
    final automatic = List.filled(days, 0.0);
    for (final r in records) {
      if (r.seconds > 0) continue;
      final v = byTokens ? r.tokens.toDouble() : prices.costOf(r) ?? 0;
      (r.use.kind.automatic ? automatic : byYou)[r.at.day - 1] += v;
    }
    var top = 0.0;
    for (var i = 0; i < days; i++) {
      top = math.max(top, byYou[i] + automatic[i]);
    }
    // 有就看得见：再少也画两像素多一点。
    double tall(double v) => v <= 0 ? 0 : math.max(2.5, v / top * (_height - 10));
    Widget piece(double v, Color color) => Container(
      height: tall(v),
      decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(2.5)),
    );
    Widget axis(int d) =>
        Text(_axisDay(l10n, d), style: context.type.cellMeta.copyWith(color: c.textTertiary));
    return Padding(
      padding: const EdgeInsets.fromLTRB(pageInset, Gap.s, pageInset, 0),
      child: Column(
        children: [
          SizedBox(
            height: _height,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var i = 0; i < days; i++)
                  Expanded(
                    child: Semantics(
                      button: byYou[i] + automatic[i] > 0,
                      selected: day == i + 1,
                      label:
                          '${_dayName(l10n, DateTime(month.year, month.month, i + 1))} '
                          '${byTokens ? l10n.usageTokens(tokenCount(l10n, (byYou[i] + automatic[i]).round())) : costText(l10n, byYou[i] + automatic[i])}',
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: byYou[i] + automatic[i] > 0 ? () => onDay(day == i + 1 ? 0 : i + 1) : null,
                        child: AnimatedOpacity(
                          opacity: day == 0 || day == i + 1 ? 1 : 0.25,
                          duration: Motion.press,
                          curve: Motion.pressCurve,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 1.5),
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.end,
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                piece(automatic[i], _automaticColor(context)),
                                if (automatic[i] > 0 && byYou[i] > 0) const SizedBox(height: 1.5),
                                piece(byYou[i], c.textPrimary),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: Gap.xs),
          ExcludeSemantics(
            child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [axis(1), axis(15), axis(days)]),
          ),
        ],
      ),
    );
  }

  static String _axisDay(L10n l10n, int d) => l10n.localeName.startsWith('zh') ? '$d日' : '$d';
}

class _GroupHead extends StatelessWidget {
  const _GroupHead({required this.color, required this.label, required this.value});

  final Color color;
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(pageInset + Gap.xs, Gap.xl, pageInset + Gap.l, Gap.s),
    child: Row(
      children: [
        Container(width: 8, height: 8, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
        const SizedBox(width: Gap.s),
        Expanded(child: Text(label, style: context.type.label)),
        Text(value, style: context.type.label.copyWith(fontFeatures: const [FontFeature.tabularFigures()])),
      ],
    ),
  );
}

/// 名称、金额，能点的再加 ›。
class _AmountRow extends StatelessWidget {
  const _AmountRow({required this.title, required this.amount, this.subtitle, this.onTap});

  final String title;
  final String amount;
  final String? subtitle;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return SettingsTile(
      title: title,
      subtitle: subtitle,
      onTap: onTap,
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            amount,
            style: context.type.rowMeta.copyWith(
              color: c.textPrimary,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
          if (onTap != null) ...[
            const SizedBox(width: 2),
            Icon(Icons.chevron_right_rounded, size: 20, color: c.textTertiary),
          ],
        ],
      ),
    );
  }
}

/// 明细页大标题下的金额。
class _PageAmount extends StatelessWidget {
  const _PageAmount(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(pageInset + Gap.xs, 0, pageInset, Gap.s),
    child: Text(text, style: context.type.figureL.copyWith(fontSize: 32)),
  );
}

/// 某个月的账与价格都读出来之后显示 [builder]。
class _WithMonth extends ConsumerWidget {
  const _WithMonth({required this.month, required this.builder});

  final DateTime month;
  final Widget Function(List<UsageRecord> records, PriceBook prices) builder;

  @override
  Widget build(BuildContext context, WidgetRef ref) => RucAsync(
    value: ref.watch(usageMonthProvider(month)),
    onRetry: () => ref.invalidate(usageMonthProvider),
    data: (records) => RucAsync(
      value: ref.watch(modelPricesProvider),
      onRetry: () => ref.invalidate(modelPricesProvider),
      data: (prices) => builder(records, prices),
    ),
  );
}

/// 一项用途：花了多少，去哪里改，具体花在哪几件事上。
class UsageSourcePage extends ConsumerWidget {
  const UsageSourcePage({super.key, required this.source, required this.month});

  final UsageSource source;
  final DateTime month;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final plugins = ref.watch(optionalPluginsProvider);
    return Scaffold(
      body: RucPage(
        title: source.label(l10n),
        padding: const EdgeInsets.only(bottom: Gap.xxl),
        children: [
          _WithMonth(
            month: month,
            builder: (all, prices) {
              final records = [for (final r in all) if (r.seconds == 0 && UsageSource.of(r.use, plugins) == source) r];
              final link = _link(l10n);
              final listed = switch (source.kind) {
                UsageKind.chat || UsageKind.build || UsageKind.apps || UsageKind.task => true,
                _ => false,
              };
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _PageAmount(UsageSum(records, prices).text(l10n)),
                  if (link case (final String title, final Widget page))
                    SettingsGroup(
                      children: [
                        SettingsTile(
                          title: title,
                          onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page)),
                        ),
                      ],
                    ),
                  if (records.isNotEmpty)
                    SettingsGroup(
                      label: listed ? l10n.usageDetails : l10n.usageRecent,
                      children: listed ? _things(context, ref, records, prices) : _days(l10n, records, prices),
                    ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }

  /// 能改变这一项用量的设置。
  (String, Widget)? _link(L10n l10n) {
    if (source.plugin?.settings case OptionalSettings(:final usageRow?, :final page)) return (usageRow(l10n), page());
    return _appLink(l10n);
  }

  (String, Widget)? _appLink(L10n l10n) => switch (source.kind) {
    UsageKind.chat => (l10n.assistantSettingsThinking, const ThinkingPage()),
    UsageKind.task => (l10n.tasksTitle, const TasksPage()),
    UsageKind.apps => (l10n.usageAppsPermission, const PermissionAppsPage(permission: AppPermission.ai)),
    UsageKind.mail => (l10n.mailListTasks, const MailPrefsPage()),
    UsageKind.translate => (l10n.mailTranslateAuto, const MailPrefsPage()),
    _ => null,
  };

  List<Widget> _days(L10n l10n, List<UsageRecord> records, PriceBook prices) {
    final by = <int, List<UsageRecord>>{};
    for (final r in records) {
      (by[r.at.day] ??= []).add(r);
    }
    return [
      for (final d in by.keys.toList()..sort((a, b) => b.compareTo(a)))
        _AmountRow(
          title: _dayName(l10n, DateTime(month.year, month.month, d)),
          amount: UsageSum(by[d]!, prices).text(l10n),
        ),
    ];
  }

  List<Widget> _things(BuildContext context, WidgetRef ref, List<UsageRecord> records, PriceBook prices) {
    final l10n = L10n.of(context);
    final chats = source.kind == UsageKind.chat ? ref.watch(chatListProvider) : null;
    final tasks = source.kind == UsageKind.task ? ref.watch(taskListProvider) : null;
    final drafts = source.kind == UsageKind.build ? ref.watch(_draftNamesProvider) : null;
    // 名字没读出来之前不把它们说成已删除。
    if ([chats, tasks, drafts].any((v) => v != null && v.isLoading && !v.hasValue)) return const [SizedBox(height: 56)];
    String? nameOf(String? id) => id == null
        ? null
        : switch (source.kind) {
            UsageKind.chat => chats?.value?.where((c) => c.id == id).firstOrNull?.title,
            UsageKind.task => tasks?.value?.where((b) => b.task.id == id).firstOrNull?.task.name,
            UsageKind.build => UserApps.byProject(id)?.name ?? drafts?.value?[id],
            _ => miniAppByCaller(id)?.name,
          };
    // 名字已经查不到的合成一行。
    final by = <String?, List<UsageRecord>>{};
    for (final r in records) {
      (by[nameOf(r.use.id) == null ? null : r.use.id] ??= []).add(r);
    }
    final rows = [for (final e in by.entries) (e.key, e.value.last.at, UsageSum(e.value, prices))]
      ..sort((a, b) => a.$1 == null ? 1 : b.$1 == null ? -1 : _compare(a.$3, b.$3));
    return [
      for (final (id, last, sum) in rows)
        _AmountRow(
          title:
              nameOf(id) ??
              switch (source.kind) {
                UsageKind.chat => l10n.usageDeletedChat,
                UsageKind.task => l10n.usageDeletedTask,
                _ => l10n.usageDeletedApp,
              },
          subtitle: _dayName(l10n, last),
          amount: sum.text(l10n),
          onTap: id == null ? null : _open(context, ref, id),
        ),
    ];
  }

  VoidCallback? _open(BuildContext context, WidgetRef ref, String id) => switch (source.kind) {
    UsageKind.chat => openRemiTab == null
        ? null
        : () {
            ref.read(chatToShowProvider.notifier).show(id);
            Navigator.of(context).popUntil((r) => r.isFirst);
            openRemiTab!();
          },
    UsageKind.task => () => unawaited(
      SpawnedPage.open(context, id, nav: TodayNav(openCard: () {}, openTimetable: () {})),
    ),
    UsageKind.build => () => unawaited(BuildScreen.open(context, ref, id)),
    UsageKind.apps => () => pushManage(context, MiniAppManagePage(id: miniAppByCaller(id)!.id)),
    _ => null,
  };
}

/// 制作中的应用：项目 → 名字。
final _draftNamesProvider = FutureProvider.autoDispose<Map<String, String>>(
  (ref) async => {for (final d in await UserApps.drafts()) d.project: d.name},
);

/// 一个模型：各部分用了多少，价格是多少，可以改。
class ModelUsagePage extends ConsumerWidget {
  const ModelUsagePage({super.key, required this.host, required this.model, required this.month});

  final String host;
  final String model;
  final DateTime month;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    return Scaffold(
      body: RucPage(
        title: model,
        longTitle: true,
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        padding: const EdgeInsets.only(bottom: Gap.xxl),
        children: [
          _WithMonth(
            month: month,
            builder: (all, prices) {
              final sum = UsageSum([
                for (final r in all)
                  if (r.seconds == 0 && r.host == host && r.model == model) r,
              ], prices);
              Widget part(String title, int tokens, double? cost) => cost == null
                  ? _AmountRow(title: title, amount: tokenCount(l10n, tokens))
                  : _AmountRow(
                      title: title,
                      subtitle: l10n.usageTokens(tokenCount(l10n, tokens)),
                      amount: costText(l10n, cost),
                    );
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _PageAmount(sum.text(l10n)),
                  SettingsGroup(
                    label: l10n.usageTitle,
                    children: [
                      part(l10n.usageInput, sum.input, sum.cost?.input),
                      part(l10n.usageCached, sum.cached, sum.cost?.cached),
                      part(l10n.usageOutput, sum.output, sum.cost?.output),
                    ],
                  ),
                  _Prices(host: host, model: model, prices: prices),
                ],
              );
            },
          ),
        ],
      ),
    );
  }
}

class _Prices extends ConsumerStatefulWidget {
  const _Prices({required this.host, required this.model, required this.prices});

  final String host;
  final String model;
  final PriceBook prices;

  @override
  ConsumerState<_Prices> createState() => _PricesState();
}

class _PricesState extends ConsumerState<_Prices> {
  final _input = TextEditingController();
  final _cached = TextEditingController();
  final _output = TextEditingController();

  @override
  void initState() {
    super.initState();
    _fill(widget.prices);
  }

  @override
  void dispose() {
    _input.dispose();
    _cached.dispose();
    _output.dispose();
    super.dispose();
  }

  void _fill(PriceBook prices) {
    final price = prices.priceOf(widget.host, widget.model, DateTime.now());
    _input.text = price == null ? '' : _number(price.input);
    _cached.text = price == null ? '' : _number(price.cached);
    _output.text = price == null ? '' : _number(price.output);
  }

  static String _number(double v) => NumberFormat('0.####').format(v);

  /// 输入与输出都填了才算数；缓存命中没填的按输入算。全清空等于没填过。
  void _changed() {
    final notifier = ref.read(modelPricesProvider.notifier);
    double? read(TextEditingController c) => switch (double.tryParse(c.text)) {
      final v? when v.isFinite && v >= 0 => v,
      _ => null,
    };
    final input = read(_input);
    final output = read(_output);
    if (input != null && output != null) {
      final cached = read(_cached) ?? input;
      unawaited(
        notifier.setOwn(widget.host, widget.model, ModelPrice(input: input, cached: cached, output: output)),
      );
    } else if ('${_input.text}${_cached.text}${_output.text}'.isEmpty) {
      unawaited(notifier.setOwn(widget.host, widget.model, null));
    }
  }

  Future<void> _reset() async {
    FocusScope.of(context).unfocus();
    await ref.read(modelPricesProvider.notifier).setOwn(widget.host, widget.model, null);
    if (mounted) setState(() => _fill(ref.read(modelPricesProvider).requireValue));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final PriceBook prices = widget.prices;
    final (host, model) = (widget.host, widget.model);
    final own = prices.isOwn(host, model);
    final price = prices.priceOf(host, model, DateTime.now());
    final peak = prices.peakOf(host, model);
    Widget row(String label, TextEditingController controller) => SettingsInputRow(
      label: label,
      controller: controller,
      hint: l10n.usagePriceNone,
      keyboard: const TextInputType.numberWithOptions(decimal: true),
      onChanged: _changed,
      onDone: () {},
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsGroup(
          label: l10n.usagePrice,
          footer: price == null || own
              ? null
              : [
                  if (peak != null) l10n.usagePricePeak(_number(peak.times)),
                  if (price.thinking case final thinking?) l10n.usagePriceThinking(_number(thinking)),
                  l10n.usagePriceNote,
                ].join(l10n.localeName.startsWith('zh') ? '' : ' '),
          children: [
            row(l10n.usageInput, _input),
            row(l10n.usageCached, _cached),
            row(l10n.usageOutput, _output),
          ],
        ),
        if (own && prices.lists(host, model))
          SettingsGroup(
            children: [SettingsTile(title: l10n.usagePriceReset, onTap: () => unawaited(_reset()))],
          ),
      ],
    );
  }
}

/// 设置 › 模型 最上面的一行：「用量　本月 ¥5.56 ›」。
class UsageTile extends ConsumerWidget {
  const UsageTile({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final now = ref.read(assistantClockProvider)();
    final records = ref.watch(usageMonthProvider(DateTime(now.year, now.month))).value;
    final prices = ref.watch(modelPricesProvider).value;
    return SettingsTile(
      title: l10n.usageTitle,
      value: records == null || prices == null ? null : l10n.usageThisMonth(UsageSum(records, prices).text(l10n)),
      onTap: () => UsagePage.open(context),
    );
  }
}
