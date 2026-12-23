/// Remi Ally 的入口、介绍页与设置页。没启用时进来看到介绍，启用后是设置。
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../design/components.dart';
import '../../../design/dialogs.dart';
import '../../../design/motion.dart';
import '../../../design/motion_kit.dart';
import '../../../design/page.dart';
import '../../../design/tokens.dart';
import '../../../l10n/l10n.dart';
import '../../../plugins/switches.dart';
import '../../../state/ally_sources.dart';
import '../../../state/assistant.dart';
import '../../../state/chat_history.dart';
import '../../../state/news.dart';
import '../../../state/proactive.dart';
import '../../../state/tasks.dart';
import '../../../systems/news/news.dart';
import '../../async_view.dart';
import '../../settings/settings_widgets.dart';
import '../assistant_model_page.dart' show ModelSettingsPage;
import '../remi.dart';
import '../tasks_page.dart';
import 'ally_guide_page.dart';
import 'ally_mark.dart';
import 'ally_parts.dart';

/// Remi 设置最上面的一块。
class AllyEntry extends StatelessWidget {
  const AllyEntry({super.key});

  @override
  Widget build(BuildContext context) => AllyTheme(
    child: Builder(
      builder: (context) {
        final c = context.colors;
        return Padding(
          padding: const EdgeInsets.fromLTRB(pageInset, Gap.l, pageInset, 0),
          child: RucPressScale(
            child: Material(
              color: c.background,
              shape: rucShape(Radii.card),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: () => AllyPage.open(context),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(Gap.xl, Gap.xxl, Gap.l, Gap.xl),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const AllyMark(height: 17),
                            const SizedBox(height: Gap.s),
                            Text(
                              L10n.of(context).allyTagline,
                              style: context.type.rowMeta.copyWith(color: c.textSecondary),
                            ),
                          ],
                        ),
                      ),
                      Icon(Icons.chevron_right_rounded, size: 20, color: c.textSecondary),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    ),
  );
}

class AllyPage extends ConsumerWidget {
  const AllyPage({super.key});

  static Future<void> open(BuildContext context) =>
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const AllyPage()));

  @override
  Widget build(BuildContext context, WidgetRef ref) =>
      AllyTheme(child: ref.watch(allyOnProvider) ? const _Settings() : const _Intro());
}

class _Intro extends ConsumerStatefulWidget {
  const _Intro();

  @override
  ConsumerState<_Intro> createState() => _IntroState();
}

