import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../design/components.dart';
import '../../../../design/motion.dart';
import '../../../../design/motion_kit.dart';
import '../../../../design/page.dart';
import '../../../../design/tokens.dart';
import '../../../../l10n/l10n.dart';
import '../welcome.dart';
import '../../../switches.dart';
import '../sources.dart';
import '../../../../state/assistant.dart';
import '../../../../state/news.dart';
import '../settings.dart';
import '../../../../state/reminders.dart';
import '../../../../state/dependencies.dart';
import '../../../../ui/async_view.dart';
import '../../../../ui/assistant/assistant_page.dart' show openRemiTab;
import '../../../../ui/settings/settings_widgets.dart';
import 'ally_parts.dart';

/// 第一次启用时的三步：关注的学校通知、感兴趣的内容、主动程度与免打扰时段。
///
/// 点「完成」才一起存下并启用，直接去对话页（见 [AllyWelcome]）；中途退出什么都不改。
/// 没有外壳可切时返回真。
class AllyGuidePage extends ConsumerStatefulWidget {
  const AllyGuidePage({super.key});

  static Future<bool> open(BuildContext context) async =>
      await Navigator.of(context).push(MaterialPageRoute<bool>(builder: (_) => const AllyGuidePage())) ?? false;

  @override
  ConsumerState<AllyGuidePage> createState() => _AllyGuidePageState();
}

class _AllyGuidePageState extends ConsumerState<AllyGuidePage> {
  static const _steps = 3;

  int _step = 0;
  bool _saving = false;

  /// 选了哪些单位；没动过时是推荐的加上已经订着的。
  Set<String>? _units;
  late ProactiveChoices _choices = ref.read(proactiveProvider);

  Set<String> _start(NoticeUnits units) {
    final keys = {for (final s in ref.read(newsSubscriptionsProvider)) s.key};
    return {...units.preset, for (final u in [...units.suggested, ...units.others]) if (u.subscribedIn(keys)) u.name};
  }

  void _next({bool skip = false}) {
    if (skip) {
      if (_step == 0) _units = const {};
      if (_step == 1) _choices = _choices.copyWith(interests: ref.read(proactiveProvider).interests);
    }
    if (_step < _steps - 1) {
      setState(() => _step++);
    } else {
      _finish();
    }
  }

