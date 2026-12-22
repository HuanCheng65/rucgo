import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../entries.dart';
import '../../design/menu.dart';
import '../../design/motion_kit.dart';
import '../../l10n/l10n.dart';
import '../../state/today_tiles.dart';

/// 长按服务页上一项弹出的菜单：固定到「今天」，成为那里的一块磁贴。原生功能与
/// 学校服务共用。已经在「今天」页上的（包括叠在别的磁贴里的）不能再固定。
///
/// [builder] 画这一项，长按时调交过来的 `open`。要放在页面的 [RucMenuFocus] 底下。
class PinMenu extends ConsumerWidget {
  const PinMenu({
    super.key,
    required this.id,
    required this.name,
    required this.builder,
  });

  final String id;
  final String name;
  final Widget Function(BuildContext context, VoidCallback open) builder;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    return RucLongPressMenu(
      semanticLabel: name,
      groups: () {
        final placed = ref.read(todayTilesProvider).any((s) => s.members.contains(id));
        return [
          [
            RucMenuItem(
              icon: placed ? Icons.check_rounded : Icons.push_pin_outlined,
              label: placed ? l10n.tilePinned : l10n.tilePin,
              onTap: placed ? null : () => _pin(context, ref),
            ),
          ],
        ];
      },
      builder: builder,
    );
  }

  Future<void> _pin(BuildContext context, WidgetRef ref) async {
    final l10n = L10n.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final (w, h) = ref.read(appEntriesProvider).tile(id).size;
    await ref.read(todayTilesProvider.notifier).add(id, w: w, h: h);
    messenger.showRucSnackBar(l10n.tilePinDone(name), replace: true);
  }
}
