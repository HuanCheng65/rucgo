/// device.sms.list：读收件箱里的短信。只读，但要系统的短信权限，第一次用时弹框。
library;

import '../capability.dart';

class SmsMessage {
  const SmsMessage({required this.id, required this.from, required this.body, required this.at});

  final String id;
  final String from;
  final String body;
  final DateTime at;

  Map<String, Object?> toJson() => {'id': id, 'from': from, 'body': body, 'at': at.toIso8601String()};
}

abstract interface class SmsInbox {
  /// 系统授权：没授权就弹框。返回授权后的结果。
  Future<bool> ensurePermission();

  /// [since] 之后的，按时间新到旧，至多 [limit] 条。
  Future<List<SmsMessage>> list({DateTime? since, required int limit});

  /// [app] 关心这些词：新短信含任一应用的任一词时叫醒后台跑迷你应用（见 lib/background/worker.dart
  /// 的 miniapp-sms）。每个应用一份，后登记的替换同一应用先前的。
  Future<void> watch(String app, List<String> keywords);

  /// 应用删掉了，不再为它叫醒。
  Future<void> unwatch(String app);
}

List<Capability> smsCapabilities(SmsInbox? inbox) => [
      Capability(
        name: 'device.sms.list',
        version: 1,
        consequence: Consequence.read,
        scope: 'sms:read',
        description: '收件箱里的短信，新到旧：{id, from, body, at}。可按 since（ISO 时间）与 contains（关键词，'
            '任一命中即可）在本机筛，筛掉的不交给应用。',
        run: (caller, a) async {
          if (inbox == null) throw const CapabilityError(CapabilityError.notAvailable, '这台设备读不了短信');
          if (!await inbox.ensurePermission()) throw const CapabilityError(CapabilityError.declined, '没有短信权限');
          final since = switch (a.maybe<String>('since')) {
            null => null,
            final s => DateTime.tryParse(s) ?? (throw const CapabilityError(CapabilityError.invalid, 'since 不是 ISO 时间')),
          };
          final limit = (a.maybe<num>('limit') ?? 50).toInt().clamp(1, 200);
          final words = [for (final w in a.maybe<List<Object?>>('contains') ?? const []) '$w'];
          // 应用按关键词读短信，就是在等这类短信：以后新到的也叫醒它。
          if (words.isNotEmpty) await inbox.watch(caller.id, words);
          // 先多取一些再在本机筛，免得关键词筛完不够数。
          final all = await inbox.list(since: since, limit: words.isEmpty ? limit : 500);
          final hit = words.isEmpty ? all : all.where((m) => words.any(m.body.contains));
          return [for (final m in hit.take(limit)) m.toJson()];
        },
      ),
    ];
