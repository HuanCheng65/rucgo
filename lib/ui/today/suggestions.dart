/// 「建议」磁贴推什么：几条有出现条件的规则，打分排先后，只放最高的两条。
///
/// **规则**（每条自己的出现条件；「此刻」里已经有的、已经放了对应磁贴的不推）：
///
/// 1. 空教室：两节课之间空出一小时以上，推下节课那栋楼此刻空着几间。
/// 2. 明天第一节：21 点以后，明天有课。
/// 3. 七天内的考试：考试前 2–7 天（明天的归「此刻」）。
/// 4. 新成绩：有新出的成绩，看过就撤。
/// 5. 食堂：饭点，推最空的一层；常去哪个食堂就推哪个。
/// 6. 付款码：饭点。
/// 7. 用水码：21 点以后。
/// 8. 余额够几天：按最近 7 天的日均花销，只够 3 天以内。
/// 9. 新活动：形势与政策讲座或研讨还没到 80 分，又有新发布的这一类活动。
///
/// **打分**（不训练模型，每一项都说得出来）：
/// `分 = 时效 ×（0.5 + 习惯）+ 探索`。时效是规则给的 0–1；习惯是这类卡在此刻这个
/// 时段（前后一小时、同是工作日或周末）露面后被点开的比例，按 60 天半衰；前三次
/// 露面给探索加分。各类的档位（正常、减少、关闭）在设置 › 今天里，见 [rank]。
///
/// **理由**取贡献最大的一项：有习惯证据（最近 4 周里至少 3 周在这个时段用过）时换成
/// 习惯的说法，如付款码「常在 11:50 用」。
///
/// **一条都没有时**用两张习惯快捷卡填满：此刻这个时段常打开的功能；刚装、没有记录时
/// 按时段给默认。这块永远有内容。
///
/// **取数**照 `state/sources.dart` 的规矩：每条先用不花钱的条件（时段、本地记录、手上
/// 已有的数据）过一遍，过了才去要数据；页面看不见时不取。
library;

import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../plugins/points.dart';
import '../entries.dart';
import '../../l10n/l10n.dart';
import '../../state/academic.dart';
import '../../state/activities.dart';
import '../../state/canteen.dart';
import '../../state/dependencies.dart';
import '../../state/grade_watch.dart';
import '../../state/identity.dart';
import '../../state/portal.dart';
import '../../state/smartcard.dart';
import '../../state/sources.dart';
import '../../state/today_settings.dart';
import '../../state/today_tiles.dart';
import '../../state/usage_log.dart';
import '../../systems/activities/activity.dart' hide Campus;
import '../../systems/canteen/canteen.dart';
import '../../systems/portal/identity.dart';
import '../../systems/portal/schedule.dart';
import '../../systems/smartcard/smartcard.dart';
import '../../systems/undergraduate/exams.dart';
import '../../systems/undergraduate/free_rooms.dart';
import '../activities/activity_page.dart';
import '../canteen/canteen_page.dart';
import '../card/card_format.dart';
import '../card/pay_code_page.dart';
import '../services/features.dart';
import 'tiles/tile_specs.dart';
import 'today_now.dart';

/// 卡下半截的内容，从上往下读成一句话。
sealed class SuggestionBody {
  const SuggestionBody();
}

/// 名字 → 大字与单位 → 可选的一行事实。
class FigureBody extends SuggestionBody {
  const FigureBody({required this.name, required this.figure, this.unit, this.fact});

  final String name;
  final String figure;
  final String? unit;
  final String? fact;
}

/// 两三行「名字 … 值」。
class RowsBody extends SuggestionBody {
  const RowsBody(this.rows);

  final List<(String, String)> rows;
}

/// 一句标题，加一行事实。
class TextBody extends SuggestionBody {
  const TextBody({required this.title, this.fact});

  final String title;
  final String? fact;
}

/// 一个快捷方式：反色圆形图标与名字。
class QuickBody extends SuggestionBody {
  const QuickBody({required this.icon, required this.name});

  final IconData icon;
  final String name;
}

/// 一张建议卡。
class Suggestion {
  const Suggestion({
    required this.kind,
    required this.reason,
    required this.body,
    required this.urgency,
    required this.open,
    this.refresh = const [],
    this.habitFeature,
    this.habitReason,
  });

