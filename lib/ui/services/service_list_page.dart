import 'package:flutter/material.dart';

import '../../design/components.dart';
import '../../design/menu.dart';
import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../systems/portal/service_app.dart';
import '../today/tiles/tile_specs.dart';
import '../browser/browser.dart';
import 'pin_menu.dart';

/// 「全部服务」：门户完整的服务清单。
///
/// 这是兜底的一层，不是第一入口。上一层按能力组织、终点逐步换成原生界面；这里
/// 保留门户原样的三百多项，直接打开它自己的网页——我们还没做到的东西都能从这里
/// 找到。
///
/// **不建分类树。**学校自己的三十八个分类里，本人可办的三百多项中「其他事项」
/// 一类就占了近半，照搬只会得到一个装不下东西的抽屉。这里按全校点击量排序，
/// 找具体某一项靠上一层的搜索。
class ServiceListPage extends StatelessWidget {
  const ServiceListPage({super.key, required this.services});


  /// 已经筛过 `allowed` 并排好序的清单。
  final List<ServiceApp> services;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    return Scaffold(
      body: RucMenuFocus(
        child: RucPage(
          title: l10n.servicesAllEntry,
          slivers: [
            SliverPadding(
              padding: const EdgeInsets.only(bottom: Gap.xxl),
              sliver: SliverList.builder(
                itemCount: services.length,
                itemBuilder: (context, index) => RucGroupedItem(
                  first: index == 0,
                  last: index == services.length - 1,
                  child: ServiceRow(service: services[index]),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 学校服务清单里的一行。分类页、搜索结果、常用与「全部服务」共用。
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
        onTap: () => openInApp(context, service.url, service.name),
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
