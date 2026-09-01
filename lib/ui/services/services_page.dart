import 'package:flutter/material.dart';

import '../../auth/topology.dart';
import '../../design/components.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../systems/loadable.dart';
import '../../systems/portal/service_app.dart';
import '../app_context.dart';
import '../booking/booking_page.dart';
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
            padding:
                const EdgeInsets.fromLTRB(Gap.l + Gap.xs, Gap.m, Gap.l, Gap.m),
            child: Text(l10n.tabServices, style: context.type.pageTitle),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(Gap.l, 0, Gap.l, Gap.s),
            child: RucSearchField(
              controller: _keyword,
              hint: l10n.servicesSearchHint,
              onSubmitted: (_) {},
            ),
          ),
          Expanded(
            child: switch (_state) {
              Loading() => RucMessage.loading(),
              NeedsLogin(system: final system) => RucMessage(
                  text: l10n.stateNeedsLogin(system.provider.label(l10n)),
                  actionLabel: l10n.actionLogin,
                  onAction: () => _signIn(system),
                ),
              Failed(error: final error) => RucMessage(
                  text: l10n.stateFailed,
                  detail: '$error',
                  actionLabel: l10n.actionRetry,
                  onAction: _load,
                ),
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
            padding: const EdgeInsets.fromLTRB(Gap.l, Gap.s, Gap.l, Gap.s),
            child: Text(l10n.servicesMatchCount(hits.length),
                style: context.type.rowMeta),
          );
        }
        return ServiceRow(app: widget.app, service: hits[index - 1]);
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

  Widget _hub(
      BuildContext context, List<ServiceApp> all, List<ServiceApp> mine) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final favorites = [for (final app in mine) if (app.favorite) app];

    return ListView(
      padding: const EdgeInsets.only(bottom: Gap.xxl),
      children: [
        for (final capability in capabilities)
          _EntryRow(
            icon: capability.icon,
            label: capability.label(l10n),
            hint: capability.hint(l10n),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => _pageFor(capability, all),
              ),
            ),
          ),
        const SizedBox(height: Gap.s),
        Divider(color: c.border, height: 0.5, thickness: 0.5),
        _EntryRow(
          icon: Icons.grid_view_outlined,
          label: l10n.servicesAllEntry,
          hint: l10n.servicesAllHint(mine.length),
          onTap: () => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => ServiceListPage(app: widget.app, services: mine),
            ),
          ),
        ),

        // 收藏是用户自己在门户上挑的，比任何我们猜的排序都准。没收藏过就不显示
        // 这一节——拿全校点击量凑一个「常用」，那不是他的常用。
        if (favorites.isNotEmpty) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(Gap.l, Gap.l, Gap.l, Gap.s),
            child: Text(l10n.servicesFrequent, style: context.type.rowMeta),
          ),
          for (final app in favorites)
            ServiceRow(app: widget.app, service: app),
        ],

        Padding(
          padding: const EdgeInsets.only(top: Gap.xl),
          child: Center(
            child: RucTextButton(
              label: l10n.actionSessionDebug,
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => SessionPage(
                      store: widget.app.store, manager: widget.app.sessions),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// hub 上的一个入口：图标、名字、一行说明。
class _EntryRow extends StatelessWidget {
  const _EntryRow({
    required this.icon,
    required this.label,
    required this.hint,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final String hint;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: Gap.l, vertical: Gap.m),
        child: Row(
          children: [
            SizedBox(
              width: 34,
              height: 34,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: c.brandMuted,
                  borderRadius: BorderRadius.circular(9),
                ),
                child: Icon(icon, size: 19, color: c.brandOnMuted),
              ),
            ),
            const SizedBox(width: Gap.m),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(label, style: context.type.rowTitle),
                  const SizedBox(height: 2),
                  Text(hint,
                      style: context.type.rowMeta,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis),
                ],
              ),
            ),
            Icon(Icons.chevron_right, size: 18, color: c.textTertiary),
          ],
        ),
      ),
    );
  }
}
