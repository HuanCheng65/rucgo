import 'package:flutter/material.dart';

import '../../auth/topology.dart';
import '../../design/components.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../systems/loadable.dart';
import '../../systems/portal/service_app.dart';
import '../app_context.dart';
import '../booking/booking_page.dart';
import '../failure.dart';
import '../session_page.dart';
import '../web_page.dart';
import 'capabilities.dart';
import 'capability_page.dart';
import 'service_list_page.dart';

/// 「服务」页。
///
/// 三层：**搜索**、**按能力分的入口**、**兜底的「全部服务」**。
///
/// 不把三百多项平铺在这一层——那是上一版的错误，结果是个杂物抽屉。能力入口是
/// 第一顺位，它们的终点会逐步从网页换成原生界面；「全部服务」保留门户原样的
/// 完整清单，我们还没做到的东西从那里找。
class ServicesPage extends StatefulWidget {
  const ServicesPage({super.key, required this.app});

  final AppContext app;

  @override
  State<ServicesPage> createState() => _ServicesPageState();
}

class _ServicesPageState extends State<ServicesPage> {
  Loadable<List<ServiceApp>> _state = const Loading();
  final _keyword = TextEditingController();
  String _query = '';

  @override
  void initState() {
    super.initState();
    _keyword.addListener(() => setState(() => _query = _keyword.text.trim()));
    _load();
  }