  /// 种类。快捷卡（填空用的）没有，是 null。
  final SuggestionKind? kind;

  /// 卡的标题：为什么现在推。
  final String reason;
  final SuggestionBody body;

  /// 规则给的时效分，0–1。
  final double urgency;

  final Future<void> Function(BuildContext context, TodayNav nav) open;

  /// 下拉刷新时重取什么。
  final List<FutureProvider<Object?>> refresh;

  /// 这张卡对应的功能（付款码、用水码）：在这个时段常用它时，理由换成习惯的说法。
  final String? habitFeature;

  /// 有习惯证据时换上的理由，没有就用 [habitFeature] 的使用时刻现编。
  final String? habitReason;

  Suggestion withReason(String reason) => Suggestion(
        kind: kind,
        reason: reason,
        body: body,
        urgency: urgency,
        open: open,
        refresh: refresh,
        habitFeature: habitFeature,
        habitReason: habitReason,
      );
}

// ---------------------------------------------------------------------------
// 时段
// ---------------------------------------------------------------------------

/// 饭点：11–13 点、17–19 点前后各一刻钟。
bool atMealTime(DateTime now) {
  final m = now.hour * 60 + now.minute;
  return (m >= 10 * 60 + 45 && m < 13 * 60 + 15) || (m >= 16 * 60 + 45 && m < 19 * 60 + 15);
}

/// 晚上：21 点到半夜 1 点。
bool atNight(DateTime now) => now.hour >= 21 || now.hour < 1;

/// 上课的时段：工作日 8 点到 21 点。
bool atClassTime(DateTime now) => now.weekday <= DateTime.friday && now.hour >= 8 && now.hour < 21;

// ---------------------------------------------------------------------------
// 习惯
// ---------------------------------------------------------------------------

/// 同一个时段：前后一小时以内，同是工作日或同是周末。
bool sameSlot(DateTime a, DateTime b) {
  bool weekend(DateTime d) => d.weekday >= DateTime.saturday;
  if (weekend(a) != weekend(b)) return false;
  final da = a.hour * 60 + a.minute;
  final db = b.hour * 60 + b.minute;
  final diff = (da - db).abs();
  return math.min(diff, 24 * 60 - diff) <= 60;
}

/// 按 60 天半衰的权重：越近越重。
double _weight(DateTime at, DateTime now) => math.pow(0.5, now.difference(at).inHours / 24 / 60).toDouble();

/// 在此刻这个时段用过 [feature]，而且最近 4 周里至少 3 周都用过：返回这些次的中位
/// 时刻，否则是 null。
DateTime? habitTime(List<UsageEvent> log, String feature, DateTime now) {
  final opens = [
    for (final e in log)
      if (e.action == UsageAction.open &&
          e.target == feature &&
          now.difference(e.at) <= const Duration(days: 28) &&
          sameSlot(e.at, now))
        e.at,
  ];
  // 按日历周（周一起）数，不按相隔几天除以七：同一周里早一点晚一点不该分成两周。
  final weeks = {for (final at in opens) DateTime(at.year, at.month, at.day - (at.weekday - 1))};
  if (weeks.length < 3) return null;
  final minutes = [for (final at in opens) at.hour * 60 + at.minute]..sort();
  final median = minutes[minutes.length ~/ 2];
  return DateTime(now.year, now.month, now.day, median ~/ 60, median % 60);
}

/// 给一张卡打分，见库的说明。
double score(Suggestion s, List<UsageEvent> log, DateTime now) {
  final kind = s.kind?.name;
  if (kind == null) return 0;
  var shows = 0.0, taps = 0.0, shown = 0;
  for (final e in log) {
    if (e.target != kind) continue;
    switch (e.action) {
      case UsageAction.show:
        shown++;
        if (sameSlot(e.at, now)) shows += _weight(e.at, now);
      case UsageAction.tap:
        if (sameSlot(e.at, now)) taps += _weight(e.at, now);
      case UsageAction.open || UsageAction.less:
        break;
    }
  }
  final habit = shows == 0 ? 0.0 : math.min(1.0, taps / shows);
  final explore = shown < 3 ? 0.3 : 0.0;
  return s.urgency * (0.5 + habit) + explore;
}

