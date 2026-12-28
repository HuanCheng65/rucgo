import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../entries.dart';
import '../../design/components.dart';
import '../../design/dialogs.dart';
import '../../design/menu.dart';
import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../reminders/reminder_plan.dart' show ReminderKind;
import '../../state/usage_log.dart';
import '../../state/evaluation.dart';
import '../../state/identity.dart';
import '../../state/portal.dart';
import '../../systems/portal/identity.dart';
import '../../systems/portal/service_app.dart';
import '../assistant/assistant_page.dart';
import '../async_view.dart';
import '../card/pay_code_page.dart';
import '../settings/calendar_sync_page.dart';
import '../settings/reminders_page.dart';
import '../today/tiles/tile_specs.dart';
import '../../state/shell_tabs.dart';
import 'features.dart';
import '../../miniapp/builder/build_job.dart';
import '../../miniapp/builder/build_screen.dart';
import '../../miniapp/user_apps.dart';
import 'pin_menu.dart';
import 'service_list_page.dart';

/// 「服务」页。上下两半，性质不同的东西分开放：
///
/// - **应用**：本应用自己做成原生的功能，每项一枚图标，按领域分组，点了直接进。
///   清单在 [builtinFeatures]，新做好一个功能在那里加一行，这里自动多一枚。
/// - **学校服务**：门户里的网页服务。这一页只放用户自己收藏的常用，完整清单在
///   「全部」里，按课程、预约等分类筛。行尾的 ↗ 说明点了是打开网页。
///
/// 分类标签不放在这一页：「办事」「生活」与上面的组名同名，点之前分不清进的是
/// 原生页还是网页清单。
///
/// 搜索两半一起搜，应用排在前面；中间一节「在别处」列不占图标、但有人会搜的东西
/// （提醒、日历同步、助手、校园码），说明它在哪，点了直接打开。
class ServicesPage extends ConsumerStatefulWidget {
  const ServicesPage({super.key, this.controller, required this.nav});

  /// 外壳给的滚动控制器：再点一次当前标签时由它滚回顶部。
  final ScrollController? controller;

  /// 搜到「助手」时打开它要用，见 [AssistantPage.nav]。
  final TodayNav nav;

  @override
  ConsumerState<ServicesPage> createState() => _ServicesPageState();
}

class _ServicesPageState extends ConsumerState<ServicesPage> {
  final _keyword = TextEditingController();
  String _query = '';

  @override
  void initState() {
    super.initState();
    _keyword.addListener(() => setState(() => _query = _keyword.text.trim()));
  }

  @override
  void dispose() {
    _keyword.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final apps = ref.watch(serviceAppsProvider);
    return RucMenuFocus(
      child: RucPage(
        controller: widget.controller,
        title: l10n.tabServices,
        // 搜索是这一页的主要动作，吸顶留着。
        pinned: Padding(
          padding: const EdgeInsets.fromLTRB(pageInset, 0, pageInset, Gap.m),
          child: RucSearchField(
            controller: _keyword,
            hint: l10n.servicesSearchHint,
            onSubmitted: (_) {},
            onPage: true,
          ),
        ),
        // 开始搜、清空时整块交替；接着打字时结果直接换，每个字都淡一遍反而看不清。
        slivers: [
          RucSliverSwitcher(
            on: _query.isEmpty,
            slivers: _query.isEmpty ? _hub(context, apps) : _results(context, apps),
          ),
        ],
      ),
    );
  }

  /// 当前身份的培养层次：有的功能只给学生身份，见 [AppFeature.studentOnly]。
  StudyLevel? get _level => ref.watch(accountProvider).value?.current.level;

  /// 图标右上角的数：评教期里还没提交的门数。不在评教期时没有；取
  /// 失败也不标——评教的错误由评教页与「今天」页的评教磁贴报，这里只是提示。
  Map<String, int> get _badges {
    final pending = ref.watch(evaluationReminderProvider).value?.pending.length;
    return {'evaluation': ?pending};
  }

  List<ServiceApp> _allowed(List<ServiceApp> all) => [
        for (final app in all)
          if (app.allowed) app,
      ]..sort((a, b) => b.clicks.compareTo(a.clicks));

