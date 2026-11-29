/// 体育场馆的人流：闸机计数的进出人次。
///
/// 来源是 cgyy 的 `/api/handler/monitor_site?siteId=…`（数据中心「体育场馆流量」
/// 看板用的那个），**不需要登录，只要签名**。41 个场地里只有装了闸机的 5 个有数，
/// 其余的各项全是 null，见 [trafficSites]。
library;

import '../json.dart';

/// 装了闸机计数的场地，按此刻最常有人问的排。2026-11-30 逐个场地实测：只有这 5 个
/// 有数据，都在中关村。名字是学校系统里的场地名。
///
/// 写死而不是每次把 41 个场地都问一遍：没装闸机的场地永远是空的，为了确认这一点
/// 每次多打 36 个请求不值得。学校新装了闸机再加一行。
const trafficSites = [
  TrafficSite(id: 22, name: '健身房', venue: '世纪馆'),
  TrafficSite(id: 6, name: '泳池', venue: '游泳馆'),
  TrafficSite(id: 24, name: '二层操房', venue: '世纪馆'),
  TrafficSite(id: 25, name: '精品瑜伽室', venue: '世纪馆'),
  TrafficSite(id: 23, name: '动感单车室', venue: '世纪馆'),
];

class TrafficSite {
  const TrafficSite({required this.id, required this.name, required this.venue});

  /// 场地标识，即场地清单里的 `id`。
  final int id;
  final String name;
  final String venue;
}

/// 某一段时间里的进出人次。
class TrafficCount {
  const TrafficCount({required this.inNum, required this.outNum});

  final int inNum;
  final int outNum;
}

/// 一个场地此刻的人流。
class SiteTraffic {
  const SiteTraffic({
    required this.site,
    required this.inside,
    required this.today,
    required this.hours,
    required this.days,
  });

  final TrafficSite site;

  /// 此刻在馆人数（今天进的减去出的）。今天还没有人进出时为 null：闭馆、或者开馆
  /// 后还没人来，接口不分这两种。
  final int? inside;

  /// 今天进馆的人次；同样今天还没有记录时为 null。
  final int? today;

  /// 今天逐小时的进出，键是小时（0–23）。没有人进出的小时不在里面。
  final Map<int, TrafficCount> hours;

  /// 最近几天每天的进出，早的在前，键是那一天（零点）。
  final List<(DateTime, TrafficCount)> days;

  /// [now] 是取到数据的时刻，用来把接口里的「星期几」换成具体哪一天。
  factory SiteTraffic.fromJson(TrafficSite site, Map<String, dynamic> body, DateTime now) {
    if (body['code'] != 200) {
      throw FormatException('场馆人流回了 code=${body['code']}：${body['message']}');
    }
    final data = asJsonObject(body['data']);
    TrafficCount count(Map<String, dynamic> row) =>
        TrafficCount(inNum: row['inNum'] as int, outNum: row['outNum'] as int);
    List<Map<String, dynamic>> rows(Object? list) => switch (list) {
          null => const [],
          final List l => [for (final r in l) asJsonObject(r)],
          _ => throw FormatException('场馆人流的列表是 ${list.runtimeType}'),
        };

    final hours = {
      for (final r in rows(data['todayData'])) int.parse('${r['time']}'): count(r),
    };

    // 每天的数按「星期几」给，用的是 Java 的写法：1 是周日，2 是周一……7 是周六；
    // 按日子先后排、连续的几天。夜里实测到的是前 6 天（到昨天为止），白天会不会把今天
    // 也算进来没有见过，所以不假定最后一天是昨天：最后一天落在今天或之前最近的那个
    // 星期几上，往前逐天倒推，每一天的星期都要对得上。
    final week = rows(data['weekData']);
    final today = DateTime(now.year, now.month, now.day);
    int javaWeekday(DateTime d) => d.weekday % 7 + 1; // Dart 的周日是 7，Java 的是 1。
    final days = <(DateTime, TrafficCount)>[];
    if (week.isNotEmpty) {
      final lastWeekday = int.parse('${week.last['time']}');
      var last = today;
      while (javaWeekday(last) != lastWeekday) {
        last = last.subtract(const Duration(days: 1));
      }
      for (final (i, r) in week.indexed) {
        final day = last.subtract(Duration(days: week.length - 1 - i));
        final weekday = int.parse('${r['time']}');
        if (weekday != javaWeekday(day)) {
          throw FormatException('场馆人流第 $i 天标着星期 $weekday，按顺序推算是 ${javaWeekday(day)}：不是连续的几天');
        }
        days.add((day, count(r)));
      }
    }

    return SiteTraffic(
      site: site,
      inside: data['inCount'] as int?,
      today: data['todayCount'] as int?,
      hours: hours,
      days: days,
    );
  }
}
