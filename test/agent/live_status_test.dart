import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/live_status.dart';
import 'package:rucgo/reminders/reminder_plan.dart';

class _Fake implements LiveChannel {
  final log = <String>[];

  @override
  Future<void> show(LiveNote note) async => log.add('show ${note.title} ${note.ongoing ? '进行中' : '普通'}');

  @override
  Future<void> end(int key) async => log.add('end $key');

  @override
  Stream<(int, String)> get actions => const Stream.empty();

  @override
  Stream<LiveTap> get taps => const Stream.empty();

  @override
  Future<LiveTap?> takeLaunchTap() async => null;
}

LiveNote _note(String title, {bool ongoing = true, bool alert = false, int done = 0}) => LiveNote(
      key: 3,
      title: title,
      text: '',
      target: const OpenBuild('p1'),
      ongoing: ongoing,
      alert: alert,
      segments: 4,
      done: done,
    );

void main() {
  test('样子没变不重发；结束时前台撤掉、后台换成结果', () {
    final fake = _Fake();
    var foreground = true;
    final slot = LiveSlot(fake, 3, foreground: () => foreground);
    slot.working(_note('做'));
    slot.working(_note('做'));
    slot.working(_note('做', done: 1));
    slot.finished(_note('完', ongoing: false));
    expect(fake.log, ['show 做 进行中', 'show 做 进行中', 'end 3']);

    fake.log.clear();
    foreground = false;
    slot.working(_note('做'));
    slot.finished(_note('完', ongoing: false));
    expect(fake.log, ['show 做 进行中', 'show 完 普通']);
    // 已经结束的再报一次结束：不重复发。
    slot.finished(_note('完', ongoing: false));
    expect(fake.log, hasLength(2));
  });

  test('等回答太久就不再常驻', () {
    fakeAsync((async) {
      final fake = _Fake();
      final slot = LiveSlot(fake, 3, waitLimit: const Duration(minutes: 10), foreground: () => false);
      slot.working(_note('问', alert: true));
      async.elapse(const Duration(minutes: 9));
      expect(fake.log, ['show 问 进行中']);
      async.elapse(const Duration(minutes: 2));
      expect(fake.log, ['show 问 进行中', 'show 问 普通']);
    });
  });

  test('通知去向编码来回', () {
    for (final t in [const OpenBuild('p1'), const OpenBuild('p1', action: 'add'), const OpenRemi()]) {
      expect(ReminderTarget.decode(t.encode()).encode(), t.encode());
    }
  });
}
