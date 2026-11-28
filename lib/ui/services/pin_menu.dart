import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/today_tiles.dart';
import '../today/tiles/tile_specs.dart';

/// 长按服务页上一项弹出的菜单，挂在 [at] 底下：固定到「今天」，成为那里的一块
/// 磁贴。原生功能与学校服务共用。已经在「今天」页上的（包括叠在别的磁贴里的）
/// 不能再固定。
Future<void> showPinMenu(
  BuildContext context,
  WidgetRef ref, {
  required String id,
  required String name,
  required Rect at,
}) async {
  final l10n = L10n.of(context);
  final placed = ref.read(todayTilesProvider).any((s) => s.members.contains(id));
  final overlay = Overlay.of(context).context.findRenderObject()! as RenderBox;
  final pin = await showMenu<bool>(
    context: context,
    color: context.colors.surface,
    position: RelativeRect.fromRect(at, Offset.zero & overlay.size),
    items: [
      PopupMenuItem(
        value: true,
        enabled: !placed,
        child: Text(placed ? l10n.tilePinned : l10n.tilePin),
      ),
    ],
  );
  if (pin != true || !context.mounted) return;
  final (w, h) = tileSpec(id).size;
  await ref.read(todayTilesProvider.notifier).add(id, w: w, h: h);
  if (!context.mounted) return;
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(l10n.tilePinDone(name))));
}
