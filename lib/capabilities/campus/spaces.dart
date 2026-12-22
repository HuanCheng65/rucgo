/// 成长空间（学生社区宿舍楼里的研讨室、活动室）：查房间、查时段、约、看自己的预约。
///
/// 直接用学校系统层的 [ReserveRepository]（办事大厅预约模块），不经 Remi 的工具。
library;

import 'package:dio/dio.dart';

import '../../net/http_client.dart';
import '../../systems/reserve/reserve.dart';
import '../../systems/reserve/reserve_repository.dart';
import '../capability.dart';

/// 成长空间所在的预约大厅。
const communityHallId = 3;

/// 一次最多查几天的时段：服务端一次给一段日期，再长就是浪费。
const _maxDays = 14;

/// [changed] 在约成、取消之后调（不论成败），让 App 各页面重取预约。
List<Capability> spaceCapabilities(Future<ReserveRepository> Function() repository, {Future<void> Function()? changed}) {
  Future<T> school<T>(Future<T> Function(ReserveRepository r) run) async {
    try {
      return await run(await repository());
    } on CapabilityError {
      rethrow;
    } on SessionExpired catch (e) {
      throw CapabilityError(CapabilityError.notSignedIn, '$e');
    } on AccessDenied catch (e) {
      throw CapabilityError(CapabilityError.notAvailable, e.reason);
    } on SystemClosed catch (e) {
      throw CapabilityError(CapabilityError.schoolError, e.message);
    } on ReserveRejected catch (e) {
      throw CapabilityError(CapabilityError.schoolError, e.message);
    } on DioException catch (e) {
      throw CapabilityError(CapabilityError.schoolError, e.message ?? '连不上办事大厅');
    } on FormatException catch (e) {
      throw CapabilityError(CapabilityError.schoolError, '办事大厅的回话读不懂：${e.message}');
    }
  }

  DateTime day(String key, Map<String, Object?> a) {
    final text = a.need<String>(key);
    final d = DateTime.tryParse(text);
    if (d == null) throw CapabilityError(CapabilityError.invalid, '$key 要是 YYYY-MM-DD');
    return DateTime(d.year, d.month, d.day);
  }

  // 办一件会改预约的事，办完让各页面重取。
  Future<T> change<T>(Future<T> Function() run) async {
    try {
      return await run();
    } finally {
      await changed?.call();
    }
  }

  Future<ReserveOrder> order(ReserveRepository r, Map<String, Object?> a) async {
    final id = a.need<num>('id').toInt();
    final found = (await r.orders()).where((o) => o.id == id).firstOrNull;
    if (found == null) throw const CapabilityError(CapabilityError.invalid, '最近的预约里没有这一条');
    if (!found.cancellable) {
      throw CapabilityError(CapabilityError.schoolError, '这条预约不能取消（${found.statusText}）');
    }
    return found;
  }

  List<int> times(Map<String, Object?> a) {
    final raw = a['times'];
    if (raw is! List || raw.isEmpty || raw.any((t) => t is! num)) {
      throw const CapabilityError(CapabilityError.invalid, 'times 要是时段编号的数组');
    }
    return [for (final t in raw) (t as num).toInt()];
  }

  // 约之前按服务端的时段表核对一遍：编号得是那天真有的、此刻还能约的。
  Future<(ReserveResourceDetail, List<ReserveSlot>)> check(ReserveRepository r, Map<String, Object?> a) async {
    final room = a.need<num>('room').toInt();
    final date = day('date', a);
    final wanted = times(a);
    final detail = await r.resource(room);
    final slots = (await r.availability(resourceId: room, from: date, to: date))[date] ?? const [];
    final picked = [for (final s in slots) if (wanted.contains(s.timeId)) s];
    if (picked.length != wanted.length) {
      throw const CapabilityError(CapabilityError.invalid, '当天没有所选时段');
    }
    if (picked.any((s) => !s.bookable)) {
      throw const CapabilityError(CapabilityError.schoolError, '该时段已被预约');
    }
    return (detail, picked);
  }

  String ymd(DateTime d) => '${d.year}-${_two(d.month)}-${_two(d.day)}';
  String hm(Duration t) => '${_two(t.inHours)}:${_two(t.inMinutes % 60)}';

  return [
    Capability(
      name: 'spaces.rooms',
      version: 1,
      consequence: Consequence.read,
      scope: 'spaces:read',
      description: '成长空间的全部房间：[{id, name, category, campus, building, address, capacity}]。'
          'category 如「小型研讨室」「团体活动室」，可能为 null。',
      run: (caller, a) => school((r) async => [
            for (final x in await r.resources(hallId: communityHallId, date: DateTime.now()))
              {
                'id': x.id,
                'name': x.name,
                'category': x.category,
                'campus': x.campus,
                'building': x.building,
                'address': x.address,
                'capacity': x.capacity,
              },
          ]),
    ),
    Capability(
      name: 'spaces.slots',
      version: 1,
      consequence: Consequence.read,
      scope: 'spaces:read',
      description: '一间房从 from 起 days 天（默认 7，最多 14）的时段：'
          '[{date, time, start, end, free, left, opensOn}]。time 是时段编号（约的时候连着 date 一起给），'
          'start/end 是 HH:mm，free 是此刻能不能约，left 是余量，还没开放的带 opensOn。',
      run: (caller, a) {
        final room = a.need<num>('room').toInt();
        final from = a['from'] == null ? _today() : day('from', a);
        final days = (a.maybe<num>('days') ?? 7).toInt().clamp(1, _maxDays);
        return school((r) async {
          final byDate =
              await r.availability(resourceId: room, from: from, to: from.add(Duration(days: days - 1)));
          return [
            for (final s in byDate.values.expand((l) => l))
              {
                'date': ymd(s.date),
                'time': s.timeId,
                'start': hm(s.from),
                'end': hm(s.to),
                'free': s.bookable,
                'left': s.margin,
                if (s.opensOn case final o?) 'opensOn': ymd(o),
              },
          ];
        });
      },
    ),
    Capability(
      name: 'spaces.book',
      version: 1,
      consequence: Consequence.reversible,
      scope: 'spaces:book',
      verb: '预约',
      description: '约一间房某天的几个时段 {room, date, times}，用户在确认卡上点头才约。'
          '返回 {next}：done 约好了；application 还要交申请表（在 RUCGo 的我的预约里填）；'
          'unfinished 有一条约了没交表的，要先处理。时段被约走、时间冲突等报 school_error，message 是学校的原话。',
      summarize: (a) => school((r) async {
        final (detail, picked) = await check(r, a);
        final d = picked.first.date;
        final span = '${hm(picked.first.from)}–${hm(picked.last.to)}';
        return '预约 ${detail.name}，${d.month}月${d.day}日 $span';
      }),
      run: (caller, a) => school((r) async {
        final (detail, picked) = await check(r, a);
        return switch (await change(() => r.book(detail.id, picked))) {
          ReserveDone() => {'next': 'done'},
          ReserveNeedsApplication(:final appointmentId) => {'next': 'application', 'id': appointmentId},
          ReservePendingApplication() => {'next': 'unfinished'},
        };
      }),
    ),
    Capability(
      name: 'spaces.cancel',
      version: 1,
      consequence: Consequence.irreversible,
      scope: 'spaces:book',
      verb: '取消预约',
      destructive: true,
      description: '取消一条成长空间的预约 {id}（id 来自 spaces.mine，cancellable 为 true 的才能取消），'
          '用户在确认卡上点头才取消。取消的是这一条的全部时段。',
      summarize: (a) => school((r) async {
        final o = await order(r, a);
        return '取消 ${o.resourceName} 的预约，${o.periodText}。取消后时段释放。';
      }),
      run: (caller, a) => school((r) async {
        final o = await order(r, a);
        await change(() => r.cancel(o));
        return null;
      }),
    ),
    Capability(
      name: 'spaces.mine',
      version: 1,
      consequence: Consequence.read,
      scope: 'spaces:read',
      description: '自己最近的成长空间预约：[{id, room, name, address, periods: [{date, start, end}], text, status, cancellable}]。'
          'periods 读不出来时为空，text 是学校给的原话。',
      run: (caller, a) => school((r) async => [
            for (final o in await r.orders())
              {
                'id': o.id,
                'room': o.resourceId,
                'name': o.resourceName,
                'address': o.address,
                'periods': [
                  for (final p in o.periods) {'date': ymd(p.date), 'start': hm(p.from), 'end': hm(p.to)},
                ],
                'text': o.periodText,
                'status': o.statusText,
                'cancellable': o.cancellable,
              },
          ]),
    ),
  ];
}

String _two(int n) => n.toString().padLeft(2, '0');

DateTime _today() {
  final now = DateTime.now();
  return DateTime(now.year, now.month, now.day);
}
