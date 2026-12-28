import 'package:flutter/material.dart';

import '../../design/components.dart';
import '../../design/menu.dart';
import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../systems/portal/service_app.dart';
import '../../systems/repair/repair.dart';
import '../repair/repair_form_page.dart';
import '../today/tiles/tile_specs.dart';
import '../browser/browser.dart';
import 'capabilities.dart';
import 'pin_menu.dart';

/// 「全部」：门户完整的服务清单，顶上一排分类筛选。
///
/// 这是兜底的一层，不是第一入口。原生做好的功能在服务页上半；这里保留门户原样的
/// 三百多项，直接打开它自己的网页——我们还没做到的东西都能从这里找到。
///
/// **不建分类树。**学校自己的三十八个分类里，本人可办的三百多项中「其他事项」
/// 一类就占了近半，照搬只会得到一个装不下东西的抽屉。「全部」按全校点击量排序；
/// 筛选用的是我们手挑的几个分类（[capabilities]），每类只列名单上的几项，长尾靠
/// 服务页的搜索。
class ServiceListPage extends StatefulWidget {
  const ServiceListPage({super.key, required this.services});

  /// 已经筛过 `allowed` 并排好序的清单。
  final List<ServiceApp> services;

  @override
  State<ServiceListPage> createState() => _ServiceListPageState();
}

class _ServiceListPageState extends State<ServiceListPage> {
  /// 选中的分类；为空是「全部」。
  Capability? _filter;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final shown = _filter?.entriesIn(widget.services) ?? widget.services;
    return Scaffold(
      body: RucMenuFocus(
        child: RucPage(
          title: l10n.servicesSchool,
          slivers: [
            SliverToBoxAdapter(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.fromLTRB(pageInset, 0, pageInset, Gap.m),
                child: Row(
                  children: [
                    for (final capability in [null, ...capabilities]) ...[
                      if (capability != null) const SizedBox(width: Gap.s),
                      RucChip(
                        label: capability?.label(l10n) ?? l10n.capabilityAll,
                        selected: capability == _filter,
                        onPressed: () => setState(() => _filter = capability),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            SliverPadding(
              padding: const EdgeInsets.only(bottom: Gap.xxl),
              sliver: RucSliverSwitcher(
                on: _filter ?? #all,
                slivers: [
                  SliverList.builder(
                    itemCount: shown.length,
                    itemBuilder: (context, index) => RucGroupedItem(
                      first: index == 0,
                      last: index == shown.length - 1,
                      child: ServiceRow(service: shown[index]),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 学校服务清单里的一行。搜索结果、常用与「全部」共用。
///
/// 长按：固定到「今天」，成为那里的一块快捷方式。
class ServiceRow extends StatelessWidget {
  const ServiceRow({super.key, required this.service});

  final ServiceApp service;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return PinMenu(
      id: serviceTileId(service.id),
      name: service.name,
      builder: (context, open) => InkWell(
        // 三张报修表做成了原生的，学校服务清单里的那几项（含「生活」里的「网络问题
        // 咨询与报修」）点了进原生的表单页。
        onTap: () => switch (RepairKind.ofUrl(service.url)) {
          final kind? => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => RepairFormPage(kind: kind))),
          null => openInApp(context, service.url, service.name),
        },
        onLongPress: open,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: Gap.l, vertical: Gap.s),
          child: Row(
            children: [
              ClipRSuperellipse(
                borderRadius: BorderRadius.circular(Radii.inner),
                child: RucNetworkImage(
                  service.icon,
                  width: 30,
                  height: 30,
                  // 图标取不到不影响用，留一个同尺寸的空位保持左边缘整齐。
                  errorBuilder: (_, _, _) => SizedBox(
                    width: 30,
                    height: 30,
                    child: DecoratedBox(
                        decoration: BoxDecoration(color: c.surfaceMuted)),
                  ),
                ),
              ),
              const SizedBox(width: Gap.m),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(service.name,
                        style: context.type.rowTitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis),
                    if (service.categories.isNotEmpty ||
                        service.mode.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        [
                          ...service.categories,
                          if (service.mode.isNotEmpty) service.mode,
                        ].join('  '),
                        style: context.type.rowMeta,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ],
                ),
              ),
              // 学校服务点了是打开网页，与「应用」点了进原生页区分开。
              const SizedBox(width: Gap.s),
              Icon(Icons.north_east_rounded, size: 16, color: c.textTertiary),
            ],
          ),
        ),
      ),
    );
  }
}
