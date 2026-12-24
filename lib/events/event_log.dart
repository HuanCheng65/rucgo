/// 事件与读数：App 后台刷新、前台取数时比出来的新记录，给迷你应用 `on()` 和 Remi 的
/// 自动任务用。
///
/// **事件**是有编号的记录：一条校园卡流水、一条门户通知。编号在每一类里从 1 递增，读的
/// 一方各自记游标（读到第几号），所以谁什么时候来读都不会漏、也不会影响别人。同一条记录
/// 按 key 认，只记一次。一类头一回取到数据时只记下有哪些（起点），不当成新事件：不然
/// 刚装上的应用会一下收到一整月的流水。
///
/// **读数**是随时间变的一个数（宿舍电量、校园卡余额），每次取到记一个点，按取到的时刻
/// 记（盘上的旧快照带着当初的时刻，重复的点只记一次）。不当事件：电量每次都在变，有
/// 意义的是「这几天怎么变」，由读的一方自己算。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// 一条事件。[at] 是记录自己的时间（流水的交易时刻、通知的发布时刻），[foundAt] 是 App
/// 发现它的时刻。
class AppEvent {
  const AppEvent({required this.id, required this.kind, required this.at, required this.foundAt, required this.data});

  final int id;
  final String kind;
  final DateTime at;
  final DateTime foundAt;
  final Map<String, Object?> data;

  Map<String, Object?> toJson() =>
      {'id': id, 'at': at.toIso8601String(), 'foundAt': foundAt.toIso8601String(), 'data': data};

  factory AppEvent.fromJson(String kind, Map<String, dynamic> j) => AppEvent(
        id: j['id'] as int,
        kind: kind,
        at: DateTime.parse(j['at'] as String),
        foundAt: DateTime.parse(j['foundAt'] as String),
        data: (j['data'] as Map).cast<String, Object?>(),
      );
}

/// 要记的一条：[key] 认同一条记录。
typedef EventDraft = ({String key, DateTime at, Map<String, Object?> data});

/// 一件事此刻的状态：[key] 认同一件事（一门课的成绩、一条申请），[state] 是比较用的状态，
/// [data] 是交出去的字段（其中 status 是给人看的状态，变了以后旧的那个放进 was）。
typedef StateDraft = ({String key, String state, Map<String, Object?> data});

/// 现有的几类事件。
abstract final class EventKinds {
  /// 校园卡流水。
  static const cardTrade = 'card.trade';

  /// 门户通知。
  static const notice = 'notice';

  /// 状态类：出了新成绩（或成绩改了）、预约状态变了、办事大厅申请有了进展、报修有了进展。
  /// 没有自己的时间，at 就是发现的时刻。
  static const grade = 'grade';
  static const booking = 'booking';
  static const application = 'application';
  static const repair = 'repair';

  /// 迷你应用添加的待办被完成、恢复、移除。每个应用只读得到自己添加的那些。
  static const todo = 'todo';

  /// 新邮件。由后台查新邮件的那一处写（background/mail_watch.dart），应用只读得到用户允许的邮箱里的。
  static const mail = 'mail';

  /// 课程平台上布置了作业、改了截止，与新课件。每门课第一次见到时只当起点。
  static const homework = 'homework';
  static const courseware = 'courseware';

  static const all = {cardTrade, notice, grade, booking, application, repair};
}

/// 现有的读数。
abstract final class Readings {
  /// 校园卡余额，单位分。
  static const cardBalance = 'card.balance';

  /// 宿舍剩余电量，单位度。
  static const dormPower = 'dorm.power';

  static const all = {cardBalance, dormPower};
}

/// 筛选：每个字段一个条件，都满足才算。条件是一个值（相等）、{contains: 词或词的列表}
/// （字符串含其中任一个）、{min, max}（数值范围，含两端）。
bool eventMatches(Map<String, Object?> data, Map<String, Object?>? filter) {
  if (filter == null) return true;
  for (final MapEntry(:key, value: want) in filter.entries) {
    final have = data[key];
    switch (want) {
      case {'contains': final Object words}:
        final list = words is List ? words.map((w) => '$w') : ['$words'];
        if (have is! String || !list.any(have.contains)) return false;
      case final Map<String, Object?> range when range.keys.every((k) => k == 'min' || k == 'max'):
        if (have is! num) return false;
        if (range['min'] case final num min when have < min) return false;
        if (range['max'] case final num max when have > max) return false;
      case final Map<Object?, Object?> _:
        throw FormatException('$key 的条件只能是一个值、{contains}、{min, max}');
      default:
        if (have != want) return false;
    }
  }
  return true;
}

