import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/update/manifest.dart';
import 'package:rucgo/update/update_policy.dart';
import 'package:rucgo/update/version.dart';

import '../support/reminders.dart' show MemoryPrefs;

UpdateInfo _info(String versionName, {String? minSupported}) => UpdateInfo(
      versionName: versionName,
      versionCode: versionCodeOf(versionName),
      publishedAt: DateTime.utc(2026, 12),
      notes: const ['修正若干问题'],
      apks: const {},
      minSupported: minSupported,
    );

void main() {
  final installed = versionCodeOf('0.1.0-alpha.3');

  test('每天只静默查一次，按本地日期算', () async {
    var now = DateTime(2026, 11, 30, 8);
    final policy = UpdatePolicy(MemoryPrefs(), now: () => now);

    expect(policy.dueToday, isTrue);
    await policy.recordChecked();
    expect(policy.dueToday, isFalse);

    now = DateTime(2026, 11, 30, 23, 59);
    expect(policy.dueToday, isFalse);

    now = DateTime(2026, 12, 1, 0, 1);
    expect(policy.dueToday, isTrue);
  });

  test('不比当前新的不提示', () {
    final policy = UpdatePolicy(MemoryPrefs());
    expect(policy.shouldAnnounce(_info('0.1.0-alpha.3'), installedCode: installed), isFalse);
    expect(policy.shouldAnnounce(_info('0.1.0-alpha.2'), installedCode: installed), isFalse);
    expect(policy.shouldAnnounce(_info('0.1.0-alpha.4'), installedCode: installed), isTrue);
  });

  test('「稍后」过的那一版不再提示，更新的一版照样提示', () async {
    final policy = UpdatePolicy(MemoryPrefs());
    final beta1 = _info('0.1.0-beta.1');
    await policy.snooze(beta1);

    expect(policy.shouldAnnounce(beta1, installedCode: installed), isFalse);
    expect(policy.shouldAnnounce(_info('0.1.0-beta.2'), installedCode: installed), isTrue);
  });

  test('低于最低可用版本时，「稍后」过也提示', () async {
    final policy = UpdatePolicy(MemoryPrefs());
    final forced = _info('0.1.0-beta.1', minSupported: '0.1.0-alpha.4');
    await policy.snooze(forced);

    expect(UpdatePolicy.isForced(forced, installedCode: installed), isTrue);
    expect(policy.shouldAnnounce(forced, installedCode: installed), isTrue);

    final notForced = _info('0.1.0-beta.1', minSupported: '0.1.0-alpha.3');
    expect(UpdatePolicy.isForced(notForced, installedCode: installed), isFalse);
    expect(policy.shouldAnnounce(notForced, installedCode: installed), isFalse);
  });
}
