import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';

import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/dependencies.dart';
import '../../state/location.dart';
import 'settings_widgets.dart';

/// 设置 › 位置：和位置有关的设置都在这里。系统权限、Remi 按距离排序、「此刻」步行时间。
class LocationPage extends ConsumerStatefulWidget {
  const LocationPage({super.key});

  @override
  ConsumerState<LocationPage> createState() => _LocationPageState();
}

class _LocationPageState extends ConsumerState<LocationPage> {
  // 从系统设置回来时权限可能变了：回到前台就重读。
  late final _lifecycle = AppLifecycleListener(onResume: () => ref.invalidate(locationAccessProvider));

  @override
  void initState() {
    super.initState();
    _lifecycle;
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  Future<void> _permission(LocationAccess? access) async {
    if (access == LocationAccess.notAsked) {
      await ref.read(preferencesProvider).setBool(LocationKeys.asked, true);
      await Geolocator.requestPermission();
      ref.invalidate(locationAccessProvider);
    } else {
      await Geolocator.openAppSettings();
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final access = ref.watch(locationAccessProvider).value;
    final prefs = ref.watch(locationSettingsProvider);
    final notifier = ref.read(locationSettingsProvider.notifier);

    return Scaffold(
      body: RucPage(
        title: l10n.locationTitle,
        padding: const EdgeInsets.only(bottom: Gap.xxl),
        children: [
          SettingsGroup(
            footer: l10n.locationFooter,
            children: [
              SettingsTile(
                title: l10n.locationPermission,
                value: switch (access) {
                  null => null,
                  LocationAccess.notAsked => l10n.locationNotAsked,
                  LocationAccess.denied => l10n.locationDenied,
                  LocationAccess.coarse => l10n.locationCoarse,
                  LocationAccess.whileInUse => l10n.locationWhileInUse,
                },
                onTap: () => _permission(access),
              ),
            ],
          ),
          SettingsGroup(
            label: l10n.assistantName,
            children: [
              SettingsSwitchTile(title: l10n.locationRank, value: prefs.rank, onChanged: notifier.setRank),
            ],
          ),
          SettingsGroup(
            label: l10n.settingsToday,
            children: [
              SettingsSwitchTile(
                title: l10n.locationWalkInNow,
                value: prefs.walkInNow,
                onChanged: (on) async {
                  // 打开时还没问过权限：就在这里问，不等到「此刻」里悄悄取不到。
                  if (on && access == LocationAccess.notAsked) await _permission(access);
                  await notifier.setWalkInNow(on);
                },
              ),
            ],
          ),
        ],
      ),
    );
  }
}
