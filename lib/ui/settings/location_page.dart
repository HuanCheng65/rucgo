import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';

import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/dependencies.dart';
import '../../state/location.dart';
import '../../state/places.dart';
import '../../state/saved_places.dart';
import '../../state/smartcard.dart';
import '../assistant/amap_settings_page.dart';
import 'saved_place_page.dart';
import 'settings_widgets.dart';

/// 设置 › 位置与地图：和位置有关的设置都在这里。系统权限、常用地点、高德地图、Remi 按距离排序、「此刻」步行时间。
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
    // 宿舍那一项要等电费绑定取到；没取到先列存下的其余几项。
    final places = ref.watch(resolvedPlacesProvider).value ??
        [for (final p in ref.watch(savedPlacesProvider)) if (!p.isDorm) p];
    final dormRoom = ref.watch(dormPowerProvider).value?.dorm?.room.id;
    void push(Widget page) => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));

    return Scaffold(
      body: RucPage(
        title: l10n.locationTitle,
        padding: const EdgeInsets.only(bottom: Gap.xxl),
        children: [
          SettingsGroup(
            first: true,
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
            label: l10n.savedPlacesGroup,
            footer: l10n.savedPlacesFooter,
            children: [
              for (final place in places)
                SettingsCategoryRow(
                  icon: placeBadge(context, place),
                  title: place.label,
                  value: placeSummary(place),
                  onTap: () => push(SavedPlacePage(initial: place, dormRoom: place.isDorm ? dormRoom : null)),
                ),
              SettingsCategoryRow(
                icon: SettingsCategoryIcon(color: context.colors.surfaceMuted, child: Icon(Icons.add_rounded, size: 20, color: context.colors.textPrimary)),
                title: l10n.savedPlaceAdd,
                onTap: () => push(const SavedPlacePage()),
              ),
            ],
          ),
          SettingsGroup(
            label: l10n.mapServiceGroup,
            footer: l10n.externalToolsNote,
            children: [
              SettingsTile(
                title: l10n.amapTitle,
                value: switch (ref.watch(amapKeyProvider)) {
                  AsyncData(:final value) => value == null ? l10n.amapOff : l10n.amapOn,
                  _ => null,
                },
                onTap: () => push(AmapSettingsPage(initial: ref.read(amapKeyProvider).value)),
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
            footer: l10n.locationFooter,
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
