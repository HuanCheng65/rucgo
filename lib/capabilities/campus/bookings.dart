/// 图书馆、教室等预约平台：找场馆、查房间、预约、取消。成长空间是另一个系统，见 spaces.dart。
///
/// 场馆、空间类型、房间的标识只在各自的部署里唯一，对外拼成 `站点:场馆:类型:房间`，应用
/// 当成不透明的编号用。约之前按编号从学校现取一遍：名字、规则、占用都以学校此刻给的为准。
library;

import '../../state/booking.dart';
import '../../state/campus_actions.dart';
import '../../state/dependencies.dart';
import '../../systems/booking/booking.dart';
import '../../systems/booking/booking_site.dart';
import '../../systems/booking/booking_repository.dart';
import '../capability.dart';
import 'common.dart';

/// 不分校区的那份部署归入的校区，与界面上的校区名一致。
const _mainCampus = '中关村校区';

typedef _Plan = ({
  Room room,
  DateTime date,
  Duration from,
  Duration to,
  UseType purpose,
  List<BookingUser> participants,
  Map<String, String> extras,

  /// 确认卡上写的：栏目名与填的内容。
  List<(String, String)> filled,
});

String _venueId(Venue v) => '${v.site.system.id.name}:${v.id}';
String _typeId(RoomType t) => '${_venueId(t.venue)}:${t.id}';
String _roomId(Room r) => '${_typeId(r.type)}:${r.id}';

