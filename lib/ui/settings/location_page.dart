import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';

import '../../design/motion_kit.dart';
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

  /// 开了「步行时间」却没有权限：顶上说明去哪里开。只在用户刚想打开时、或早先开着而权限
  /// 后来被收走时出现。
  bool _wantsWalk = false;

  Future<void> _walk(bool on) async {
    final notifier = ref.read(locationSettingsProvider.notifier);
    if (!on) {
      setState(() => _wantsWalk = false);
      return notifier.setWalkInNow(false);
    }
    // 还没问过权限：就在这里问，不等到「此刻」里悄悄取不到。
    var access = await ref.read(locationAccessProvider.future);
    if (access == LocationAccess.notAsked) {
      await _permission(access);
      access = await ref.read(locationAccessProvider.future);
    }
    if (!mounted) return;
    final allowed = access == LocationAccess.whileInUse || access == LocationAccess.coarse;
    setState(() => _wantsWalk = !allowed);
    // 没有权限就不存成开着：开着却什么都不显示。
    if (allowed) await notifier.setWalkInNow(true);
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
    // 去系统设置里允许了再回来：刚才想打开的接着打开。
    ref.listen(locationAccessProvider, (_, now) {
      if (_wantsWalk && (now.value == LocationAccess.whileInUse || now.value == LocationAccess.coarse)) {
        unawaited(_walk(true));
      }
    });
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
          RucExpand(
            open: access == LocationAccess.denied && (_wantsWalk || prefs.walkInNow),
            builder: (_) => SettingsBanner(
              icon: Icons.location_off_rounded,
              title: l10n.locationOffTitle,
              body: l10n.locationOffBody,
              actionLabel: l10n.locationOpenSettings,
              onAction: Geolocator.openAppSettings,
            ),
          ),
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
                  key: ValueKey(place.id),
                  icon: placeBadge(context, place),
                  title: place.label,
                  value: placeSummary(place),
                  onTap: () => unawaited(SavedPlacePage.open(context, initial: place, dormRoom: place.isDorm ? dormRoom : null)),
                ),
              SettingsCategoryRow(
                key: const ValueKey(#add),
                icon: SettingsCategoryIcon(color: context.colors.surfaceMuted, child: Icon(Icons.add_rounded, size: 20, color: context.colors.textPrimary)),
                title: l10n.savedPlaceAdd,
                onTap: () => unawaited(SavedPlacePage.open(context)),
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
                onChanged: (on) => unawaited(_walk(on)),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
