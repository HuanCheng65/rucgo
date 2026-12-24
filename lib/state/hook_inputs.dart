/// 制作迷你应用时，试跑它对学校数据、日程与待办的改动用的真实数据（见 plugins/hook_trial.dart）。
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../plugins/agenda_services.dart';
import '../plugins/agent_services.dart' show miniAppHookServices;
import '../plugins/data_services.dart';
import '../plugins/record_services.dart';
import '../systems/canteen/canteen.dart' show Campus;
import '../plugins/hook_trial.dart' show HookCase;
import '../systems/portal/identity.dart' show StudyLevel;
import '../systems/smartcard/smartcard.dart' show TradeKind;
import 'academic.dart';
import 'activities.dart';
import 'agenda.dart';
import 'booking.dart';
import 'canteen.dart';
import 'dependencies.dart' show financeRepositoryProvider;
import 'evaluation.dart';
import 'hall.dart';
import 'repair.dart';
import 'reserve.dart';
import 'sports.dart';
import 'term_calendar.dart';
import 'visitor.dart';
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
  } else if (_records[service] case final read?) {
    if (_undergraduate.contains(service) || _graduate.contains(service)) {
      final level = (await container.readSettled(accountProvider.future)).current.level;
      if (level != (_graduate.contains(service) ? StudyLevel.graduate : StudyLevel.undergraduate)) return null;
    }
    await read(container);
  } else if (!miniAppHookServices.contains(service)) {
    return null;
  }
  // 新闻、通知正文没有列在上面，用户打开过就有；通知正文一取就会在门户里标成已读，不替用户去取。
  return container.read(askedDataProvider)[service];
}

final _undergraduate = {examsData.name};
final _graduate = {creditsData.name};

/// 其余数据各在哪取。
final _records = <String, Future<void> Function(ProviderContainer c)>{
  examsData.name: (c) => c.readSettled(examsProvider.future),
  bookingsData.name: (c) => c.readSettled(myReservationsProvider.future),
  spacesData.name: (c) => c.readSettled(reserveOrdersProvider.future),
  applicationsData.name: (c) => c.readSettled(hallApplicationsProvider.future),
  repairsData.name: (c) => c.readSettled(repairTicketsProvider.future),
  visitorsData.name: (c) => c.readSettled(visitorBookingsProvider.future),
  activitiesData.name: (c) => c.readSettled(upcomingActivitiesProvider.future),
  joinedActivitiesData.name: (c) => c.readSettled(joinedActivitiesProvider.future),
  noticesData.name: (c) => c.readSettled(noticePreviewProvider.future),
  evaluationsData.name: (c) => c.readSettled(evaluationBatchesProvider.future),
  canteensData.name: (c) => c.readSettled(canteenCampusProvider(Campus.zhongguancun).future),
  venuesData.name: (c) => c.readSettled(venueTrafficProvider.future),
  vacanciesData.name: (c) => c.readSettled(teachingBuildingsProvider.future),
  freeRoomsData.name: (c) async {
    final buildings = await c.readSettled(teachingBuildingsProvider.future);
    final now = DateTime.now();
    if (buildings.isEmpty) return;
    await c.readSettled(freeRoomsProvider((DateTime(now.year, now.month, now.day), 0, buildings.first)).future);
  },
  financeData.name: (c) async {
    final record = await c.read(financeRepositoryProvider).cached() ?? await c.read(financeRepositoryProvider).fetch();
    await c.plugged(financeData, null, Future.value(record));
  },
  creditsData.name: (c) => c.readSettled(creditProgressProvider.future),
  courseSearchData.name: (c) async {
    final terms = await c.readSettled(courseTermsProvider.future);
    await c.readSettled(courseSearchProvider((terms.initial, '', 1)).future);
  },
  billData.name: (c) => c.readSettled(monthlyBillProvider(billMonthKey(thisMonth())).future),
  hallMattersData.name: (c) => c.readSettled(hallMattersProvider.future),
  activityScoresData.name: (c) => c.readSettled(scoreBreakdownProvider.future),
  activityDetailData.name: (c) async {
    final ahead = await c.readSettled(upcomingActivitiesProvider.future);
    if (ahead.isNotEmpty) await c.readSettled(activityDetailProvider(ahead.first.id).future);
  },
  calendarData.name: (c) => c.readSettled(termCalendarProvider.future),
};
