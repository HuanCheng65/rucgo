/// 能力层的目录，全 App 一份。迷你应用、以后的 Remi 适配都从这里调。
library;

import 'dart:io';

import 'package:cookie_jar/cookie_jar.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import '../agent/places/campus_places.dart' show CampusPlaces;
import '../agent/places/location.dart' show LocationSource;
import '../capabilities/campus/academic.dart';
import '../capabilities/campus/activity_registration.dart';
import '../capabilities/campus/agenda.dart';
import '../capabilities/campus/bookings.dart';
import '../capabilities/campus/card.dart';
import '../capabilities/campus/card_loss.dart';
import '../capabilities/campus/common.dart';
import '../capabilities/campus/evaluation.dart';
import '../capabilities/campus/hall_revoke.dart';
import '../capabilities/campus/life.dart';
import '../capabilities/campus/mail.dart';
import '../capabilities/campus/location.dart';
import '../capabilities/campus/places.dart';
import '../capabilities/campus/repairs.dart';
import '../capabilities/campus/spaces.dart';
import '../capabilities/campus/visitors.dart';
import '../capabilities/device/clipboard.dart';
import '../capabilities/device/sms.dart';
import '../capabilities/general/hooks.dart';
import '../plugins/miniapp_plugin.dart' show MiniAppHookCalls;
import '../plugins/switches.dart';
import '../capabilities/general/notify.dart';
import '../capabilities/general/events.dart';
import '../capabilities/general/exports.dart';
import '../capabilities/general/conversations.dart';
import '../capabilities/general/files.dart';
import '../capabilities/general/store.dart';
import '../capabilities/general/tile.dart';
import '../capabilities/platform.dart';
import '../capabilities/capability.dart';
import '../capabilities/permissions.dart';
import '../capabilities/registry.dart';
import '../background/worker.dart' show scheduleMiniAppClock;
import '../capabilities/general/clock.dart';
import '../capabilities/general/pages.dart';
import '../capabilities/general/ai.dart';
import '../capabilities/general/media.dart';
import '../capabilities/general/net.dart';
import '../agent/llm_client.dart' show LlmClient, LlmConfig;
import '../agent/model_usage.dart' show UsageRecord;
import 'model_usage.dart' show appModelUsage, usageMeterProvider;
import '../services.dart' show openPreferences;
import 'settings.dart' show SettingKeys;
import 'assistant.dart' show assistantConfigProvider, readAssistantConfig, systemSecretStore;
import '../events/event_log.dart';
import '../agent/tools/mini_app_tools.dart';
import '../miniapp/user_apps.dart' show allMiniApps;
import '../miniapp/exports.dart';
import '../systems/reserve/reserve_repository.dart';
import 'campus_actions.dart';
import 'dependencies.dart';
import 'location.dart' show locationSourceProvider;
import 'places.dart';
import 'plugins.dart' show pluginKernelProvider;

final capabilityRegistryProvider = Provider<CapabilityRegistry>(
  (ref) => appCapabilities(
    places: () => ref.read(campusPlacesProvider.future),
    location: () => ref.read(locationSourceProvider),
    spaces: () async => ref.read(reserveRepositoryProvider),
    campus: CampusData(() async => ref.container),
    model: () async => (await ref.read(assistantConfigProvider.future)).llm,
    cookies: () async => ref.read(sessionStoreProvider).jar,
    meter: ref.watch(usageMeterProvider),
  ),
  name: 'capabilityRegistry',
);