List<Capability> bookingCapabilities(CampusData data) {
  Future<BookingRepository> repo() => data.read(bookingRepositoryProvider);

  List<String> parts(String id, int count) {
    final p = id.split(':');
    if (p.length != count) throw invalid('编号 $id 不对，要用查到的编号');
    return p;
  }

  Future<Venue> venue(String id) async {
    parts(id, 2);
    final catalog = await data.get(spaceCatalogProvider(_mainCampus).future);
    return catalog.campuses.expand((c) => c.venues).where((v) => _venueId(v) == id).firstOrNull ??
        (throw invalid('没有场馆 $id'));
  }

  Future<RoomType> type(String id) async {
    final p = parts(id, 3);
    final types = await data.get(roomTypesProvider(await venue('${p[0]}:${p[1]}')).future);
    return types.where((t) => _typeId(t) == id).firstOrNull ?? (throw invalid('没有空间类型 $id'));
  }

  // 占用情况现取：从查到到下单，可能已经被约走一段。
  Future<Room> room(String id, DateTime date) async {
    final p = parts(id, 4);
    final rooms = await (await repo()).rooms(type: await type('${p[0]}:${p[1]}:${p[2]}'), date: date);
    return rooms.where((r) => _roomId(r) == id).firstOrNull ?? (throw refused('这间房当天不开放预约'));
  }

  Future<BookingUser> person(BookingSite site, String number) async {
    final r = await repo();
    final found = [for (final u in await r.searchUsers(site, number)) if (u.username == number) u];
    if (found.length != 1) throw invalid('找不到学号或工号为 $number 的人');
    return r.verifyUser(site, found.single);
  }

  Future<_Plan> plan(Map<String, Object?> a) async {
    final date = dateArg(a, 'date', () => throw invalid('缺少参数 date'));
    final from = timeArg(a, 'from'), to = timeArg(a, 'to');
    final purposeId = a.need<String>('purpose');
    final numbers = textsArg(a, 'participants').toSet();
    final given = objectArg(a, 'extras');
    final target = await room(a.need<String>('room'), date);

    final free = target.availability;
    final slice = free.slice.inMinutes;
    if (to <= from) throw invalid('to 要晚于 from');
    if (slice > 0 && ((from - free.opensAt).inMinutes % slice != 0 || (to - free.opensAt).inMinutes % slice != 0)) {
      throw invalid('起止时间要按 $slice 分钟一格，从 ${hm(free.opensAt)} 起算');
    }
    final policy = target.policy;
    if (to - from < policy.minDuration || to - from > policy.maxDuration) {
      throw invalid('这间房一次可预约 ${policy.minDuration.inMinutes}–${policy.maxDuration.inMinutes} 分钟');
    }
    final people = numbers.length + 1;
    if (people < policy.minUsers || people > policy.maxUsers) {
      throw invalid('这间房需 ${policy.minUsers}–${policy.maxUsers} 人（含本人），现在是 $people 人');
    }
    if (from < free.opensAt || to > free.closesAt || !free.isFree(from, to)) throw refused('该时段不可预约');

    final r = await repo();
    final fields = await r.extraFields(target);
    final extras = <String, String>{};
    final filled = <(String, String)>[];
    for (final f in fields) {
      if (f.kind == ExtraFieldKind.unsupported) {
        throw CapabilityError(CapabilityError.notAvailable, '这间房要另填「${f.label}」，只能在 RUCGo 的空间预约里办');
      }
      final value = '${given[f.field] ?? ''}'.trim();
      if (value.isNotEmpty) {
        extras[f.field] = value;
        filled.add((f.label, value));
      } else if (f.required) {
        throw invalid('extras 里缺少必填的 ${f.field}（${f.label}）');
      }
    }
    final purpose = (await r.useTypes(target.site)).where((u) => u.id == purposeId).firstOrNull ??
        (throw invalid('没有用途 $purposeId，可选的见 space.form.get'));
    return (
      room: target,
      date: date,
      from: from,
      to: to,
      purpose: purpose,
      participants: [for (final n in numbers) await person(target.site, n)],
      extras: extras,
      filled: filled,
    );
  }

  Future<Reservation> reservation(Map<String, Object?> a) async {
    final id = a.need<String>('id');
    final r = await repo();
    final found = [
      for (final site in bookingSites)
        for (final x in await r.reservations(site)) if (x.id == id) x,
    ];
    if (found.length != 1) throw invalid('最近的预约里没有这一条');
    if (!found.single.active) throw refused('这条预约不能取消（${found.single.statusText}）');
    return found.single;
  }

  return [
    Capability(
      name: 'space.venues.list',
      version: 1,
      consequence: Consequence.read,
      scope: 'spaces:read',
      description: '图书馆、教室等预约平台的场馆：[{id, name, campus, opensAt, closesAt}]，时刻是 HH:mm。成长空间见 spaces.rooms。',
      run: (caller, a) => school(() async => [
            for (final c in (await data.get(spaceCatalogProvider(_mainCampus).future)).campuses)
              for (final v in c.venues)
                {'id': _venueId(v), 'name': v.name, 'campus': c.name, 'opensAt': hm(v.opensAt), 'closesAt': hm(v.closesAt)},
          ]),
    ),
    Capability(
      name: 'space.types.list',
      version: 1,
      consequence: Consequence.read,
      scope: 'spaces:read',
      description: '一处场馆 {venue} 的空间类型：[{id, name}]，如小组学习室、静音舱。',
      run: (caller, a) {
        final id = a.need<String>('venue');
        return school(() async => [
              for (final t in await data.get(roomTypesProvider(await venue(id)).future)) {'id': _typeId(t), 'name': t.name},
            ]);
      },
    ),
    Capability(
      name: 'space.dates.list',
      version: 1,
      consequence: Consequence.read,
      scope: 'spaces:read',
      description: '一类空间 {type} 现在能约哪几天：[YYYY-MM-DD]。',
      run: (caller, a) {
        final id = a.need<String>('type');
        return school(() async => [for (final d in await data.get(openDatesProvider(await type(id)).future)) ymd(d)]);
      },
    ),
    Capability(
      name: 'space.rooms.list',
      version: 1,
      consequence: Consequence.read,
      scope: 'spaces:read',
      description: '一类空间某天的房间 {type, date}：[{id, name, address, capacity, minPeople, maxPeople, minMinutes, '
          'maxMinutes, opensAt, closesAt, stepMinutes, busy: [{from, to}]}]。busy 是不能约的时段（已过去的也在里面），'
          '起止时间要从 opensAt 起按 stepMinutes 对齐，人数含本人。',
      run: (caller, a) {
        final id = a.need<String>('type');
        final date = dateArg(a, 'date', today);
        return school(() async => [
              for (final r in await (await repo()).rooms(type: await type(id), date: date))
                {
                  'id': _roomId(r),
                  'name': r.name,
                  'address': r.address,
                  'capacity': r.capacity,
                  'minPeople': r.policy.minUsers,
                  'maxPeople': r.policy.maxUsers,
                  'minMinutes': r.policy.minDuration.inMinutes,
                  'maxMinutes': r.policy.maxDuration.inMinutes,
                  'opensAt': hm(r.availability.opensAt),
                  'closesAt': hm(r.availability.closesAt),
                  'stepMinutes': r.availability.slice.inMinutes,
                  'busy': [
                    for (final b in r.availability.blocked) {'from': hm(b.from), 'to': hm(b.to)},
                  ],
                },
            ]);
      },
    ),
    Capability(
      name: 'space.form.get',
      version: 1,
      consequence: Consequence.read,
      scope: 'spaces:read',
      description: '约一间房要填什么 {room, date}：{purposes: [{id, name}], fields: [{field, label, required, multiline}], '
          'supported}。purposes 是可选的用途（必选一个），fields 是另填的栏；supported 为 false 的只能在 RUCGo 的空间预约里办。',
      run: (caller, a) {
        final id = a.need<String>('room');
        final date = dateArg(a, 'date', today);
        return school(() async {
          final target = await room(id, date);
          final r = await repo();
          final fields = await r.extraFields(target);
          return {
            'purposes': [
              for (final u in await r.useTypes(target.site)) {'id': u.id, 'name': u.name},
            ],
            'fields': [
              for (final f in fields)
                {'field': f.field, 'label': f.label, 'required': f.required, 'multiline': f.kind == ExtraFieldKind.paragraph},
            ],
            'supported': fields.every((f) => f.kind != ExtraFieldKind.unsupported),
          };
        });
      },
    ),
    Capability(
      name: 'space.book',
      version: 1,
      consequence: Consequence.reversible,
      scope: 'spaces:book',
      verb: '预约',
      description: '约图书馆、教室等平台的一间房 {room, date, from, to, purpose, participants, extras}，用户在确认卡上点头才约。'
          'from、to 是 HH:mm；purpose 是用途的 id；participants 是同行人的学号或工号（不含本人）；'
          'extras 按 space.form.get 的 field 给。被约走、超出次数等报 school_error，message 是学校的原话。',
      summarize: (a) => school(() async {
        final p = await plan(a);
        return [
          '预约 ${p.room.type.venue.name} ${p.room.name}',
          '${dayText(p.date)} ${hm(p.from)}–${hm(p.to)}',
          '用途：${p.purpose.name}',
          if (p.participants.isNotEmpty) '同行：${[for (final u in p.participants) '${u.fullName}（${u.username}）'].join('、')}',
          for (final (label, value) in p.filled) '$label：${clip(value)}',
        ].join('\n');
      }),
      run: (caller, a) async {
        final p = await school(() => plan(a));
        final actions = await data.read(campusActionsProvider);
        await data.change(
          () => actions.bookRoom(
            room: p.room,
            date: p.date,
            from: p.from,
            to: p.to,
            useTypeId: p.purpose.id,
            participants: p.participants,
            extras: p.extras,
          ),
        );
        return null;
      },
    ),
    Capability(
      name: 'space.bookings.cancel',
      version: 1,
      consequence: Consequence.irreversible,
      scope: 'spaces:book',
      verb: '取消预约',
      destructive: true,
      description: '取消一条图书馆、教室等平台的预约 {id}（id 来自 space.bookings.list，active 为 true 的才能取消），'
          '用户在确认卡上点头才取消。',
      summarize: (a) => school(() async {
        final x = await reservation(a);
        return '取消 ${x.roomName} 的预约，${dayText(x.date)} ${hm(x.from)}–${hm(x.to)}。取消后时段释放。';
      }),
      run: (caller, a) async {
        final x = await school(() => reservation(a));
        final actions = await data.read(campusActionsProvider);
        await data.change(() => actions.cancelReservation(x));
        return null;
      },
    ),
  ];
}
