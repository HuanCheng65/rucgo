import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../../design/menu.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/identity.dart';
import '../../state/portal.dart';
import '../../systems/portal/identity.dart';
import '../../systems/portal/service_app.dart';
import '../async_view.dart';
import 'capabilities.dart';
import 'capability_page.dart';
import 'features.dart';
import 'pin_menu.dart';
import 'service_list_page.dart';

/// 「服务」页。上下两半，性质不同的东西分开放：
///
/// - **应用**：本应用自己做成原生的功能，每项一枚图标，按领域分组，点了直接进。
///   清单在 [features]，新做好一个功能在那里加一行，这里自动多一枚。
/// - **学校服务**：门户里的网页服务。分类标签（课程、预约、办事……）、用户自己
///   收藏的常用、全部清单。行尾的 ↗ 说明点了是打开网页。
///
/// 上一版一级是五个「能力」，混了原生页与网页链接清单两种东西：点开之前不知道会
/// 进哪种，新做的原生功能也没有自己的位置。搜索两半一起搜，应用排在前面。
class ServicesPage extends ConsumerStatefulWidget {
  const ServicesPage({super.key, this.controller});

  /// 外壳给的滚动控制器：再点一次当前标签时由它滚回顶部。
  final ScrollController? controller;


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
        slivers: apps.showsValue
            ? _body(context, apps.requireValue)
            : [
                SliverToBoxAdapter(
                  child: RucAsync(
                    value: apps,
                    onRetry: () => ref.invalidate(serviceAppsProvider),
                    data: (_) => const SizedBox.shrink(),
                  ),
                ),
              ],
      ),
    );
  }

  /// 当前身份的培养层次：有的功能只给本科身份，见 [AppFeature.undergraduateOnly]。
  StudyLevel? get _level => ref.watch(accountProvider).value?.current.level;

  List<Widget> _body(BuildContext context, List<ServiceApp> all) {
    // 办不了的不显示。带着它们只会让人白点一次再看到「无权限访问」。
    final mine = [for (final app in all) if (app.allowed) app]
      ..sort((a, b) => b.clicks.compareTo(a.clicks));

    return _query.isEmpty
        ? _hub(context, all, mine)
        : _results(context, all, mine);
  }

  /// 搜索横跨两半：先列名字对得上的应用，再列学校服务——用户搜的是名字，不是
  /// 我们的分层。
  List<Widget> _results(
      BuildContext context, List<ServiceApp> all, List<ServiceApp> mine) {
    final l10n = L10n.of(context);
    final hits = [
      for (final app in mine)
        if (app.name.contains(_query) ||
            app.categories.any((c) => c.contains(_query)))
          app,
    ];
    final apps = [
      for (final feature in featuresFor(_level))
        if (feature.label(l10n).contains(_query)) feature,
    ];
    if (hits.isEmpty && apps.isEmpty) {
      return [
        SliverToBoxAdapter(child: RucMessage(text: l10n.servicesNoMatch(_query))),
      ];
    }

    // 前面的固定几块：应用（有就列）、学校服务的条数。
    final head = <Widget>[
      if (apps.isNotEmpty) ...[
        _SectionLabel(text: l10n.servicesApps),
        _FeatureGrid(features: apps),
      ],
      if (hits.isNotEmpty)
        _SectionLabel(text: l10n.servicesSchoolMatchCount(hits.length)),
    ];
    return [
      SliverList.list(children: head),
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

  /// 上半「应用」按组列图标；下半「学校服务」是分类标签、收藏与全部。
  List<Widget> _hub(
      BuildContext context, List<ServiceApp> all, List<ServiceApp> mine) {
    final l10n = L10n.of(context);
    final favorites = [for (final app in mine) if (app.favorite) app];

    void push(Widget page) => Navigator.of(context)
        .push(MaterialPageRoute<void>(builder: (_) => page));

    return [
      SliverPadding(
        padding: const EdgeInsets.only(bottom: Gap.xxl),
        sliver: SliverList.list(children: [
          for (final group in FeatureGroup.values) ...[
            _SectionLabel(text: featureGroupLabel(l10n, group)),
            _FeatureGrid(
                features: [for (final f in featuresFor(_level)) if (f.group == group) f]),
          ],
          _SectionLabel(
            text: l10n.servicesSchool,
            trailing: RucTextButton(
              label: l10n.servicesAllCount(mine.length),
              onPressed: () => push(ServiceListPage(services: mine)),
            ),
          ),
          // 门户条目按我们手挑的分类分组，点开是一张网页清单。
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: pageInset),
            child: Wrap(
              spacing: Gap.s,
              runSpacing: Gap.s,
              children: [
                for (final capability in capabilities)
                  RucChip(
                    label: capability.label(l10n),
                    selected: false,
                    onPressed: () => push(
                        CapabilityPage(capability: capability, services: all)),
                  ),
              ],
            ),
          ),
          // 收藏是用户自己在门户上挑的，比任何我们猜的排序都准。没收藏过就不显示
          // 这一节——拿全校点击量凑一个「常用」，那不是他的常用。
          if (favorites.isNotEmpty) ...[
            _SectionLabel(text: l10n.servicesFrequent),
            for (var i = 0; i < favorites.length; i++)
              RucGroupedItem(
                first: i == 0,
                last: i == favorites.length - 1,
                child: ServiceRow(service: favorites[i]),
              ),
          ],
        ]),
      ),
    ];
  }
}

/// 分组名，可带一个右侧动作（「全部 303」）。
class _SectionLabel extends StatelessWidget {
  const _SectionLabel({required this.text, this.trailing});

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
/// 长按一枚：固定到「今天」，成为那里的一块磁贴。
class _FeatureGrid extends StatelessWidget {
  const _FeatureGrid({required this.features});

  final List<AppFeature> features;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final l10n = L10n.of(context);
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: pageInset),
      padding: const EdgeInsets.symmetric(vertical: Gap.m),
      decoration: ShapeDecoration(color: c.surface, shape: rucShape(Radii.card)),
      child: Wrap(
        runSpacing: Gap.s,
        children: [
          for (final feature in features)
            FractionallySizedBox(
              widthFactor: 0.25,
              child: PinMenu(
                id: feature.id,
                name: feature.label(l10n),
                builder: (context, open) => _FeatureIcon(
                  icon: feature.icon,
                  label: feature.label(l10n),
                  onTap: () => feature.open(context),
                  onLongPress: open,
                ),
              ),
            ),
        ],
      ),
    );
  }
}


class _FeatureIcon extends StatelessWidget {
  const _FeatureIcon({
    required this.icon,
    required this.label,
    required this.onTap,
    required this.onLongPress,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  final VoidCallback onLongPress;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return InkWell(
      onTap: onTap,
      onLongPress: onLongPress,
      customBorder: rucShape(Radii.control),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: Gap.s),
        child: Column(
          children: [
            Container(
              width: 48,
              height: 48,
              decoration:
                  BoxDecoration(color: c.surfaceMuted, shape: BoxShape.circle),
              child: Icon(icon, size: 22, color: c.textPrimary),
            ),
            const SizedBox(height: Gap.s - 1),
            Text(label,
                style: context.type.rowMeta.copyWith(color: c.textPrimary),
                maxLines: 1,
                overflow: TextOverflow.ellipsis),
          ],
        ),
      ),
    );
  }
}