  /// 搜索横跨两半：先列名字对得上的应用，再列「在别处」，最后是学校服务——用户
  /// 搜的是名字，不是我们的分层。门户目录尚未回来或出错时，原生应用与「在别处」
  /// 照常可搜。
  List<Widget> _results(
      BuildContext context, AsyncValue<List<ServiceApp>> appsAsync) {
    final l10n = L10n.of(context);
    final mine = appsAsync.showsValue ? _allowed(appsAsync.requireValue) : null;
    final hits = mine == null
        ? const <ServiceApp>[]
        : [
            for (final app in mine)
              if (_hit(app.name, _query) || app.categories.any((c) => _hit(c, _query))) app,
          ];
    final apps = [
      for (final feature in [..._features(), ..._mine()])
        if (_hit(feature.label(l10n), _query)) feature,
    ];
    final elsewhere = [
      for (final entry in _elsewhere(l10n, widget.nav))
        if (entry.matches(_query)) entry,
    ];
    if (mine != null && hits.isEmpty && apps.isEmpty && elsewhere.isEmpty) {
      return [
        SliverToBoxAdapter(child: RucMessage(text: l10n.servicesNoMatch(_query))),
      ];
    }

    // 前面的固定几块：应用、在别处（有就列）、学校服务的条数。
    final head = <Widget>[
      if (apps.isNotEmpty) ...[
        _SectionLabel(text: l10n.servicesApps),
        _FeatureGrid(features: apps, badges: _badges),
      ],
      if (elsewhere.isNotEmpty) ...[
        _SectionLabel(text: l10n.servicesElsewhere),
        for (var i = 0; i < elsewhere.length; i++)
          RucGroupedItem(
            first: i == 0,
            last: i == elsewhere.length - 1,
            child: _ElsewhereRow(entry: elsewhere[i]),
          ),
      ],
      if (hits.isNotEmpty)
        _SectionLabel(text: l10n.servicesSchoolMatchCount(hits.length)),
    ];
    return [
      SliverList.list(children: head),
      if (!appsAsync.showsValue)
        SliverPadding(
          padding: const EdgeInsets.only(bottom: Gap.xxl),
          sliver: SliverToBoxAdapter(
            child: RucAsync(
              value: appsAsync,
              onRetry: () => ref.invalidate(serviceAppsProvider),
              data: (_) => const SizedBox.shrink(),
            ),
          ),
        )
      else
        SliverPadding(
          padding: const EdgeInsets.only(bottom: Gap.xxl),
          sliver: SliverList.builder(
            itemCount: hits.length,
            itemBuilder: (context, i) => RucGroupedItem(
              first: i == 0,
              last: i == hits.length - 1,
              child: ServiceRow(service: hits[i]),
            ),
          ),
        ),
    ];
  }

  /// 「我的」：用户自己做的应用，末尾一枚「新建」。
  List<AppFeature> _mine() => [
        ...ref.watch(appEntriesProvider).mine,
        // 制作中、还没添加的：点了回到制作页接着做。
        for (final draft in ref.watch(buildDraftsProvider).value ?? const <BuildDraft>[])
          AppFeature(
            id: 'draft:${draft.project}',
            group: FeatureGroup.mine,
            icon: draft.icon,
            label: (_) => draft.name,
            open: (context) => BuildScreen.open(context, ref, draft.project),
            pinnable: false,
            unfinished: true,
            menu: (context) => [
              [
                RucMenuItem(
                  icon: Icons.edit_outlined,
                  label: '继续制作',
                  onTap: () => BuildScreen.open(context, ref, draft.project),
                ),
                RucMenuItem(
                  icon: Icons.delete_outline,
                  label: '删除',
                  destructive: true,
                  onTap: () => _deleteDraft(context, draft),
                ),
              ],
            ],
          ),
        AppFeature(
          id: 'newApp',
          group: FeatureGroup.mine,
          icon: Icons.add_rounded,
          label: (_) => '新建',
          open: (context) => BuildScreen.create(context, ref),
          pinnable: false,
        ),
      ];