/// 事件与读数的本机存储，`<应用支持目录>/events/`。
///
/// 同一时刻只有一方在刷新（后台取数在界面开着时交给界面，见 background/worker.dart），
/// 所以不跨 isolate 加锁；同一 isolate 里的写排队。
class EventLog {
  EventLog(this._root, {DateTime Function()? now}) : _now = now ?? DateTime.now;

  final Future<Directory> Function() _root;
  final DateTime Function() _now;

  /// 这份记录用的时钟（测试里换掉）。按「最近几天」读时从它算起。
  DateTime get now => _now();

  /// 事件留多久、每类最多留几条。
  static const keepEvents = Duration(days: 60);
  static const maxEvents = 1000;

  /// 读数留多久。
  static const keepReadings = Duration(days: 180);

  Future<void> _queue = Future.value();

  Future<T> _serial<T>(Future<T> Function() job) {
    final run = _queue.then((_) => job());
    _queue = run.then((_) {}, onError: (_) {});
    return run;
  }

  Future<File> _file(String dir, String name) async {
    final d = Directory('${(await _root()).path}/$dir');
    await d.create(recursive: true);
    return File('${d.path}/$name.json');
  }

  Future<Map<String, dynamic>?> _read(File f) async {
    if (!await f.exists()) return null;
    try {
      return jsonDecode(await f.readAsString()) as Map<String, dynamic>;
    } on FormatException {
      return null;
    }
  }

  Future<void> _write(File f, Object json) async {
    final tmp = File('${f.path}.tmp');
    await tmp.writeAsString(jsonEncode(json));
    await tmp.rename(f.path);
  }

  /// 记下 [drafts] 里没见过的，返回新事件。这一类头一回记时只当起点，返回空；[news] 是已经知道都是
  /// 新发生的，头一回也算。[group] 是 [drafts] 属于哪一组（一门课），每组各有各的头一回。
  Future<List<AppEvent>> add(String kind, Iterable<EventDraft> drafts, {bool news = false, String? group}) => _serial(() async {
        final f = await _file('events', kind);
        final old = await _read(f);
        final now = _now();
        final stamp = now.millisecondsSinceEpoch;
        final cut = now.subtract(keepEvents).millisecondsSinceEpoch;
        // 每条上次见到的时刻。还列着的一直记得，列表里没有了的过一阵才忘：不然老的会被当成新的。
        final keys = <String, int>{
          for (final MapEntry(:key, :value) in ((old?['keys'] as Map?) ?? const {}).entries) '$key': value as int,
        };
        final (:first, :groups) = _groups(old, group);
        var changed = first;
        var next = old?['next'] as int? ?? 1;
        final items = [
          for (final j in (old?['items'] as List?) ?? const []) AppEvent.fromJson(kind, j as Map<String, dynamic>),
        ];
        final fresh = <AppEvent>[];
        final sorted = [...drafts]..sort((a, b) => a.at.compareTo(b.at));
        for (final d in sorted) {
          final seen = keys[d.key];
          if (seen == null || stamp - seen > _refresh.inMilliseconds) {
            keys[d.key] = stamp;
            changed = true;
          }
          if (seen != null || first && !news) continue;
          fresh.add(AppEvent(id: next++, kind: kind, at: d.at, foundAt: now, data: d.data));
        }
        if (!changed) return const [];
        final kept = [
          for (final e in [...items, ...fresh])
            if (e.foundAt.millisecondsSinceEpoch >= cut) e,
        ];
        await _write(f, {
          'next': next,
          'keys': {
            for (final MapEntry(:key, :value) in keys.entries)
              if (value >= cut) key: value,
          },
          'groups': ?groups,
          'items': [for (final e in kept.skip(kept.length > maxEvents ? kept.length - maxEvents : 0)) e.toJson()],
        });
        return fresh;
      });

  /// 状态类：与上次看到的比，新出现的、状态变了的记成事件（data 里加 was：变之前给人看
  /// 的状态，新出现的为 null）。这次没出现的不算没了（列表可能只取了一页），留着它上次的
  /// 状态。头一回只当起点；[group] 同 [add]。
  Future<List<AppEvent>> changes(String kind, Iterable<StateDraft> drafts, {String? group}) => _serial(() async {
        final f = await _file('events', kind);
        final old = await _read(f);
        final now = _now();
        final cut = now.subtract(keepEvents).millisecondsSinceEpoch;
        final forget = now.subtract(keepReadings).millisecondsSinceEpoch;
        final states = <String, List<Object?>>{
          for (final MapEntry(:key, :value) in ((old?['states'] as Map?) ?? const {}).entries) '$key': value as List,
        };
        final (:first, :groups) = _groups(old, group);
        var next = old?['next'] as int? ?? 1;
        final fresh = <AppEvent>[];
        for (final d in drafts) {
          final seen = states[d.key];
          states[d.key] = [d.state, d.data['status'] ?? d.state, now.millisecondsSinceEpoch];
          if (first || (seen != null && seen[0] == d.state)) continue;
          fresh.add(AppEvent(id: next++, kind: kind, at: now, foundAt: now, data: {...d.data, 'was': seen?[1]}));
        }
        final kept = [
          for (final j in (old?['items'] as List?) ?? const [])
            if (AppEvent.fromJson(kind, j as Map<String, dynamic>) case final e when e.foundAt.millisecondsSinceEpoch >= cut) e,
          ...fresh,
        ];
        await _write(f, {
          'next': next,
          'states': {
            for (final MapEntry(:key, :value) in states.entries)
              if ((value[2]! as int) >= forget) key: value,
          },
          'groups': ?groups,
          'items': [for (final e in kept.skip(kept.length > maxEvents ? kept.length - maxEvents : 0)) e.toJson()],
        });
        return fresh;
      });

