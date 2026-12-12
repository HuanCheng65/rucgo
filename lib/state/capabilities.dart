/// 能力层的目录，全 App 一份。迷你应用、以后的 Remi 适配都从这里调。
library;

import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import '../agent/places/campus_places.dart' show CampusPlaces;
import '../capabilities/campus/academic.dart';
import '../capabilities/campus/card.dart';
import '../capabilities/campus/common.dart';
import '../capabilities/campus/life.dart';
import '../capabilities/campus/places.dart';
import '../capabilities/campus/spaces.dart';
import '../capabilities/device/clipboard.dart';
import '../capabilities/device/sms.dart';
import '../capabilities/general/notify.dart';
import '../capabilities/general/events.dart';
import '../capabilities/general/exports.dart';
import '../capabilities/general/store.dart';
import '../capabilities/general/tile.dart';
import '../capabilities/platform.dart';
import '../capabilities/registry.dart';
import '../background/worker.dart' show scheduleMiniAppClock;
import '../capabilities/general/clock.dart';
import '../capabilities/general/pages.dart';
import '../events/event_log.dart';
import '../agent/tools/mini_app_tools.dart';
import '../miniapp/user_apps.dart' show allMiniApps;
import '../miniapp/exports.dart';
import '../systems/reserve/reserve_repository.dart';
import 'dependencies.dart';
import 'places.dart';

final capabilityRegistryProvider = Provider<CapabilityRegistry>(
  (ref) => appCapabilities(
    places: () => ref.read(campusPlacesProvider.future),
    spaces: () async => ref.read(reserveRepositoryProvider),
    campus: CampusData(() async => ref.container),
  ),
  name: 'capabilityRegistry',
);

/// 能力目录。后台（App 没开着时跑迷你应用）没有 Riverpod 容器，也从这里建；那边没有地点表，
/// 学校系统用到时才开（见 miniapp/background.dart）。
CapabilityRegistry appCapabilities({
  Future<CampusPlaces> Function()? places,
  Future<ReserveRepository> Function()? spaces,
  CampusData? campus,
}) {
  late final CapabilityRegistry registry;
  Future<Directory> root() async => Directory('${(await getApplicationSupportDirectory()).path}/capabilities');
  final stores = CallerStores(root);
  return registry = CapabilityRegistry([
    ...storeCapabilities(stores),
    ...notifyCapabilities(LocalCallerNotifier()),
    ...smsCapabilities(ChannelSmsInbox.forPlatform),
    ...clipboardCapabilities(),
    ...tileCapabilities(TileStore(root)),
    ...exportCapabilities(ExportStore(root), MiniAppActions(() => registry)),
    ...eventCapabilities(appEventLog),
    ...pageCapabilities(() => pageOpener),
    ...clockCapabilities(scheduleMiniAppClock),
    if (places != null) ...placeCapabilities(places),
    if (spaces != null) ...spaceCapabilities(spaces),
    if (campus != null) ...[
      ...academicCapabilities(campus),
      ...cardCapabilities(campus),
      ...lifeCapabilities(campus),
    ],
  ]);
}

/// 界面起来以后由 main 设上（见 miniapp/page_opener.dart）；后台 isolate 里一直为空。
PageOpener? pageOpener;

/// 迷你应用存下来的磁贴，与能力层写的是同一处。
final miniAppTileStore = TileStore(() async => Directory('${(await getApplicationSupportDirectory()).path}/capabilities'));

/// 迷你应用公开的数据，与能力层写的是同一处（Remi 查应用数据时读它）。
final miniAppExportStore = ExportStore(() async => Directory('${(await getApplicationSupportDirectory()).path}/capabilities'));

/// Remi 用的已装迷你应用：读公开的数据、叫应用跑公开的动作（见 agent/tools/mini_app_tools.dart）。
MiniAppSource miniAppSource(CapabilityRegistry Function() registry) => MiniAppSource(
      apps: () async => [
        for (final app in allMiniApps)
          if (await miniAppExports(app) case final exports when exports.isNotEmpty)
            (id: app.id, name: app.name, exports: exports),
      ],
      views: (id) => miniAppExportStore.read('app:$id'),
      run: (id, name, input) => MiniAppActions(registry).run(id, name, input),
    );