/// 按设置里各类的档位筛过、打分排好，取前两条；有习惯证据的换上习惯的理由。
///
/// 关闭的不出；设为「减少」的只在没有正常的建议时出。[log] 在关了「按使用习惯
/// 推荐」时是空的，那时只按时效排。
List<Suggestion> rank(List<Suggestion> candidates, List<UsageEvent> log, DateTime now, L10n l10n,
    {SuggestLevel Function(SuggestionKind kind) level = _normal}) {
  SuggestLevel of(Suggestion s) => switch (s.kind) {
        final kind? => level(kind),
        null => SuggestLevel.normal,
      };
  final normal = [for (final s in candidates) if (of(s) == SuggestLevel.normal) s];
  final pool = normal.isNotEmpty ? normal : [for (final s in candidates) if (of(s) == SuggestLevel.less) s];
  final scored = [
    for (final s in pool) (s, score(s, log, now)),
  ]..sort((a, b) => b.$2.compareTo(a.$2));
  return [
    for (final (s, points) in scored.take(2))
      if (points > 0)
        switch (s.habitFeature) {
          final feature? => switch (habitTime(log, feature, now)) {
              final at? => s.withReason(s.habitReason ?? l10n.suggestHabitAt(DateFormat.Hm().format(at))),
              null => s,
            },
          null => s,
        },
  ];
}

SuggestLevel _normal(SuggestionKind _) => SuggestLevel.normal;

// ---------------------------------------------------------------------------
// 习惯快捷卡：一条建议都没有时填满这块
// ---------------------------------------------------------------------------

/// 能做快捷卡的功能：图标、名字、怎么打开。磁贴登记处有的用它的，其余在功能登记处找。
/// 不给 [entries] 时只在 App 自带的里找。
({IconData icon, String Function(L10n) label, Future<void> Function(BuildContext, TodayNav) open})? quickTarget(
    String id, [AppEntries? entries]) {
  if ((entries?.tiles ?? builtinTiles).where((s) => s.id == id).firstOrNull case final spec?) {
    return (icon: spec.icon, label: spec.label, open: spec.open);
  }
  if ((entries?.features ?? builtinFeatures).where((f) => f.id == id).firstOrNull case final f?) {
    return (icon: f.icon, label: f.label, open: (context, _) => f.open(context));
  }
  return null;
}

/// 两张快捷卡：此刻这个时段常打开的功能，按次数与远近排；不够两个时按时段补默认。
List<Suggestion> habitShortcuts(List<UsageEvent> log, DateTime now, L10n l10n,
    {Set<String> skip = const {}, AppEntries? entries}) {
  final weights = <String, double>{};
  for (final e in log) {
    if (e.action != UsageAction.open || !sameSlot(e.at, now)) continue;
    if (skip.contains(e.target) || quickTarget(e.target, entries) == null) continue;
    weights.update(e.target, (w) => w + _weight(e.at, now), ifAbsent: () => _weight(e.at, now));
  }
  final habitual = (weights.entries.toList()..sort((a, b) => b.value.compareTo(a.value))).map((e) => e.key);
  final (defaults, why) = atMealTime(now)
      ? (const ['payCode', 'canteen'], l10n.suggestMealTime)
      : atNight(now)
          ? (const ['waterCode', 'payCode'], l10n.suggestNight)
          : atClassTime(now)
              ? (const ['schedule', 'freeRooms'], l10n.suggestClassTime)
              : (const ['payCode', 'schedule'], l10n.suggestAnyTime);
  final picked = <(String, String)>[
    for (final id in habitual.take(2)) (id, l10n.suggestHabitSlot),
  ];
  for (final id in defaults) {
    if (picked.length >= 2) break;
    if (skip.contains(id) || picked.any((p) => p.$1 == id)) continue;
    picked.add((id, why));
  }
  return [
    for (final (id, reason) in picked)
      if (quickTarget(id, entries) case final target?)
        Suggestion(
          kind: null,
          reason: reason,
          body: QuickBody(icon: target.icon, name: target.label(l10n)),
          urgency: 0,
          habitFeature: id,
          open: target.open,
        ),
  ];
}

// ---------------------------------------------------------------------------
// 各条规则：给齐手上的数据，返回卡或 null。不取数，只算。
// ---------------------------------------------------------------------------

/// 去掉地点末尾的房间号：「立德807」→「立德」，「公共教学二楼2101」→「公共教学二楼」。
String _buildingOf(String location) => location.replaceAll(RegExp(r'[\s\dA-Za-z\-]+$'), '');