  /// 还列着的一条，隔多久重记一次见到的时刻。
  static const _refresh = Duration(days: 1);

  /// 是不是头一回，以及见过的各组。
  static ({bool first, List<Object?>? groups}) _groups(Map<String, dynamic>? old, String? group) {
    final known = old?['groups'] as List?;
    if (group == null) return (first: old == null, groups: known);
    final first = !(known?.contains(group) ?? false);
    return (first: first, groups: [...?known, if (first) group]);
  }

  /// 编号大于 [after] 的事件（满足 [filter] 的），最多 [limit] 条，按编号排。[latest] 是这一类
  /// 现在的最大编号：没给 [after] 时只回它（从现在起读），读的一方存成游标。
  Future<({List<AppEvent> events, int latest})> after(String kind, int? after,
      {Map<String, Object?>? filter, int limit = 100}) async {
    final old = await _read(await _file('events', kind));
    final latest = (old?['next'] as int? ?? 1) - 1;
    if (after == null || old == null) return (events: const <AppEvent>[], latest: latest);
    final events = <AppEvent>[];
    for (final j in (old['items'] as List)) {
      final e = AppEvent.fromJson(kind, j as Map<String, dynamic>);
      if (e.id <= after || !eventMatches(e.data, filter)) continue;
      events.add(e);
      if (events.length >= limit) break;
    }
    return (events: events, latest: latest);
  }

  /// 去掉 [kind] 里满足 [test] 的，编号照旧往下排。
  Future<void> removeWhere(String kind, bool Function(Map<String, Object?> data) test) => _serial(() async {
        final f = await _file('events', kind);
        final old = await _read(f);
        if (old == null) return;
        await _write(f, {
          ...old,
          'items': [
            for (final j in (old['items'] as List?) ?? const [])
              if (!test(((j as Map)['data'] as Map).cast<String, Object?>())) j,
          ],
        });
      });

  /// 这一类现在的最大编号。
  Future<int> latest(String kind) async => (await after(kind, null)).latest;

  /// 记一个读数点。同一时刻已有就不记。
  Future<void> record(String name, DateTime at, num value) => _serial(() async {
        final f = await _file('readings', name);
        final old = await _read(f);
        final ms = at.millisecondsSinceEpoch;
        final cut = _now().subtract(keepReadings).millisecondsSinceEpoch;
        final points = [
          for (final p in (old?['points'] as List?) ?? const [])
            if ((p as List)[0] as int >= cut) (p[0] as int, p[1] as num),
        ];
        if (points.any((p) => p.$1 == ms)) return;
        points
          ..add((ms, value))
          ..sort((a, b) => a.$1.compareTo(b.$1));
        await _write(f, {
          'points': [for (final p in points) [p.$1, p.$2]],
        });
      });

  /// [since] 以来的读数点，按时间排。
  Future<List<({DateTime at, num value})>> history(String name, {DateTime? since}) async {
    final old = await _read(await _file('readings', name));
    final from = since?.millisecondsSinceEpoch ?? 0;
    return [
      for (final p in (old?['points'] as List?) ?? const [])
        if ((p as List)[0] as int >= from) (at: DateTime.fromMillisecondsSinceEpoch(p[0] as int), value: p[1] as num),
    ];
  }

  /// 小记事（如上次看到的最后一笔流水时间），与事件放在一处。
  Future<String?> mark(String key) async => (await _read(await _file('events', '_marks')))?[key] as String?;

  Future<void> setMark(String key, String value) => _serial(() async {
        final f = await _file('events', '_marks');
        await _write(f, {...?await _read(f), key: value});
      });
}

/// 全 App 一份，与能力层的存储放在同一个支持目录下。
final appEventLog = EventLog(() async => Directory((await getApplicationSupportDirectory()).path));