class _IntroState extends ConsumerState<_Intro> {
  int _greetings = 0;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final t = context.type;
    final c = context.colors;
    final abilities = [
      (Icons.wb_sunny_outlined, l10n.proactiveBriefing, l10n.allyBriefingNote),
      (Icons.notifications_none_rounded, l10n.proactiveChanges, l10n.allyChangesNote),
      (Icons.campaign_outlined, l10n.allyNotices, l10n.allyNoticesNote),
      (Icons.update_rounded, l10n.tasksTitle, l10n.allyTasksNote),
    ];
    return Scaffold(
      body: RucFixedPage(
        title: '',
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(pageInset + Gap.s, Gap.l, pageInset + Gap.s, Gap.l),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    GestureDetector(
                      onTap: () => setState(() => _greetings++),
                      child: Remi(size: 80, greetings: _greetings),
                    ),
                    const SizedBox(height: Gap.xxl),
                    const AllyMark(height: 28, reveal: true),
                    const SizedBox(height: Gap.xxl),
                    _Rise(order: 2, child: Text(l10n.allyHeadline, style: t.pageTitle.copyWith(fontSize: 26))),
                    const SizedBox(height: Gap.s),
                    _Rise(order: 3, child: Text(l10n.allyIntro, style: t.body.copyWith(color: c.textSecondary))),
                    const SizedBox(height: Gap.xxl),
                    for (final (i, (icon, name, note)) in abilities.indexed)
                      _Rise(
                        order: 4 + i,
                        child: Padding(
                          padding: const EdgeInsets.only(bottom: Gap.xl),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Icon(icon, size: 24, color: c.textPrimary),
                              const SizedBox(width: Gap.l),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(name, style: t.button),
                                    const SizedBox(height: 2),
                                    Text(note, style: t.rowMeta.copyWith(color: c.textSecondary)),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(pageInset, Gap.s, pageInset, Gap.l),
              child: RucButton(
                label: l10n.allyBegin,
                primary: true,
                pill: true,
                onPressed: () async {
                  final messenger = ScaffoldMessenger.of(context);
                  if (await AllyGuidePage.open(context)) messenger.showRucSnackBar(l10n.allyOn);
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 依次往上浮现一小段。
class _Rise extends StatelessWidget {
  const _Rise({required this.order, required this.child});

  final int order;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (Motion.reduced(context)) return child;
    final wait = order * 70;
    const rise = 420;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: Duration(milliseconds: wait + rise),
      curve: Interval(wait / (wait + rise), 1, curve: Motion.enterCurve),
      builder: (context, v, child) => Opacity(
        opacity: v,
        child: Transform.translate(offset: Offset(0, 10 * (1 - v)), child: child),
      ),
      child: child,
    );
  }
}

class _Settings extends ConsumerWidget {
  const _Settings();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final choices = ref.watch(proactiveProvider);
    final save = ref.read(proactiveProvider.notifier).save;
    void push(Widget page) => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));
    final sources = {
      for (final s in ref.watch(newsSubscriptionsProvider)) s.kind == NewsSourceKind.site ? s.unit : s.key,
    }.length;
    final hasModel = ref.watch(assistantConfigProvider).value?.llm.complete ?? true;
    final saves = ref.watch(chatHistorySettingsProvider).save;
    return Scaffold(
      body: RucPage(
        title: l10n.oneChatTitle,
        largeTitle: const Padding(
          padding: EdgeInsets.only(top: Gap.m),
          child: AllyMark(height: 25),
        ),
        padding: const EdgeInsets.only(top: Gap.s, bottom: Gap.xxl),
        children: [
          if (!hasModel)
            SettingsBanner(
              icon: Icons.auto_awesome_outlined,
              title: l10n.allyNeedsModel,
              body: l10n.allyNeedsModelBody,
              actionLabel: l10n.allyNeedsModelAction,
              onAction: () => push(const ModelSettingsPage()),
            )
          else if (!saves)
            SettingsBanner(
              icon: Icons.chat_bubble_outline_rounded,
              title: l10n.allyNeedsChats,
              body: l10n.allyNeedsChatsBody,
              actionLabel: l10n.allyNeedsChatsAction,
              onAction: () => ref.read(chatHistorySettingsProvider.notifier).setSave(true),
            ),
          SettingsHighlight(
            searchKey: l10n.allyLevel,
            child: LevelCard(level: choices.level, onChanged: (v) => save(choices.copyWith(level: v))),
          ),
          SettingsGroup(
            children: [
              SettingsTile(
                title: l10n.allyNotices,
                value: sources == 0 ? l10n.allyNoneChosen : l10n.allySources(sources),
                onTap: () => push(const AllyNoticesPage()),
              ),
              SettingsTile(
                title: l10n.allyInterests,
                value: choices.interests.isEmpty ? l10n.allyNoneChosen : l10n.allyInterestCount(choices.interests.length),
                onTap: () => push(const AllyInterestsPage()),
              ),
              SettingsTile(
                title: l10n.tasksTitle,
                value: switch (ref.watch(tasksProvider)) {
                  AsyncData(:final value) when value.any((t) => t.active) =>
                    l10n.tasksActiveCount(value.where((t) => t.active).length),
                  _ => null,
                },
                onTap: () => TasksPage.open(context),
              ),
            ],
          ),
          SettingsGroup(
            children: [
              SettingsHighlight(
                searchKey: l10n.allyQuiet,
                child: QuietTile(choices: choices, onChanged: save),
              ),
            ],
          ),
          SettingsGroup(
            children: [
              SettingsTile(title: l10n.allyOff, destructive: true, onTap: () => _off(context, l10n)),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _off(BuildContext context, L10n l10n) async {
    final navigator = Navigator.of(context);
    final off = await showRucConfirm(
      context,
      title: l10n.allyOff,
      body: l10n.allyOffBody,
      confirm: l10n.allyOffConfirm,
      dismiss: l10n.actionCancel,
    );
    if (!off) return;
    // 先退回上一页再停用：停用后这一页会换成介绍，退场时不该看到它一闪。
    navigator.pop();
    unawaited(PluginSwitches.set(allyPluginId, false));
  }
}

/// Remi Ally › 学校通知。
class AllyNoticesPage extends ConsumerStatefulWidget {
  const AllyNoticesPage({super.key});

  @override
  ConsumerState<AllyNoticesPage> createState() => _AllyNoticesPageState();
}

class _AllyNoticesPageState extends ConsumerState<AllyNoticesPage> {
  /// 进来时订着的排在前面；在这一页里改勾选，行不动。
  late final _opened = ref.read(newsSubscriptionsProvider);

  @override
  Widget build(BuildContext context) {
    final keys = {for (final s in ref.watch(newsSubscriptionsProvider)) s.key};
    final opened = {for (final s in _opened) s.key};
    return AllyTheme(
      child: Builder(
        builder: (context) => Scaffold(
          body: RucPage(
            title: L10n.of(context).allyNotices,
            padding: const EdgeInsets.only(bottom: Gap.xxl),
            children: [
              RucAsync(
                value: ref.watch(noticeUnitsProvider),
                onRetry: () => ref.invalidate(noticeUnitsProvider),
                data: (units) => NoticePicker(
                  first: [
                    ...units.suggested,
                    for (final u in units.others) if (u.subscribedIn(opened)) u,
                    // 公众号与门户栏目在资讯订阅里订，这里只列已经订着的。
                    for (final s in _opened)
                      if (s.kind != NewsSourceKind.site) NoticeUnit(name: s.label, sources: [s]),
                  ],
                  others: [for (final u in units.others) if (!u.subscribedIn(opened)) u],
                  selected: (u) => u.subscribedIn(keys),
                  onToggle: (u) =>
                      ref.read(newsSubscriptionsProvider.notifier).setAll(u.sources, on: !u.subscribedIn(keys)),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Remi Ally › 感兴趣的内容。
class AllyInterestsPage extends ConsumerWidget {
  const AllyInterestsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final choices = ref.watch(proactiveProvider);
    return AllyTheme(
      child: Builder(
        builder: (context) => Scaffold(
          body: RucPage(
            title: L10n.of(context).allyInterests,
            padding: const EdgeInsets.only(bottom: Gap.xxl),
            children: [
              InterestPicker(
                selected: choices.interests,
                onChanged: (v) => ref.read(proactiveProvider.notifier).save(choices.copyWith(interests: v)),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
