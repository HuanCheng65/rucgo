/// notify.*：立即发、定时发、常驻通知。只改本机。
library;

import '../capability.dart';

/// 通知的落地方式。App 里用 flutter_local_notifications，测试里用假的。
abstract interface class CallerNotifier {
  Future<void> show(int id, String title, String body,
      {required bool pinned, required String payload, required NotifyChannel channel, List<NotifyAction> actions = const []});
  Future<void> schedule(int id, DateTime at, String title, String body,
      {required String payload, required NotifyChannel channel, List<NotifyAction> actions = const []});
  Future<void> cancel(int id);
}

/// 通知渠道的三类：提醒（有提示音、会弹出）、动态（只进通知栏，不响）、常驻（划不掉，
/// 放取件码这类要放在手边的）。应用只能在这三类里选，响不响、弹不弹由类决定。
enum ChannelKind { reminder, update, ongoing }

/// 一条通知走的渠道。每个应用在系统通知设置里是一组（组名是应用名），组里是它自己
/// 声明的渠道，用户可以一条条关。
class NotifyChannel {
  const NotifyChannel({
    required this.id,
    required this.name,
    required this.kind,
    required this.groupId,
    required this.groupName,
  });

  final String id;
  final String name;
  final ChannelKind kind;
  final String groupId;
  final String groupName;

  /// 应用 [caller] 的渠道 [key]。没声明渠道的应用用默认的「通知」（提醒）和「常驻」。
  factory NotifyChannel.of(CapabilityCaller caller, Map<String, Object?>? spec, {required bool pinned}) {
    final app = caller.id.startsWith('app:') ? caller.id.substring(4) : caller.id;
    String id(String key) => 'app.$app.$key';
    if (spec == null) {
      return NotifyChannel(
        id: id(pinned ? 'ongoing' : 'default'),
        name: pinned ? '常驻' : '通知',
        kind: pinned ? ChannelKind.ongoing : ChannelKind.reminder,
        groupId: 'app.$app',
        groupName: caller.name,
      );
    }
    final key = spec['key'];
    final name = spec['name'];
    final kind = ChannelKind.values.asNameMap()[spec['kind']];
    if (key is! String || !RegExp(r'^[A-Za-z0-9_-]{1,32}$').hasMatch(key)) {
      throw const CapabilityError(CapabilityError.invalid, '渠道的 key 只能用字母、数字、_、-，不超过 32 个');
    }
    if (name is! String || name.trim().isEmpty || name.trim().length > 20) {
      throw const CapabilityError(CapabilityError.invalid, '渠道要有名字，不超过 20 个字');
    }
    if (kind == null) throw const CapabilityError(CapabilityError.invalid, '渠道的 kind 只能是 reminder、update、ongoing');
    if (pinned != (kind == ChannelKind.ongoing)) {
      throw const CapabilityError(CapabilityError.invalid, '常驻通知只能走 ongoing 渠道，ongoing 渠道也只放常驻通知');
    }
    return NotifyChannel(id: id(key), name: name.trim(), kind: kind, groupId: 'app.$app', groupName: caller.name);
  }
}

/// 通知上的按钮。点了打开应用，把 [id] 交给应用（SDK 的 onNotificationAction）。
class NotifyAction {
  const NotifyAction(this.id, this.label, {this.open = false});

  final String id;
  final String label;

  /// 点了打开应用再交按钮（要用户确认的事，比如约房间）；否则在后台交，不打开 App。
  final bool open;
}

/// 最多三个按钮（安卓通知的上限），编号和文字都不能空。
List<NotifyAction> _actions(Map<String, Object?> a) {
  final raw = a['actions'];
  if (raw == null) return const [];
  if (raw is! List || raw.length > 3) {
    throw const CapabilityError(CapabilityError.invalid, 'actions 最多三个');
  }
  return [
    for (final item in raw)
      switch (item) {
        {'id': final String id, 'label': final String label}
            when id.isNotEmpty && id.length <= 64 && label.trim().isNotEmpty =>
          NotifyAction(id, label.trim().length > 12 ? label.trim().substring(0, 12) : label.trim(),
              open: item['open'] == true),
        _ => throw const CapabilityError(CapabilityError.invalid, '按钮要有 id（不超过 64 字）和 label'),
      },
  ];
}