/// 能力目录。后台（App 没开着时跑迷你应用）没有 Riverpod 容器，也从这里建；那边没有地点表，
/// 学校系统用到时才开（见 miniapp/background.dart）。
CapabilityRegistry appCapabilities({
  Future<CampusPlaces> Function()? places,
  LocationSource Function()? location,
  Future<ReserveRepository> Function()? spaces,
  CampusData? campus,
  Future<LlmConfig?> Function()? model,
  Future<CookieJar> Function()? cookies,
  void Function(UsageRecord record)? meter,
}) {
  late final CapabilityRegistry registry;
  Future<Directory> root() async => Directory('${(await getApplicationSupportDirectory()).path}/capabilities');
  final stores = CallerStores(root);
  Future<String?> userAgent() async => (await openPreferences()).getString(SettingKeys.userAgent);
  return registry = CapabilityRegistry([
    ...storeCapabilities(stores),
    ...fileCapabilities(PluginFolders(root, stores).files),
    ...notifyCapabilities(LocalCallerNotifier()),
    ...smsCapabilities(ChannelSmsInbox.forPlatform),
    ...clipboardCapabilities(),
    ...tileCapabilities(TileStore(root)),
    ...exportCapabilities(ExportStore(root), MiniAppActions(() => registry)),
    ...eventCapabilities(appEventLog),
    ...pageCapabilities(() => pageOpener),
    ...permissionCapabilities(),
    ...hookCapabilities(MiniAppHookCalls.answer),
    ...clockCapabilities(scheduleMiniAppClock),
    ...mediaCapabilities(miniAppMedia, () => mediaPicker),
    ...aiCapabilities(AiService(
      config: model ?? () async => (await readAssistantConfig(await openPreferences(), systemSecretStore)).llm,
      store: AiStore(root),
      images: miniAppMedia.dataUri,
      model: (config) => LlmClient(config, meter: meter ?? appModelUsage.add),
    )),
    ...netCapabilities(NetFetcher(
      root: root,
      userAgent: userAgent,
      school: () async {
        final agent = await userAgent();
        if (cookies == null || agent == null) throw const CapabilityError(CapabilityError.notSignedIn, '尚未登录');
        return (jar: await cookies(), userAgent: agent);
      },
    )),
    if (places != null) ...placeCapabilities(places),
    if (places != null && location != null) ...locationCapabilities(location, places),
    if (spaces != null && campus != null) ...spaceCapabilities(
        spaces,
        book: (room, slots) async =>
            (await campus.read(campusActionsProvider)).bookCommunity(room.id, slots, name: room.name),
        cancel: (order) async => (await campus.read(campusActionsProvider)).cancelCommunity(order),
      ),
    if (campus != null) ...[
      ...academicCapabilities(campus),
      ...agendaCapabilities(campus, appEventLog),
      ...mailCapabilities(campus, appEventLog, root, tidied: () => mailTidied),
      ...cardCapabilities(campus),
      ...lifeCapabilities(campus),
      ...bookingCapabilities(campus),
      ...activityRegistrationCapabilities(campus),
      ...visitorCapabilities(campus),
      ...repairCapabilities(campus, miniAppMedia.file),
      ...cardLossCapabilities(campus),
      ...evaluationCapabilities(campus),
      ...hallRevokeCapabilities(campus),
      ...conversationCapabilities(() => campus.read(pluginKernelProvider)),
    ],
  ]);
}

/// 界面起来以后由 main 设上（见 miniapp/page_opener.dart）；后台 isolate 里一直为空。
PageOpener? pageOpener;

/// 同上，选图（见 miniapp/media_picker.dart）。
MediaPicker? mediaPicker;

/// 同上，应用整理了邮件后给用户一条能撤销的提示（见 miniapp/mail_undo.dart）。
MailTidied? mailTidied;

/// 迷你应用选过的图，与能力层写的是同一处。
final miniAppMedia = MediaStore(() async => Directory('${(await getApplicationSupportDirectory()).path}/capabilities'));

/// 迷你应用存下来的磁贴，与能力层写的是同一处。
final miniAppTileStore = TileStore(() async => Directory('${(await getApplicationSupportDirectory()).path}/capabilities'));

/// 迷你应用公开的数据，与能力层写的是同一处（Remi 查应用数据时读它）。
final miniAppExportStore = ExportStore(() async => Directory('${(await getApplicationSupportDirectory()).path}/capabilities'));

/// Remi 用的已装迷你应用：读公开的数据、叫应用跑公开的动作（见 agent/tools/mini_app_tools.dart）。
MiniAppSource miniAppSource(CapabilityRegistry Function() registry) => MiniAppSource(
      apps: () async => [
        // 停用了的叫不起来，不列给它。
        for (final app in allMiniApps.where((a) => PluginSwitches.isOn(a.caller)))
          if (await miniAppExports(app) case final exports when exports.isNotEmpty)
            (id: app.id, name: app.name, exports: exports),
      ],
      views: (id) => miniAppExportStore.read('app:$id'),
      run: (id, name, input) => MiniAppActions(registry).run(id, name, input),
    );