/// 地点对应的教学楼：只认对得上唯一一栋的。「明德主楼」对着好几栋「明德……楼」，
/// 认不出就不推。
BuildingVacancy? buildingFor(String location, List<BuildingVacancy> buildings) {
  final prefix = _buildingOf(location);
  if (prefix.isEmpty) return null;
  final exact = buildings.where((b) => b.name == prefix || b.name == '$prefix楼').toList();
  if (exact.length == 1) return exact.single;
  final loose = buildings.where((b) => b.name.startsWith(prefix)).toList();
  return loose.length == 1 ? loose.single : null;
}

/// 今天此刻正夹在两节课之间、空出一小时以上：返回上一节结束与下一节。
(DateTime, ScheduleEvent)? classGap(ScheduleOutlook? outlook, DateTime now) {
  final today = DateTime(now.year, now.month, now.day);
  final events = [
    for (final e in outlook?.days.where((d) => d.day == today).firstOrNull?.events ?? const <ScheduleEvent>[])
      if (!e.allDay) e,
  ]..sort((a, b) => a.from.compareTo(b.from));
  final before = events.where((e) => !e.to.isAfter(now)).lastOrNull;
  final next = events.where((e) => e.from.isAfter(now)).firstOrNull;
  if (before == null || next == null) return null;
  if (next.from.difference(before.to) < const Duration(hours: 1)) return null;
  if (next.from.difference(now) < const Duration(minutes: 15)) return null;
  return (before.to, next);
}

Suggestion? freeRoomsRule(ScheduleEvent next, FreeRoomsNow? rooms, DateTime now, L10n l10n) {
  if (rooms == null) return null;
  final building = buildingFor(next.location, rooms.buildings);
  if (building == null || building.free == 0) return null;
  // 空闲数只对这一个大节成立：说到大节结束，不超过下一节课开始。
  final today = DateTime(now.year, now.month, now.day);
  final periodEnd = today.add(rooms.period.to);
  final until = periodEnd.isBefore(next.from) ? periodEnd : next.from;
  return Suggestion(
    kind: SuggestionKind.freeRooms,
    reason: l10n.suggestFreeUntil(DateFormat.Hm().format(until)),
    body: FigureBody(name: building.name, figure: '${building.free}', unit: l10n.suggestRoomsFree),
    urgency: 0.8,
    open: quickTarget('freeRooms')!.open,
    refresh: [freeRoomsNowProvider],
  );
}

Suggestion? firstClassRule(ScheduleOutlook? outlook, DateTime now, L10n l10n, Map<String, ({String course, int tint})> names) {
  if (!atNight(now) || outlook == null) return null;
  final tomorrow = DateTime(now.year, now.month, now.day + (now.hour < 1 ? 0 : 1));
  final first = ([
    for (final e in outlook.days.where((d) => d.day == tomorrow).firstOrNull?.events ?? const <ScheduleEvent>[])
      if (!e.allDay) e,
  ]..sort((a, b) => a.from.compareTo(b.from)))
      .firstOrNull;
  if (first == null) return null;
  return Suggestion(
    kind: SuggestionKind.firstClass,
    reason: l10n.suggestFirstClass,
    body: FigureBody(
      name: names[first.title]?.course ?? first.title,
      figure: DateFormat.Hm().format(first.from),
      fact: first.location.isEmpty ? null : first.location,
    ),
    urgency: 0.7,
    open: (_, nav) async => nav.openTimetable(),
    refresh: [scheduleOutlookProvider],
  );
}

Suggestion? examsRule(List<(ExamBatch, List<Exam>)>? batches, DateTime now, L10n l10n, String locale) {
  if (batches == null) return null;
  final today = DateTime(now.year, now.month, now.day);
  final coming = <(DateTime, Exam)>[
    for (final (_, exams) in batches)
      for (final exam in exams)
        if (examSlot(exam.time) case final slot?)
          if (slot.day.difference(today).inDays >= 2 && slot.day.difference(today).inDays <= 7)
            (slot.day.add(slot.from), exam),
  ]..sort((a, b) => a.$1.compareTo(b.$1));
  if (coming.isEmpty) return null;
  final days = DateTime(coming.first.$1.year, coming.first.$1.month, coming.first.$1.day).difference(today).inDays;
  return Suggestion(
    kind: SuggestionKind.exams,
    reason: l10n.suggestExamsIn(days),
    body: RowsBody([
      for (final (at, exam) in coming.take(3)) (exam.course, DateFormat.E(locale).format(at)),
    ]),
    urgency: 0.95 - 0.05 * days,
    open: builtinTile('exams').open,
    refresh: [examsProvider],
  );
}