  /// 删掉一个制作中的应用：先停下它的制作，再删项目（代码、版本、对话）。
  Future<void> _deleteDraft(BuildContext context, BuildDraft draft) async {
    final ok = await showRucConfirm(
      context,
      title: '删除「${draft.name}」',
      body: '做了一半的应用和制作时的对话都会删除，不能恢复。',
      confirm: '删除',
      dismiss: '取消',
      destructive: true,
    );
    if (!ok) return;
    ref.read(buildJobsProvider).forget(draft.project);
    await UserApps.removeDraft(draft.project);
  }

  /// 服务页列的功能：放在底栏上的课表、校园卡不再列一遍。
  List<AppFeature> _features() {
    final bar = ref.watch(shellTabsProvider);
    return [for (final f in ref.watch(appEntriesProvider).featuresFor(_level)) if (!f.offBarOnly || !bar.contains(f.id)) f];
  }

  /// 上半「应用」按组列图标；下半「学校服务」是收藏与全部。
  /// 原生应用不依赖门户目录接口：目录还在加载或失败时，上半照常显示与点击。
  List<Widget> _hub(BuildContext context, AsyncValue<List<ServiceApp>> appsAsync) {
    final l10n = L10n.of(context);
    final mine = appsAsync.showsValue ? _allowed(appsAsync.requireValue) : null;
    final favorites = mine == null
        ? const <ServiceApp>[]
        : [for (final app in mine) if (app.favorite) app];

    void push(Widget page) => Navigator.of(context)
        .push(MaterialPageRoute<void>(builder: (_) => page));

    return [
      SliverPadding(
        padding: const EdgeInsets.only(bottom: Gap.xxl),
        sliver: SliverList.list(children: [
          _SectionLabel(text: featureGroupLabel(l10n, FeatureGroup.mine)),
          _FeatureGrid(features: _mine(), badges: const {}, changes: true),
          for (final group in FeatureGroup.values)
            if (group != FeatureGroup.mine) ...[
            _SectionLabel(text: featureGroupLabel(l10n, group)),
            _FeatureGrid(
                features: [for (final f in _features()) if (f.group == group) f],
                badges: _badges,
                changes: true),
          ],
          // 目录取到了，右边多出「全部」，这一行跟着变高。
          RucSwitcher(
            resize: true,
            child: _SectionLabel(
              key: ValueKey(mine == null),
              text: l10n.servicesSchool,
              trailing: mine == null
                  ? null
                  : RucTextButton(
                      label: l10n.servicesAllCount(mine.length),
                      onPressed: () => push(ServiceListPage(services: mine)),
                    ),
            ),
          ),
          RucAsync(
            value: appsAsync,
            onRetry: () => ref.invalidate(serviceAppsProvider),
            data: (_) => favorites.isEmpty
                ? const SizedBox.shrink()
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (var i = 0; i < favorites.length; i++)
                        RucGroupedItem(
                          first: i == 0,
                          last: i == favorites.length - 1,
                          child: ServiceRow(service: favorites[i]),
                        ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(
                            pageInset + Gap.xs, Gap.l, pageInset + Gap.xs, 0),
                        child: Text(
                          l10n.servicesFavoritesNote,
                          style: context.type.rowMeta.copyWith(color: context.colors.textTertiary),
                          textAlign: TextAlign.center,
                        ),
                      ),
                    ],
                  ),
          ),
        ]),
      ),
    ];
  }
}

/// 分组名，可带一个右侧动作（「全部 303」）。
class _SectionLabel extends StatelessWidget {
  const _SectionLabel({super.key, required this.text, this.trailing});

  final String text;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => Padding(
        padding: EdgeInsets.fromLTRB(
            pageInset + Gap.xs, Gap.xl, pageInset, trailing == null ? Gap.s : 0),
        child: Row(
          children: [
            Expanded(child: Text(text, style: context.type.label)),
            ?trailing,
          ],
        ),
      );
}

/// 一组应用：白底圆角块里四列图标，图标下是名字。
///
/// 不足四个时空出位置，不拉伸：各组的图标列对得齐，一眼扫下去是一张网格。
///
/// 长按一枚：固定到「今天」，成为那里的一块磁贴。没有磁贴的功能长按不出菜单，见
/// [AppFeature.pinnable]。
class _FeatureGrid extends StatelessWidget {
  const _FeatureGrid({required this.features, required this.badges, this.changes = false});

  final List<AppFeature> features;