  Future<void> _finish() async {
    setState(() => _saving = true);
    final units = ref.read(noticeUnitsProvider).value;
    if (units != null) {
      // 只订新选的；跳过的、去掉勾的推荐项不去动已经订着的，除非用户在这里把它取消了。
      final all = [...units.suggested, ...units.others];
      final chosen = _units ?? _start(units);
      final keys = {for (final s in ref.read(newsSubscriptionsProvider)) s.key};
      final subscriptions = ref.read(newsSubscriptionsProvider.notifier);
      if (chosen.isNotEmpty) {
        await subscriptions.setAll([for (final u in all) if (u.subscribedIn(keys) && !chosen.contains(u.name)) ...u.sources], on: false);
      }
      await subscriptions.setAll([for (final u in all) if (chosen.contains(u.name) && !u.subscribedIn(keys)) ...u.sources], on: true);
    }
    await ref.read(proactiveProvider.notifier).save(_choices);
    // 开着的那段先放下，从新的一段说起。
    ref.read(assistantChatProvider.notifier).reset();
    unawaited(PluginSwitches.set(allyPluginId, true));
    final scheduler = ref.read(reminderSchedulerProvider);
    if (!scheduler.settings.permissionAsked) {
      await scheduler.settings.setPermissionAsked();
      if (!await scheduler.port.enabled()) await scheduler.port.request();
      if (mounted) ref.invalidate(notificationsAllowedProvider);
    }
    await ref.read(allyWelcomeProvider.notifier).begin();
    if (!mounted) return;
    if (openRemiTab case final open?) {
      Navigator.of(context).popUntil((r) => r.isFirst);
      open();
    } else {
      Navigator.of(context).pop(true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    return AllyTheme(
      child: PopScope(
        canPop: _step == 0,
        onPopInvokedWithResult: (popped, _) {
          if (!popped && !_saving) setState(() => _step--);
        },
        child: Builder(
          builder: (context) => Scaffold(
            body: RucFixedPage(
              title: '',
              barChild: _Progress(step: _step, of: _steps),
              actions: [
                if (_step < _steps - 1) RucTextButton(
                    label: l10n.allySkip,
                    color: context.colors.textSecondary,
                    onPressed: () => _next(skip: true),
                  ),
              ],
              body: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(
                    child: RucSwitcher(
                      child: SingleChildScrollView(
                        key: ValueKey(_step),
                        padding: const EdgeInsets.only(top: Gap.xl, bottom: Gap.xl),
                        child: _body(context, l10n),
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(pageInset, Gap.s, pageInset, Gap.l),
                    child: RucButton(
                      label: _step == _steps - 1 ? l10n.allyDone : l10n.allyContinue,
                      primary: true,
                      pill: true,
                      busy: _saving,
                      onPressed: _next,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _body(BuildContext context, L10n l10n) {
    final (title, note, child) = switch (_step) {
      0 => (l10n.allyNotices, l10n.allyNoticesHint, _notices()),
      1 => (
        l10n.allyInterests,
        l10n.allyInterestsHint,
        InterestPicker(
          selected: _choices.interests,
          onChanged: (v) => setState(() => _choices = _choices.copyWith(interests: v)),
        ),
      ),
      _ => (
        l10n.allyLevel,
        null,
        Column(
          children: [
            LevelCard(
              level: _choices.level,
              title: false,
              onChanged: (v) => setState(() => _choices = _choices.copyWith(level: v)),
            ),
            SettingsGroup(children: [QuietTile(choices: _choices, onChanged: (v) => setState(() => _choices = v))]),
          ],
        ),
      ),
    };
    // 没认出学院和培养层次时没有推荐，不写那一句。
    final shown = _step == 0 && (ref.watch(noticeUnitsProvider).value?.preset.isEmpty ?? true) ? null : note;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: pageInset + Gap.xs),
          child: Text(title, style: context.type.pageTitle),
        ),
        if (shown != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(pageInset + Gap.xs, Gap.xs, pageInset, 0),
            child: Text(shown, style: context.type.body.copyWith(color: context.colors.textSecondary)),
          ),
        const SizedBox(height: Gap.xl),
        child,
      ],
    );
  }

  Widget _notices() => RucAsync(
    value: ref.watch(noticeUnitsProvider),
    onRetry: () => ref.invalidate(noticeUnitsProvider),
    data: (units) {
      final chosen = _units ??= _start(units);
      return NoticePicker(
        first: units.suggested,
        others: units.others,
        selected: (u) => chosen.contains(u.name),
        onToggle: (u) => setState(() => _units = chosen.contains(u.name) ? ({...chosen}..remove(u.name)) : {...chosen, u.name}),
      );
    },
  );
}

class _Progress extends StatelessWidget {
  const _Progress({required this.step, required this.of});

  final int step;
  final int of;

  @override
  Widget build(BuildContext context) => Semantics(
    label: '${step + 1} / $of',
    child: Padding(
      padding: const EdgeInsets.only(left: Gap.m),
      child: Row(
        children: [
          for (var i = 0; i < of; i++)
            AnimatedContainer(
              duration: Motion.enter,
              curve: Motion.enterCurve,
              width: 20,
              height: 4,
              margin: const EdgeInsets.only(right: 6),
              decoration: ShapeDecoration(
                color: context.colors.textPrimary.withValues(alpha: i <= step ? 1 : 0.16),
                shape: const StadiumBorder(),
              ),
            ),
        ],
      ),
    ),
  );
}