Suggestion? newGradesRule(List<GradeRecord>? fresh, L10n l10n, {bool showScores = false}) {
  if (fresh == null || fresh.isEmpty) return null;
  return Suggestion(
    kind: SuggestionKind.newGrades,
    reason: l10n.suggestNewGrades,
    // 分数写不写，按设置 › 今天里的「显示新成绩分数」，与新成绩磁贴共用。
    body: RowsBody([for (final g in fresh.take(3)) (g.course, showScores ? g.score : l10n.tileGradesOut)]),
    urgency: 0.9,
    open: builtinTile('newGrades').open,
    refresh: [newGradesProvider],
  );
}

/// 食堂热度里的食堂名去掉校区：「中关村东区食堂」→「东区食堂」。流水的商户名是
/// 「东区食堂一层」这样，对的就是这一截。
String _canteenStem(String name) => name.replaceFirst(RegExp('^(中关村|通州)'), '');

/// 最近的流水里最常去的食堂，对不上热度里的食堂时是 null。
String? usualCanteen(List<Trade> trades, List<CanteenPlace> canteens) {
  final counts = <String, int>{};
  for (final t in trades) {
    for (final c in canteens) {
      if (t.merchant.startsWith(_canteenStem(c.name))) counts.update(c.name, (n) => n + 1, ifAbsent: () => 1);
    }
  }
  if (counts.isEmpty) return null;
  return (counts.entries.toList()..sort((a, b) => b.value.compareTo(a.value))).first.key;
}

Suggestion? canteenRule(CanteenBoard? floors, {required bool usual, required DateTime now, required L10n l10n}) {
  if (!atMealTime(now) || floors == null || floors.places.isEmpty) return null;
  final quiet = floors.places.reduce((a, b) => b.current < a.current ? b : a);
  return Suggestion(
    kind: SuggestionKind.canteen,
    reason: usual ? l10n.suggestUsualCanteen : l10n.suggestQuietest,
    body: FigureBody(
      name: _canteenStem(quiet.name),
      figure: '${quiet.current}',
      unit: l10n.suggestPeople,
      fact: crowdingLabel(l10n, quiet.crowding),
    ),
    urgency: 0.6,
    open: (context, _) => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => AppPages.canteen(const CanteenPage()))),
  );
}

Suggestion? payCodeRule(DateTime now, L10n l10n) => !atMealTime(now)
    ? null
    : Suggestion(
        kind: SuggestionKind.payCode,
        reason: l10n.suggestMealTime,
        body: QuickBody(icon: Icons.qr_code_2_rounded, name: l10n.cardPayCode),
        urgency: 0.5,
        habitFeature: 'payCode',
        open: (context, _) => PayCodePage.open(context),
      );

Suggestion? waterCodeRule(DateTime now, L10n l10n) {
  if (!atNight(now)) return null;
  final target = quickTarget('waterCode')!;
  return Suggestion(
    kind: SuggestionKind.waterCode,
    reason: l10n.suggestNight,
    body: QuickBody(icon: target.icon, name: target.label(l10n)),
    urgency: 0.5,
    habitFeature: 'waterCode',
    open: target.open,
  );
}

/// 最近 7 天每天平均花多少（分），只算支出。
int dailySpending(List<Trade> trades, DateTime now) {
  final since = now.subtract(const Duration(days: 7));
  final spent = trades.where((t) => t.amount < 0 && t.at.isAfter(since)).fold(0, (sum, t) => sum - t.amount);
  return spent ~/ 7;
}

Suggestion? balanceDaysRule(CardAccount? account, List<Trade>? trades, DateTime now, L10n l10n) {
  if (account == null || trades == null) return null;
  final daily = dailySpending(trades, now);
  if (daily <= 0) return null;
  final days = account.balance ~/ daily;
  if (days > 3) return null;
  return Suggestion(
    kind: SuggestionKind.balanceDays,
    reason: l10n.suggestLastsDays(days),
    body: FigureBody(name: l10n.suggestCardBalance, figure: yuan(account.balance).replaceAll('¥', ''), unit: l10n.suggestYuan),
    urgency: 0.85,
    open: (_, nav) async => nav.openCard(),
    refresh: [cardAccountProvider],
  );
}