  @override
  void dispose() {
    _keyword.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() => _state = const Loading());
    final next = await loadInto(widget.app.portal.serviceApps);
    if (mounted) setState(() => _state = next);
  }

  Future<void> _signIn(RemoteSystem system) async {
    if (await presentLogin(context, widget.app, system) && mounted) {
      await _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    return SafeArea(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(
                pageInset + Gap.xs, Gap.xl, pageInset, Gap.l),
            child: Text(l10n.tabServices, style: context.type.pageTitle),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(pageInset, 0, pageInset, Gap.m),
            child: RucSearchField(
              controller: _keyword,
              hint: l10n.servicesSearchHint,
              onSubmitted: (_) {},
              onPage: true,
            ),
          ),
          Expanded(
            child: switch (_state) {
              Loading() => RucMessage.loading(),
              NeedsLogin(system: final system) => RucNeedsLogin(system: system, onSignIn: () => _signIn(system)),
              Failed(error: final error) => RucFailure(error: error, onRetry: _load),
              Ready(value: final all) => _body(context, all),
            },
          ),
        ],
      ),
    );
  }

  Widget _body(BuildContext context, List<ServiceApp> all) {
    // 办不了的不显示。带着它们只会让人白点一次再看到「无权限访问」。
    final mine = [for (final app in all) if (app.allowed) app]
      ..sort((a, b) => b.clicks.compareTo(a.clicks));

    return _query.isEmpty
        ? _hub(context, all, mine)
        : _results(context, all, mine);
  }

  /// 搜索横跨全部条目，不受能力划分限制——用户搜的是名字，不是我们的分层。
  Widget _results(
      BuildContext context, List<ServiceApp> all, List<ServiceApp> mine) {
    final l10n = L10n.of(context);
    final hits = [
      for (final app in mine)
        if (app.name.contains(_query) ||
            app.categories.any((c) => c.contains(_query)))
          app,
    ];
    if (hits.isEmpty) return RucMessage(text: l10n.servicesNoMatch(_query));

    return ListView.builder(
      padding: const EdgeInsets.only(bottom: Gap.xxl),
      itemCount: hits.length + 1,
      itemBuilder: (context, index) {
        if (index == 0) {
          return Padding(
            padding: const EdgeInsets.fromLTRB(
                pageInset + Gap.xs, Gap.xs, pageInset, Gap.s),
            child: Text(l10n.servicesMatchCount(hits.length),
                style: context.type.label),
          );
        }
        return RucGroupedItem(
          first: index == 1,
          last: index == hits.length,
          child: ServiceRow(app: widget.app, service: hits[index - 1]),
        );
      },
    );
  }

  /// 一个能力点进去是原生界面还是一张门户条目清单。
  ///
  /// 这就是「按能力划分」那条线的落点：数据打通一个，这里换一个，服务页本身不用
  /// 动。没打通的仍走 [CapabilityPage]，它列的是手挑的门户条目。
  Widget _pageFor(Capability capability, List<ServiceApp> all) =>
      switch (capability.id) {
        CapabilityId.booking => BookingPage(
            app: widget.app, capability: capability, services: all),
        _ => CapabilityPage(
            app: widget.app, capability: capability, services: all),
      };

  /// 能力入口两列排开，「全部服务」是最后一块；下面是用户自己收藏的服务。
  ///
  /// 入口只写名字，不配一行灰色说明：「预约」「财务」说的已经够清楚，说明文字只
  /// 是把同一件事再念一遍。
  Widget _hub(
      BuildContext context, List<ServiceApp> all, List<ServiceApp> mine) {
    final l10n = L10n.of(context);
    final t = context.type;
    final favorites = [for (final app in mine) if (app.favorite) app];

    void push(Widget page) => Navigator.of(context)
        .push(MaterialPageRoute<void>(builder: (_) => page));

    return ListView(
      padding: const EdgeInsets.only(bottom: Gap.xxl),
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: pageInset),
          child: GridView.count(
            crossAxisCount: 2,
            mainAxisSpacing: Gap.m - 2,
            crossAxisSpacing: Gap.m - 2,
            childAspectRatio: 1.5,
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            children: [
              for (final capability in capabilities)
                _EntryTile(
                  icon: Icon(capability.icon, size: 22),
                  label: capability.label(l10n),
                  onTap: () => push(_pageFor(capability, all)),
                ),
              // 「全部服务」用数字代替图标：可办多少项，正是点进去之前想知道的。
              _EntryTile(
                icon: Text('${mine.length}',
                    style: t.figureS.copyWith(fontSize: 14)),
                label: l10n.servicesAllEntry,
                onTap: () =>
                    push(ServiceListPage(app: widget.app, services: mine)),
              ),
            ],
          ),
        ),
        // 收藏是用户自己在门户上挑的，比任何我们猜的排序都准。没收藏过就不显示
        // 这一节——拿全校点击量凑一个「常用」，那不是他的常用。
        if (favorites.isNotEmpty) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(
                pageInset + Gap.xs, Gap.xl, pageInset, Gap.s),
            child: Text(l10n.servicesFrequent, style: t.label),
          ),
          for (var i = 0; i < favorites.length; i++)
            RucGroupedItem(
              first: i == 0,
              last: i == favorites.length - 1,
              child: ServiceRow(app: widget.app, service: favorites[i]),
            ),
        ],
        Padding(
          padding: const EdgeInsets.only(top: Gap.xl),
          child: Center(
            child: RucTextButton(
              label: l10n.actionSessionDebug,
              onPressed: () => push(SessionPage(
                  store: widget.app.store, manager: widget.app.sessions)),
            ),
          ),
        ),
      ],
    );
  }
}

/// 服务页的一块入口：左上一个圆形图标，左下名字。
class _EntryTile extends StatelessWidget {
  const _EntryTile({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  /// 圆里放的东西。多数是图标，「全部服务」放的是数字。
  final Widget icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Material(
      color: c.surface,
      borderRadius: BorderRadius.circular(Radii.card),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(Gap.l + 2),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Container(
                width: 44,
                height: 44,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: c.surfaceMuted,
                  shape: BoxShape.circle,
                ),
                child: IconTheme.merge(
                  data: IconThemeData(color: c.textPrimary),
                  child: icon,
                ),
              ),
              Text(label,
                  style: context.type.button,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis),
            ],
          ),
        ),
      ),
    );
  }
}
