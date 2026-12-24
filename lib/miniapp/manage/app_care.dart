/// 管理一个装上的迷你应用要做的事：启用停用、删除、占用多少、把已排的通知撤掉。界面在同一目录的别的文件。
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import '../../capabilities/capability.dart';
import '../../capabilities/registry.dart';
import '../../design/dialogs.dart';
import '../../design/motion_kit.dart';
import '../../plugins/switches.dart';
import '../../state/capabilities.dart';
import '../../state/mail_tidy.dart';
import '../../state/today_tiles.dart';
import '../apps.dart';
import '../builder/build_job.dart';
import '../user_apps.dart';

/// 启用或停用整个应用：不能打开、不在后台跑、改动不生效、已排的通知撤掉；数据留着。
Future<void> setMiniAppEnabled(ProviderContainer container, MiniAppManifest app, bool on) async {
  await PluginSwitches.set(app.caller, on);
  if (!on) await withdrawNotifications(container.read(capabilityRegistryProvider), app);
}

/// 停用或启用，并给一条能撤销的提示。
void toggleMiniApp(BuildContext context, MiniAppManifest app) {
  final container = ProviderScope.containerOf(context, listen: false);
  final on = !PluginSwitches.isOn(app.caller);
  unawaited(setMiniAppEnabled(container, app, on));
  ScaffoldMessenger.of(context).showRucSnackBar(
    '已${on ? '启用' : '停用'}「${app.name}」',
    replace: true,
    action: SnackBarAction(label: '撤销', onPressed: () => unawaited(setMiniAppEnabled(container, app, !on))),
  );
}

/// 问过再删。删了返回 true。
Future<bool> confirmDeleteMiniApp(BuildContext context, MiniAppManifest app) async {
  final container = ProviderScope.containerOf(context, listen: false);
  final ok = await showRucConfirm(
    context,
    title: '删除「${app.name}」',
    body: '迷你应用及其数据都会删除，无法恢复。',
    confirm: '删除',
    dismiss: '取消',
    destructive: true,
  );
  if (!ok) return false;
  final registry = container.read(capabilityRegistryProvider);
  await withdrawNotifications(registry, app);
  await deleteUserApp(registry, app);
  await container.read(todayTilesProvider.notifier).removeEverywhere(app.caller);
  await miniAppTileStore.delete(app.caller);
  if (app.project case final p?) container.read(buildJobsProvider).forget(p);
  return true;
}

/// 删掉应用与它存的数据。
Future<void> deleteUserApp(CapabilityRegistry registry, MiniAppManifest app) async {
  final caller = _OwnerCaller(app);
  try {
    final keys = await registry.call('store.keys', const {}, caller);
    for (final key in (keys as List<Object?>? ?? const []).whereType<String>()) {
      await registry.call('store.delete', {'key': key}, caller);
    }
  } on Object catch (e) {
    debugPrint('清应用数据失败：$e');
  }
  try {
    final files = await registry.call('files.list', const {}, caller);
    for (final f in (files as List<Object?>? ?? const []).whereType<Map<String, Object?>>()) {
      await registry.call('files.remove', {'path': f['path']}, caller);
    }
  } on Object catch (e) {
    debugPrint('清应用的文件失败：$e');
  }
  try {
    await miniAppMedia.clear(app.caller);
  } on Object catch (e) {
    debugPrint('清应用的图失败：$e');
  }
  try {
    await mailTidyStore.clear(app: app.caller);
  } on Object catch (e) {
    debugPrint('清邮件整理记录失败：$e');
  }
  await UserApps.remove(app.id);
}

/// SDK 记着「该有哪些通知」的键（见 miniapps/sdk/rucgo.ts 的 notifications）。
const _sentKey = r'$notify';

/// 撤掉它在通知栏里的、排着的通知。
Future<void> withdrawNotifications(CapabilityRegistry registry, MiniAppManifest app) async {
  final caller = _OwnerCaller(app);
  try {
    final sent = await registry.call('store.get', const {'key': _sentKey}, caller);
    if (sent is! Map || sent.isEmpty) return;
    for (final key in sent.keys) {
      await registry.call('notify.cancel', {'key': '$key'}, caller);
    }
    // 清掉记的，再启用时会重新排。
    await registry.call('store.delete', const {'key': _sentKey}, caller);
  } on Object catch (e) {
    debugPrint('撤 ${app.id} 的通知失败：$e');
  }
}

/// App 自己替应用收拾时的身份，不经过用户授权。
class _OwnerCaller implements CapabilityCaller {
  _OwnerCaller(this.app);

  final MiniAppManifest app;

  @override
  String get id => app.caller;
  @override
  String get name => app.name;
  @override
  Set<String> get scopes => const {'store', 'notify'};
  @override
  Future<bool> confirm(Capability capability, String summary) async => false;
}

/// 装着的每个应用占了多少字节，大的在前。
final miniAppSizesProvider = FutureProvider.autoDispose<List<({MiniAppManifest app, int bytes})>>(
  (ref) async => [
    for (final app in allMiniApps) (app: app, bytes: await miniAppBytes(app)),
  ]..sort((a, b) => b.bytes.compareTo(a.bytes)),
  name: 'miniAppSizes',
);

/// 代码、版本记录、数据、图片加起来多少字节。
Future<int> miniAppBytes(MiniAppManifest app) async {
  final base = await UserApps.root();
  final support = await getApplicationSupportDirectory();
  var total = 0;
  for (final path in [
    '${base.path}/installed/${app.id}',
    if (app.project case final p?) '${base.path}/projects/$p',
    '${support.path}/capabilities/${app.caller.replaceAll(RegExp(r'[^A-Za-z0-9_.-]'), '_')}',
  ]) {
    final dir = Directory(path);
    if (!await dir.exists()) continue;
    await for (final f in dir.list(recursive: true, followLinks: false)) {
      if (f is File) total += await f.length();
    }
  }
  return total;
}