/// 形势与政策讲座、研讨，毕业各要 80 分。
const currentAffairsNeeded = 80;
const _lecture = ActivityKind(3, ActivityType.currentAffairsLecture);
const _seminar = ActivityKind(3, ActivityType.currentAffairsSeminar);

Suggestion? activityRule(
  ScoreBreakdown? scores,
  List<ActivitySummary>? upcoming,
  Set<int> fresh,
  L10n l10n,
  String locale,
) {
  if (scores == null || upcoming == null) return null;
  for (final (kind, label) in [(_lecture, l10n.suggestLecture), (_seminar, l10n.suggestSeminar)]) {
    final missing = currentAffairsNeeded - scores.pointsOf(kind);
    if (missing <= 0) continue;
    final next = upcoming.where((a) => a.type.kind == kind && fresh.contains(a.id)).firstOrNull;
    if (next == null) continue;
    return Suggestion(
      kind: SuggestionKind.activity,
      reason: l10n.suggestPointsShort(label, missing),
      body: TextBody(
        title: next.name,
        fact: [DateFormat('E HH:mm', locale).format(next.begin), if (next.location.isNotEmpty) next.location].join(' · '),
      ),
      urgency: 0.7,
      open: (context, _) => Navigator.of(context)
          .push(MaterialPageRoute<void>(builder: (_) => ActivityPage(id: next.id, name: next.name))),
    );
  }
  return null;
}

// ---------------------------------------------------------------------------
// 收集：先过不花钱的条件，过了才去要数据
// ---------------------------------------------------------------------------

/// 此刻所有出得来的建议（还没打分）。[nowKeys] 是「此刻」正在说的事，那里有的这里不推。
List<Suggestion> candidates(WidgetRef ref, L10n l10n, DateTime now, {required Set<String> nowKeys}) {
  final placed = {for (final s in ref.watch(todayTilesProvider)) ...s.members};
  ref.watch(sourceLedgerProvider);
  final ledger = ref.read(sourceLedgerProvider.notifier);
  final locale = Localizations.localeOf(ref.context).toString();
  T? peek<T>(FutureProvider<T> provider, {Duration? within}) =>
      ledger.inHand(provider, within: within) ? ref.read(provider).value : null;
  final level = ref.watch(accountProvider).value?.current.level;
  final outlook = peek(scheduleOutlookProvider, within: const Duration(hours: 12));
  final names = ref.read(scheduleCoursesProvider).value ?? const {};
  final settings = ref.watch(todaySettingsProvider);
  // 关闭的类别不算，也不为它去取数。
  bool on(SuggestionKind kind) => settings.level(kind) != SuggestLevel.off;
  final found = <Suggestion?>[];

  // 1 空教室：已知在课间空档里才去取。
  if (on(SuggestionKind.freeRooms) && !placed.contains('freeRooms') && level == StudyLevel.undergraduate) {
    if (classGap(outlook, now) case (_, final next)) {
      found.add(freeRoomsRule(next, ref.watch(freeRoomsNowProvider).value, now, l10n));
    }
  }

  // 2 明天第一节。
  if (on(SuggestionKind.firstClass)) found.add(firstClassRule(outlook, now, l10n, names));

  // 3 七天内的考试：考试周前后才去取。
  if (on(SuggestionKind.exams) && !placed.contains('exams')) {
    found.add(examsRule(examsDue(ref, now) ? ref.watch(examsProvider).value : null, now, l10n, locale));
  }

  // 4 新成绩：叠放里放了新成绩磁贴也算放了。
  if (on(SuggestionKind.newGrades) &&
      !placed.contains('newGrades') &&
      (level == StudyLevel.undergraduate || level == StudyLevel.graduate)) {
    found.add(newGradesRule(ref.watch(newGradesProvider).value?.all, l10n, showScores: settings.showScores));
  }

  // 5 食堂、6 付款码：饭点。
  if (on(SuggestionKind.canteen) && atMealTime(now)) {
    // 没有消费记录对上常去的食堂时，按设置里的校区推。
    final campus = ref.watch(canteenCampusProvider(settings.campus)).value;
    final usage = ref.read(preferencesProvider).getString(UsageKeys.canteen);
    final quietest = campus == null || campus.places.isEmpty
        ? null
        : campus.places.reduce((a, b) => b.current < a.current ? b : a).name;
    final target = usage ?? quietest;
    if (target != null) {
      found.add(canteenRule(ref.watch(canteenFloorsProvider(target)).value,
          usual: usage != null, now: now, l10n: l10n));
    }
  }
  if (on(SuggestionKind.payCode) && !placed.contains('payCode')) found.add(payCodeRule(now, l10n));

  // 7 用水码。
  if (on(SuggestionKind.waterCode) && !placed.contains('waterCode')) found.add(waterCodeRule(now, l10n));

  // 8 余额够几天：余额在手上、又不到 100 元，才去取流水。此刻已经在说余额不足的不推。
  if (on(SuggestionKind.balanceDays) && !placed.contains('balance') && !nowKeys.contains('balance')) {
    final account = peek(cardAccountProvider, within: const Duration(hours: 3));
    if (account != null && account.balance < 10000) {
      final month = thisMonth();
      final trades = [
        ...?ref.watch(monthTradesProvider((month, TradeKind.all))).value,
        // 月初几天，最近 7 天跨到上个月。
        if (now.day <= 7) ...?ref.watch(monthTradesProvider((DateTime(month.year, month.month - 1), TradeKind.all))).value,
      ];
      found.add(balanceDaysRule(account, trades, now, l10n));
    }
  }

  // 9 新活动：本科身份。活动列表与积分一天最多查一次，查过的日子记在本机。
  if (on(SuggestionKind.activity) && level == StudyLevel.undergraduate) {
    final prefs = ref.read(preferencesProvider);
    final today = DateFormat('yyyy-MM-dd').format(now);
    final checkedToday = prefs.getString(UsageKeys.activitiesChecked) == today;
    final scores = checkedToday ? peek(scoreBreakdownProvider) : ref.watch(scoreBreakdownProvider).value;
    final short = scores != null &&
        (scores.pointsOf(_lecture) < currentAffairsNeeded || scores.pointsOf(_seminar) < currentAffairsNeeded);
    if (short) {
      final upcoming = checkedToday ? peek(upcomingActivitiesProvider) : ref.watch(upcomingActivitiesProvider).value;
      found.add(activityRule(scores, upcoming, freshActivities(prefs, now), l10n, locale));
    }
  }

  return found.nonNulls.toList();
}

