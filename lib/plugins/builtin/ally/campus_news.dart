/// 学校新发的通知与能报名的活动：取回来，挑出没说过的，写成给模型看的几行。
///
/// 只负责「哪些是新的」；和用户有没有关系、要不要说，由模型对照用户的学院、培养层次与感兴趣的
/// 内容判断。来源是资讯订阅里订的那些，加上门户的通知。
library;

import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../agent/tools/format.dart';
import '../../../state/activities.dart';
import '../../../state/dependencies.dart';
import '../../../state/news.dart';
import '../../../state/sources.dart';
import '../../../systems/activities/activity.dart';
import '../../../systems/news/news.dart';
import '../../../systems/watch.dart' show fingerprint;
import 'settings.dart' show ProactiveInterest;

/// 几天以内发的才算新：有的列表不按日期排，旧的会忽然冒出来；第一次看时也不把整页都当成新的。
const _freshDays = 7;

/// 几天以内开始的活动才提。
const _activityDays = 14;

/// 至多逐个去问几个活动的报名状态。
const _maxActivities = 12;

/// 一次至多交给模型多少条。
const _maxLines = 40;

/// 一条新通知。
class CampusNews {
  const CampusNews({required this.key, required this.title, required this.from, required this.date, this.url});

  final String key;
  final String title;

  /// 发布单位。
  final String from;
  final DateTime date;
  final Uri? url;

  String get line => '${ymd(date)} $from：$title${url == null ? '' : ' $url'}';
}

/// 看过哪些。简报与变化提醒分开记：白天看过、觉得不必打断的，第二天早上的简报还要再看一次。
class Seen {
  const Seen(this._marks);

  factory Seen.decode(String? text) =>
      Seen(text == null ? const {} : (jsonDecode(text) as Map<String, dynamic>).cast<String, int>());

  /// 键的指纹 → 看到哪一步，按看到的先后。只存指纹，标题不落盘。
  final Map<String, int> _marks;

  /// 白天看过了；简报里也看过了。
  static const glanced = 1, briefed = 2;

  /// 只留最近看到的这么多条：[_freshDays] 天以内的早就不止一轮了。
  static const _limit = 800;

  bool before(String key, int step) => (_marks[fingerprint(key)] ?? 0) < step;

  Seen mark(Iterable<String> keys, int step) {
    final next = {..._marks};
    for (final key in keys) {
      final id = fingerprint(key);
      final had = next.remove(id) ?? 0;
      next[id] = had > step ? had : step;
    }
    return Seen({for (final e in next.entries.skip(next.length > _limit ? next.length - _limit : 0)) e.key: e.value});
  }

  String encode() => jsonEncode(_marks);
}

/// [all] 里 [now] 前几天发的、还没到 [step] 的，新的在前。同一篇从几处取到的只留一条。
List<CampusNews> freshNews(Iterable<CampusNews> all, Seen seen, {required int step, required DateTime now}) {
  final from = DateTime(now.year, now.month, now.day - (_freshDays - 1));
  final keys = <String>{};
  return [
    for (final n in all)
      if (!n.date.isBefore(from) && seen.before(n.key, step) && keys.add(n.key)) n,
  ]..sort((a, b) => b.date.compareTo(a.date));
}

/// 还能报名、[now] 之后两周内开始、没说过的活动，近的在前。
List<ActivitySummary> freshActivities(Iterable<ActivitySummary> all, Seen seen, {required DateTime now}) {
  final until = DateTime(now.year, now.month, now.day + _activityDays + 1);
  return [
    for (final a in all)
      if (a.seats == Seats.left &&
          a.begin.isAfter(now) &&
          a.begin.isBefore(until) &&
          seen.before(activityKey(a.id), Seen.briefed))
        a,
  ]..sort((a, b) => a.begin.compareTo(b.begin));
}

/// [a] 可不可能属于 [interests]。活动的类别分得清的在这里定；分不清的（竞赛、交流项目没有单独的类别）
/// 只要选了这几样之一就留下，由模型看名字判断。
bool mayInterest(ActivitySummary a, Set<ProactiveInterest> interests) => interests.any(
  (i) => switch (i) {
    // 奖学金与资助只有通知，没有活动。
    ProactiveInterest.scholarship => false,
    ProactiveInterest.credits => a.awardsPoints,
    ProactiveInterest.policy => a.type.level2 == ActivityType.currentAffairs,
    ProactiveInterest.lecture =>
      a.type.level2 != ActivityType.currentAffairs || a.type.level3 == ActivityType.currentAffairsLecture,
    ProactiveInterest.contest ||
    ProactiveInterest.career ||
    ProactiveInterest.exchange ||
    ProactiveInterest.volunteer ||
    ProactiveInterest.culture ||
    ProactiveInterest.research => a.type.level2 != ActivityType.currentAffairs,
  },
);

