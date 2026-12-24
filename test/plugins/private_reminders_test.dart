// Remi 主动说的话与模型用量到了上限，两类提醒不交给迷你应用。
import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/plugins/kernel.dart';
import 'package:rucgo/plugins/reminder_services.dart';
import 'package:rucgo/plugins/replaceable.dart';
import 'package:rucgo/reminders/reminder_plan.dart';

import '../agent/test_plugin.dart';

void main() {
  test('应用去掉全部提醒：余额的去掉了，用量的照发；Remi 说的不给应用看；两类都不能代替', () async {
    final kernel = Kernel();
    for (final p in reminderPlugins()) {
      await kernel.install(p);
    }
    final seen = <ReminderKind>[];
    await kernel.install(
      TestPlugin('app:quiet', trust: Trust.user, grants: const Grants(intercept: {'reminders.list@1'}), (scope) => scope.after(reminderList, (items, batch) {
        seen.add(batch.kind);
        return const [];
      })),
    );
    final l10n = lookupL10n(const Locale('zh'));
    final now = DateTime(2026, 12, 24, 9);
    final reminders = KernelReminders(kernel);
    final balance = balanceReminder(l10n, cents: 500, below: 1000, now: now);
    final usage = usageReminder(l10n, cap: 50, automatic: 3, now: now);
    final remi = Reminder(
      id: ReminderKind.remi.idBase,
      kind: ReminderKind.remi,
      at: now,
      title: '今天',
      body: '下午空着',
      target: const OpenRemi(),
    );
    expect(await reminders.revise(ReminderKind.balance, [balance]), isEmpty);
    expect(await reminders.revise(ReminderKind.usage, [usage]), [usage]);
    expect(await reminders.revise(ReminderKind.remi, [remi]), [remi]);
    expect(seen, [ReminderKind.balance]);
    for (final kind in privateReminders) {
      expect(replaceablePlugins, isNot(contains('$reminderPluginPrefix${kind.name}')));
    }
    expect(reminders.sends(ReminderKind.usage), isTrue);
    // Remi 主动发来的那一类跟着 Remi Ally 走，没启用就没有。
    expect(reminders.sends(ReminderKind.remi), isFalse);
  });
}
