/// 回答里的地点（`pl_`）：单独一条时是一张地点卡（填了高德 Key 时上面一张小地图），
/// 几条时排成列表，每行点了在地图里打开。
library;

import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../agent/places/amap.dart';
import '../../agent/views.dart';
import '../../design/components.dart';
import '../../design/motion_kit.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/places.dart';

/// 小地图的高度。
const _mapHeight = 160.0;

class PlaceView extends ConsumerWidget {
  const PlaceView({super.key, required this.item});

  final PlaceItem item;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final t = context.type;
    final l10n = L10n.of(context);
    final key = ref.watch(amapKeyProvider).value;
    final meta = [?item.distance, placeMeta(item)].where((s) => s.isNotEmpty).join('，');
    return Container(
      decoration: ShapeDecoration(color: c.surface, shape: rucShape(Radii.card)),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (key != null) _MiniMap(item: item, apiKey: key),
          Padding(
            padding: const EdgeInsets.fromLTRB(Gap.l, Gap.m, Gap.l, Gap.m),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(item.name, style: t.rowTitle),
                if (meta.isNotEmpty) Text(meta, style: t.rowMeta),
                if (item.openToday case final String hours)
                  Text(l10n.assistantPlaceOpenToday(hours), style: t.rowMeta),
                const SizedBox(height: Gap.m),
                Row(
                  children: [
                    Expanded(
                      child: RucButton(
                        label: l10n.assistantPlaceOpenMap,
                        icon: Icons.directions_walk_rounded,
                        muted: true,
                        onPressed: () => openPlaceInMap(context, item),
                      ),
                    ),
                    if (item.tel case final String tel) ...[
                      const SizedBox(width: Gap.s),
                      Expanded(
                        child: RucButton(
                          label: l10n.assistantPlaceCall,
                          icon: Icons.call_outlined,
                          muted: true,
                          onPressed: () => launchUrl(Uri(scheme: 'tel', path: tel)),
                        ),
                      ),
                    ],
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 列表里的一行：名字、附注，右边一个地图钮。整行点了在地图里打开。
class PlaceRow extends StatelessWidget {
  const PlaceRow({super.key, required this.item});

  final PlaceItem item;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    final l10n = L10n.of(context);
    final meta = placeMeta(item);
    return Semantics(
      button: true,
      hint: l10n.assistantPlaceOpenMap,
      child: InkWell(
        onTap: () => openPlaceInMap(context, item),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(Gap.xl, Gap.xs + 2, Gap.l, Gap.xs + 2),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(item.name, style: t.rowTitle),
                    if (meta.isNotEmpty) Text(meta, style: t.rowMeta, maxLines: 2, overflow: TextOverflow.ellipsis),
                  ],
                ),
              ),
              const SizedBox(width: Gap.m),
              if (item.distance case final String d)
                Text(d, style: t.rowMeta)
              else
                Icon(Icons.directions_outlined, size: 20, color: c.textTertiary),
            ],
          ),
        ),
      ),
    );
  }
}

/// 卡片与列表里名字下面那一行：分类与附注。
String placeMeta(PlaceItem item) =>
    [item.kind, item.detail].whereType<String>().where((s) => s.isNotEmpty).join('，');

/// 以地点为中心的一张高德静态地图，正中画一个标记。取不到图（Key 失效、没网）就不显示。
class _MiniMap extends StatelessWidget {
  const _MiniMap({required this.item, required this.apiKey});

  final PlaceItem item;
  final String apiKey;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return LayoutBuilder(builder: (context, box) {
      // 高德静态地图最宽 1024，两倍图时逻辑宽最多 512。
      final width = box.maxWidth.clamp(100.0, 512.0).round();
      final url = amapStaticMap(apiKey, item.location, width: width, height: _mapHeight.round());
      return Image.network(
        url.toString(),
        height: _mapHeight,
        fit: BoxFit.cover,
        gaplessPlayback: true,
        frameBuilder: (context, child, frame, sync) => SizedBox(
          height: _mapHeight,
          child: Stack(
            fit: StackFit.expand,
            children: [
              RucSwitcher(child: frame == null ? ColoredBox(key: const ValueKey(0), color: c.surfaceMuted) : dimInDark(context, child)),
              if (frame != null)
                // 针尖落在正中：图标底部对准地图中心。
                Align(
                  alignment: Alignment.center,
                  child: Transform.translate(
                    offset: const Offset(0, -14),
                    child: Icon(Icons.location_on, size: 32, color: c.brand, shadows: const [Shadow(blurRadius: 4, color: Color(0x40000000))]),
                  ),
                ),
            ],
          ),
        ),
        errorBuilder: (_, _, _) => const SizedBox.shrink(),
      );
    });
  }
}

/// 高德静态图只有浅色一种，深色模式下压暗一些，免得在深色卡片上刺眼。
Widget dimInDark(BuildContext context, Widget map) => Theme.of(context).brightness == Brightness.dark
    ? ColorFiltered(colorFilter: const ColorFilter.mode(Color(0x33000000), BlendMode.srcATop), child: map)
    : map;

/// 在高德里看去那儿的路线：安卓上先直接拉起高德 App 的路线页，没装再开高德的网页。
Future<void> openPlaceInMap(BuildContext context, PlaceItem item) async {
  if (Platform.isAndroid) {
    try {
      if (await launchUrl(amapAppRoute(item.location, item.name), mode: LaunchMode.externalApplication)) return;
    } on Object {
      // 没装高德：往下开网页。
    }
  }
  await launchUrl(amapRoute(item.location, item.name), mode: LaunchMode.externalApplication);
}