/// 调用方的 key 换成通知编号。落在 1,000,000 以上，与内置提醒（到 900000 出头）分开。
int notificationId(String caller, String key) {
  var h = 0x811c9dc5;
  for (final c in '$caller\u0000$key'.codeUnits) {
    h = ((h ^ c) * 0x01000193) & 0x7fffffff;
  }
  return 1000000 + h % 1000000000;
}

NotifyChannel _channel(CapabilityCaller caller, Map<String, Object?> a, {required bool pinned}) =>
    NotifyChannel.of(caller, a['channel'] as Map<String, Object?>?, pinned: pinned);

List<Capability> notifyCapabilities(CallerNotifier notifier) {
  String text(Map<String, Object?> a, String k, int max) {
    final s = a.need<String>(k).trim();
    if (s.isEmpty) throw CapabilityError(CapabilityError.invalid, '$k 不能为空');
    return s.length > max ? s.substring(0, max) : s;
  }

  return [
    Capability(
      name: 'notify.send',
      version: 1,
      consequence: Consequence.local,
      scope: 'notify',
      description: '立即发一条通知，点开进应用。给了 key 就会顶替同 key 的上一条。actions 是按钮（最多三个，{id, label, open}，open 为真时点了打开应用）；channel 是应用声明的渠道 {key, name, kind}。',
      run: (caller, a) async {
        final key = a.maybe<String>('key') ?? DateTime.now().microsecondsSinceEpoch.toString();
        await notifier.show(notificationId(caller.id, key), text(a, 'title', 60), a.maybe<String>('body') ?? '',
            pinned: false, payload: caller.id, channel: _channel(caller, a, pinned: false), actions: _actions(a));
        return null;
      },
    ),
    Capability(
      name: 'notify.pin',
      version: 1,
      consequence: Consequence.local,
      scope: 'notify',
      description: '常驻通知，划不掉，同一个 key 再调就是更新。用于取件码这类要放在手边的。',
      run: (caller, a) async {
        await notifier.show(notificationId(caller.id, a.need<String>('key')), text(a, 'title', 60),
            a.maybe<String>('body') ?? '',
            pinned: true, payload: caller.id, channel: _channel(caller, a, pinned: true), actions: _actions(a));
        return null;
      },
    ),
    Capability(
      name: 'notify.schedule',
      version: 1,
      consequence: Consequence.local,
      scope: 'notify',
      description: '在某个时刻发一条通知。at 是 ISO 时间；同一个 key 再调就是改期。',
      run: (caller, a) async {
        final at = DateTime.tryParse(a.need<String>('at'));
        if (at == null) throw const CapabilityError(CapabilityError.invalid, 'at 不是 ISO 时间');
        if (at.isBefore(DateTime.now())) throw const CapabilityError(CapabilityError.invalid, 'at 已经过去了');
        await notifier.schedule(notificationId(caller.id, a.need<String>('key')), at, text(a, 'title', 60),
            a.maybe<String>('body') ?? '',
            payload: caller.id, channel: _channel(caller, a, pinned: false), actions: _actions(a));
        return null;
      },
    ),
    Capability(
      name: 'notify.cancel',
      version: 1,
      consequence: Consequence.local,
      scope: 'notify',
      description: '撤掉某个 key 的通知：已经弹出的、常驻的、还没到点的都撤。',
      run: (caller, a) async {
        await notifier.cancel(notificationId(caller.id, a.need<String>('key')));
        return null;
      },
    ),
  ];
}