  /// 按功能 id 标在图标右上角的数，见 [_ServicesPageState._badges]。
  final Map<String, int> badges;

  /// 多一枚、少一枚时新旧两排交替，块的高度跟着过渡。搜索时随打字在变，不用。
  final bool changes;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final icons = _icons(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: pageInset),
      child: Material(
        color: c.surface,
        shape: rucShape(Radii.card),
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: Gap.m),
          child: changes ? RucSwitcher(resize: true, child: icons) : icons,
        ),
      ),
    );
  }

  Widget _icons(BuildContext context) {
    final l10n = L10n.of(context);
    return Wrap(
      key: ValueKey([for (final f in features) f.id].join('\n')),
      runSpacing: Gap.s,
      children: [
        for (final feature in features)
          FractionallySizedBox(
            widthFactor: 0.25,
            child: feature.pinnable
                ? PinMenu(
                    id: feature.id,
                    name: feature.label(l10n),
                    builder: (context, open) => _FeatureIcon(
                      icon: feature.icon,
                      label: feature.label(l10n),
                      badge: badges[feature.id],
                      onTap: () {
                        recordOpen(context, feature.id);
                        feature.open(context);
                      },
                      onLongPress: open,
                    ),
                  )
                : feature.menu != null
                ? RucLongPressMenu(
                    semanticLabel: feature.label(l10n),
                    groups: () => feature.menu!(context),
                    builder: (context, open) => _FeatureIcon(
                      icon: feature.icon,
                      label: feature.label(l10n),
                      unfinished: feature.unfinished,
                      faded: feature.faded,
                      onTap: () {
                        recordOpen(context, feature.id);
                        feature.open(context);
                      },
                      onLongPress: open,
                    ),
                  )
                // 自成一个读屏节点：一组里只有这一枚时，不圈出来就会与整块合并，读屏
                // 点它的中心点到空白处。
                : Semantics(
                    container: true,
                    child: RucMenuBystander(
                      child: _FeatureIcon(
                        icon: feature.icon,
                        label: feature.label(l10n),
                        badge: badges[feature.id],
                        onTap: () {
                          recordOpen(context, feature.id);
                          feature.open(context);
                        },
                      ),
                    ),
                  ),
          ),
      ],
    );
  }
}


class _FeatureIcon extends StatelessWidget {
  const _FeatureIcon({
    required this.icon,
    required this.label,
    required this.onTap,
    this.onLongPress,
    this.badge,
    this.unfinished = false,
    this.faded = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  /// 右上角的数；没有就不标。
  final int? badge;

  /// 还没做完：右下角标一支笔，读屏念「制作中」。
  final bool unfinished;

  /// 停用了：变淡，读屏念「已停用」。
  final bool faded;

  /// 弹出固定菜单；不能固定的没有。
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return RucPressScale(
      scale: 0.94,
      child: InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        customBorder: rucShape(Radii.control),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: Gap.s),
          child: Opacity(
            opacity: faded ? 0.4 : 1,
            child: Column(
            children: [
              Stack(
                clipBehavior: Clip.none,
                children: [
                  Ink(
                    width: 48,
                    height: 48,
                    decoration: BoxDecoration(
                        color: c.surfaceMuted, shape: BoxShape.circle),
                    child: Icon(icon, size: 22, color: c.textPrimary),
                  ),
                // 骑在圆的右上沿：左边从圆心往右 12，上边比圆高出 4。
                Positioned(
                  left: 36,
                  top: -4,
                  child: RucSwitcher(
                    fast: true,
                    scale: true,
                    alignment: Alignment.centerLeft,
                    child: switch (badge) {
                      null => const SizedBox.shrink(),
                      final count => Container(
                          constraints:
                              const BoxConstraints(minWidth: 18, minHeight: 18),
                          padding: const EdgeInsets.symmetric(horizontal: 5),
                          alignment: Alignment.center,
                          decoration: ShapeDecoration(
                              color: c.brand, shape: const StadiumBorder()),
                          // 字用页面底色而不是白：深色主题下 brand 提亮成了粉色，压白字
                          // 读不清。
                          child: RucNumberText('$count',
                              style: context.type.figureS.copyWith(
                                  fontSize: 11, height: 1, color: c.surface)),
                        ),
                    },
                  ),
                ),
                // 骑在圆的右下沿，与右上角的数同一个位置关系。
                if (unfinished)
                  Positioned(
                    left: 32,
                    top: 30,
                    child: Container(
                      width: 20,
                      height: 20,
                      decoration: BoxDecoration(
                        color: c.surface,
                        shape: BoxShape.circle,
                        border: Border.all(color: c.border),
                      ),
                      child: Icon(Icons.edit_rounded, size: 11, color: c.textSecondary),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: Gap.s - 1),
            Text(label,
                semanticsLabel: unfinished
                    ? '$label，制作中'
                    : faded
                    ? '$label，已停用'
                    : null,
                style: context.type.rowMeta.copyWith(color: c.textPrimary),
                maxLines: 1,
                overflow: TextOverflow.ellipsis),
            ],
          ),
          ),
        ),
      ),
    );
  }
}

/// 搜索不分大小写：Remi、VPN、IT 这些名字，多半有人打小写。
bool _hit(String text, String query) => text.toLowerCase().contains(query.toLowerCase());

/// 「在别处」的一项：不占图标，但有人会搜的东西。说明写它平时在哪，点了直接打开。
class _Elsewhere {
  const _Elsewhere({
    required this.icon,
    required this.name,
    required this.where,
    this.alias,
    required this.open,
  });

