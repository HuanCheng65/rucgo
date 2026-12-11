/// notify.*：立即发、定时发、常驻通知。只改本机。
library;

import '../capability.dart';

/// 通知的落地方式。App 里用 flutter_local_notifications，测试里用假的。
abstract interface class CallerNotifier {
  Future<void> show(int id, String title, String body,
      {required bool pinned, required String payload, List<NotifyAction> actions = const []});
  Future<void> schedule(int id, DateTime at, String title, String body,
      {required String payload, List<NotifyAction> actions = const []});
  Future<void> cancel(int id);
}

/// 通知上的按钮。点了打开应用，把 [id] 交给应用（SDK 的 onNotificationAction）。
class NotifyAction {
  const NotifyAction(this.id, this.label);

  final String id;
  final String label;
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
          NotifyAction(id, label.trim().length > 12 ? label.trim().substring(0, 12) : label.trim()),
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
      description: '立即发一条通知，点开进应用。给了 key 就会顶替同 key 的上一条。actions 是按钮（最多三个）。',
      run: (caller, a) async {
        final key = a.maybe<String>('key') ?? DateTime.now().microsecondsSinceEpoch.toString();
        await notifier.show(notificationId(caller.id, key), text(a, 'title', 60), a.maybe<String>('body') ?? '',
            pinned: false, payload: caller.id, actions: _actions(a));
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
            pinned: true, payload: caller.id, actions: _actions(a));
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
            payload: caller.id, actions: _actions(a));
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
