/// 制作迷你应用时，试跑它对学校数据、日程与待办的改动用的真实数据（见 plugins/hook_trial.dart）。
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../plugins/agenda_services.dart';
import '../plugins/data_services.dart';
import '../plugins/hook_trial.dart' show HookCase;
import '../systems/portal/identity.dart' show StudyLevel;
import '../systems/smartcard/smartcard.dart' show TradeKind;
import 'agenda.dart';
import 'graduate.dart';
import 'identity.dart';
import 'plugged.dart';
import 'plugins.dart' show askedDataProvider;
import 'portal.dart';
import 'smartcard.dart';

/// 某个服务的真实输入。先照 App 平时那样取一遍（取过的不会再联网），再拿它当时的输入，
/// 是插件改之前的。没有这份数据是 null，取不到就抛。
Future<HookCase?> realHookInput(ProviderContainer container, String service) async {
  final now = DateTime.now();
  if (service == timetableData.name) {
    if (await container.readSettled(storedTermProvider.future) == null) return null;
  } else if (service == scheduleData.name) {
    await container.readSettled(weekScheduleProvider.future);
  } else if (service == cardAccountData.name) {
    await container.readSettled(cardAccountProvider.future);
  } else if (service == cardTradesData.name) {
    await container.readSettled(monthTradesProvider((DateTime(now.year, now.month), TradeKind.all)).future);
  } else if (service == dormPowerData.name) {
    await container.readSettled(dormPowerProvider.future);
  } else if (service == gradesData.name) {
    final level = (await container.readSettled(accountProvider.future)).current.level;
    level == StudyLevel.graduate
        ? await container.readSettled(gradesProvider.future)
        : await container.readSettled(undergradTranscriptProvider.future);
  } else if (service == agendaTodoList.name) {
    await readAgendaTodos(container);
  } else if (service == agendaEventList.name) {
    // 先等考试、预约取到，再按参数读。
    await container.readSettled(agendaAheadProvider.future);
    final today = DateTime(now.year, now.month, now.day);
    final range = (from: today, to: DateTime(now.year, now.month, now.day + 13));
    container.listen(agendaOthersProvider(range), (_, _) {}).close();
  } else {
    return null;
  }
  return container.read(askedDataProvider)[service];
}