  final IconData icon;
  final String name;

  /// 平时从哪里进，如「设置 › 提醒」。
  final String where;

  /// 不显示、只用来搜的别名：校园码也常被叫作付款码。
  final String? alias;

  /// 打开它。[origin] 是这一行在屏幕上的位置，助手从这里展开。
  final void Function(BuildContext context, Rect origin) open;

  bool matches(String query) =>
      _hit(name, query) || _hit(where, query) || (alias != null && _hit(alias!, query));
}

List<_Elsewhere> _elsewhere(L10n l10n, TodayNav nav) {
  void reminders(BuildContext context, [ReminderKind? focus]) => Navigator.of(context)
      .push(MaterialPageRoute<void>(builder: (_) => RemindersPage(focus: focus)));
  return [
    _Elsewhere(
      icon: Icons.notifications_none_rounded,
      name: l10n.servicesExamReminders,
      where: l10n.servicesWhereExamReminders,
      open: (context, _) => reminders(context, ReminderKind.exams),
    ),
    _Elsewhere(
      icon: Icons.notifications_none_rounded,
      name: l10n.servicesReminderSettings,
      where: l10n.servicesWhereReminders,
      open: (context, _) => reminders(context),
    ),
    _Elsewhere(
      icon: Icons.event_rounded,
      name: l10n.calendarSettingsTitle,
      where: l10n.servicesWhereCalendar,
      open: (context, _) => Navigator.of(context).push(
          MaterialPageRoute<void>(builder: (_) => const CalendarSyncPage())),
    ),
    _Elsewhere(
      icon: Icons.auto_awesome_rounded,
      name: l10n.assistantTitle,
      where: l10n.servicesWhereAssistant,
      open: (context, _) => nav.openAssistant?.call(),
    ),
    _Elsewhere(
      icon: Icons.qr_code_2_rounded,
      name: l10n.cardPayCode,
      where: l10n.servicesWhereCard,
      alias: l10n.servicesPayCodeAlias,
      open: (context, _) => PayCodePage.open(context),
    ),
  ];
}

class _ElsewhereRow extends StatelessWidget {
  const _ElsewhereRow({required this.entry});

  final _Elsewhere entry;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return InkWell(
      onTap: () {
        final box = context.findRenderObject()! as RenderBox;
        entry.open(context, box.localToGlobal(Offset.zero) & box.size);
      },
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: Gap.l, vertical: Gap.s),
        child: Row(
          children: [
            Container(
              width: 36,
              height: 36,
              decoration:
                  BoxDecoration(color: c.surfaceMuted, shape: BoxShape.circle),
              child: Icon(entry.icon, size: 18, color: c.textPrimary),
            ),
            const SizedBox(width: Gap.m),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(entry.name, style: context.type.rowTitle),
                  const SizedBox(height: 2),
                  Text(entry.where, style: context.type.rowMeta),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
