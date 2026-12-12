/// clock.wake：应用请 App 到某个时刻叫醒它（SDK 的 now('day') 这类用到时刻的磁贴、通知
/// 到点重算）。每个应用只留最近的一次，新的盖掉旧的。不用声明权限：叫醒只是让应用把
/// 自己的东西重算一遍。
library;

import '../capability.dart';

/// 到 [at] 叫醒应用 [caller]。
typedef WakeScheduler = Future<void> Function(String caller, DateTime at);

List<Capability> clockCapabilities(WakeScheduler schedule) => [
      Capability(
        name: 'clock.wake',
        version: 1,
        consequence: Consequence.read,
        scope: '',
        description: '到 at（ISO 时刻）叫醒这个应用重算，只留最近的一次。SDK 的 now() 自动调，应用不用直接用。',
        run: (caller, a) async {
          final at = DateTime.tryParse(a.need<String>('at')) ??
              (throw const CapabilityError(CapabilityError.invalid, 'at 要是 ISO 时刻'));
          final now = DateTime.now();
          if (at.isBefore(now) || at.difference(now) > const Duration(days: 8)) {
            throw const CapabilityError(CapabilityError.invalid, 'at 要在今后 8 天以内');
          }
          await schedule(caller.id, at);
          return null;
        },
      ),
    ];