String activityKey(int id) => 'activity:$id';

class CampusFeed {
  const CampusFeed(this._ref);

  final Ref _ref;

  /// 订的来源与门户各取第一页。哪一处取不到就少哪一处：学院官网常有连不上的，不能耽误别的。
  Future<List<CampusNews>> news() async {
    final repo = _ref.read(newsRepositoryProvider);
    final catalog = await _ref.read(siteCatalogProvider.future);
    final sources = _ref.read(newsSubscriptionsProvider);
    final names = {for (final s in sources) s.key: s.unit};
    final wechat = [for (final s in sources) if (s.kind == NewsSourceKind.wechat) s];
    final pages = <Future<NewsPage>>[
      for (final s in sources)
        if (s.kind == NewsSourceKind.column)
          repo.columnPage(s, 1)
        else if (s.kind == NewsSourceKind.site)
          if (catalog.channel(s.id) case final channel?) repo.sitePage(channel, channel.first, 1),
      if (wechat.isNotEmpty) repo.wechatPage(wechat, 1),
    ];
    final (lists, notices) = await (Future.wait([for (final p in pages) _orEmpty(_items(p, names))]), _orEmpty(_notices())).wait;
    return [...notices, for (final l in lists) ...l];
  }

  Future<List<CampusNews>> _items(Future<NewsPage> page, Map<String, String> names) async => [
    for (final i in (await page).items)
      CampusNews(key: i.key, title: i.title, from: names[i.source] ?? '学校', date: i.date, url: i.url),
  ];

  /// 门户通知。用户自己看过的不再说。
  Future<List<CampusNews>> _notices() async => [
    for (final n in (await _ref.read(portalRepositoryProvider).notices(rows: 40)).items)
      if (!n.read)
        CampusNews(
          key: n.external == null ? 'notice:${n.id}' : newsKey(n.external!),
          title: n.title,
          from: n.org,
          date: n.publishedAt,
          url: n.external,
        ),
  ];

  /// 能报名、可能属于 [interests] 的活动，和已经报了、明天开始的。一样都没选就不取前一种。
  Future<({List<ActivitySummary> open, List<JoinedActivity> tomorrow})> activities(
    DateTime now, {
    required Set<ProactiveInterest> interests,
  }) async {
    final c = _ref.container;
    final (upcoming, joined) = await (
      interests.isNotEmpty ? _orEmpty(freshOf(c, upcomingActivitiesProvider)) : Future.value(const <ActivitySummary>[]),
      _orEmpty(freshOf(c, joinedActivitiesProvider)),
    ).wait;
    final tomorrow = ymd(DateTime(now.year, now.month, now.day + 1));
    return (open: [for (final a in upcoming) if (mayInterest(a, interests)) a], tomorrow: [for (final a in joined) if (ymd(a.begin) == tomorrow) a]);
  }

  /// [all] 里前几个用户自己真能报上的：列表写着能报的，已经报了的、名额按人群分的，以各活动自己的报名状态为准。
  Future<List<ActivitySummary>> joinable(List<ActivitySummary> all) async {
    final repo = _ref.read(activitiesRepositoryProvider);
    Future<ActivitySummary?> check(ActivitySummary a) async {
      try {
        final state = await repo.registration(a.id);
        // 只剩候补的不推荐。
        return state.action == RegistrationAction.register && !state.label.contains('候补') ? a : null;
      } on Object {
        return null;
      }
    }

    return [for (final a in await Future.wait(all.take(_maxActivities).map(check))) ?a];
  }

  Future<Map<ActivityKind, String>> kinds() async {
    try {
      return await _ref.read(activityTypeNamesProvider.future);
    } on Object {
      return const {};
    }
  }

  static Future<List<T>> _orEmpty<T>(Future<List<T>> list) async {
    try {
      return await list;
    } on Object {
      return const [];
    }
  }
}

/// 交给模型的几行，太多时只写前面的。
List<String> newsLines(List<CampusNews> news) => [for (final n in news.take(_maxLines)) n.line];

List<String> activityLines(List<ActivitySummary> all, Map<ActivityKind, String> kinds) => [
  for (final a in all.take(_maxLines))
    [
      '${ymd(a.begin)}（${weekdayName(a.begin)}）${hm(a.begin)}-${ymd(a.begin) == ymd(a.end) ? '' : '${ymd(a.end)} '}${hm(a.end)}',
      a.name,
      if (a.location.isNotEmpty) a.location,
      ?kinds[a.type.kind],
      if (a.points case final points?) '素拓积分 $points' else if (a.awardsPoints) '有素拓积分',
    ].join('，'),
];