/// 见过的活动里，三天内第一次见到的那些。第一次记录时把当时有的都当作旧的。
Set<int> freshActivities(SharedPreferencesWithCache prefs, DateTime now) {
  final saved = prefs.getString(UsageKeys.activitiesSeen);
  if (saved == null) return const {};
  final map = jsonDecode(saved);
  if (map is! Map<String, dynamic>) throw FormatException('存的见过的活动不是对象：$saved');
  return {
    for (final MapEntry(:key, :value) in map.entries)
      if (value is int && value > 0 && now.difference(DateTime.fromMillisecondsSinceEpoch(value)) < const Duration(days: 3))
        int.parse(key),
  };
}

/// 这次取到的活动记进「见过的」：新出现的记下今天，第一次记录时全部记成旧的（0）。
Future<void> rememberActivities(SharedPreferencesWithCache prefs, List<ActivitySummary> upcoming, DateTime now) async {
  final saved = prefs.getString(UsageKeys.activitiesSeen);
  final first = saved == null;
  final map = first ? <String, dynamic>{} : jsonDecode(saved) as Map<String, dynamic>;
  var changed = false;
  for (final a in upcoming) {
    if (map.containsKey('${a.id}')) continue;
    map['${a.id}'] = first ? 0 : now.millisecondsSinceEpoch;
    changed = true;
  }
  // 结束了的不再留着。
  final ids = {for (final a in upcoming) '${a.id}'};
  final before = map.length;
  map.removeWhere((k, _) => !ids.contains(k));
  if (changed || first || map.length != before) await prefs.setString(UsageKeys.activitiesSeen, jsonEncode(map));
  final today = DateFormat('yyyy-MM-dd').format(now);
  if (prefs.getString(UsageKeys.activitiesChecked) != today) await prefs.setString(UsageKeys.activitiesChecked, today);
}
