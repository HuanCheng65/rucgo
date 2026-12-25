import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/actions.dart';
import 'package:rucgo/agent/chat.dart';
import 'package:rucgo/agent/hall_filling.dart';
import 'package:rucgo/agent/hall_history.dart';
import 'package:rucgo/agent/results.dart';
import 'package:rucgo/agent/prompt.dart';
import 'package:rucgo/agent/tool.dart';
import 'package:rucgo/agent/views.dart';
import 'package:rucgo/agent/tools/booking_cancel.dart';
import 'package:rucgo/agent/tools/hall_fill.dart';
import 'package:rucgo/agent/tools/space_book.dart';
import 'package:rucgo/agent/workspace.dart';
import 'package:rucgo/systems/booking/booking.dart';
import 'package:rucgo/systems/booking/booking_site.dart';
import 'package:rucgo/systems/hall/engine.dart';
import 'package:rucgo/systems/hall/form.dart';
import 'package:rucgo/systems/hall/form_draft.dart';
import 'package:rucgo/systems/hall/hall.dart';
import 'package:rucgo/systems/reserve/reserve.dart';

import '../support/hall_engine.dart';
import '../support/hall_forms.dart';
import 'fake_data.dart';

/// 经过执行器跑一次。
/// 经过执行器跑一次。授权设置取上下文里的那份（默认自动办理可撤销的操作）。
Future<ToolRun> _run(AgentTool tool, ToolContext context, Map<String, Object?> raw) =>
    ToolBox([tool], context: context, authorization: testAuthSession(context.auth))
        .run(ToolCall(id: 'c', name: tool.name, arguments: jsonEncode(raw)));

Map<String, dynamic> _json(ToolRun run) => jsonDecode(run.content) as Map<String, dynamic>;

final _venue = Venue(site: librarySite, id: 'v', name: '图书馆', floors: 4, opensAt: const Duration(hours: 8), closesAt: const Duration(hours: 22), order: 0, campusId: '');
final _type = RoomType(venue: _venue, id: 't', name: '研讨间', order: 0);
final _day = DateTime(2026, 12, 1);

Room _room({int minUsers = 1, List<({Duration from, Duration to})> blocked = const []}) => Room(
      type: _type,
      id: 'r1',
      name: 'B301',
      address: '二层',
      floor: '2',
      capacity: 6,
      policy: BookPolicy(minDuration: const Duration(minutes: 30), maxDuration: const Duration(hours: 4), minUsers: minUsers, maxUsers: 6, openDays: 3),
      availability: DayAvailability(date: _day, opensAt: const Duration(hours: 8), closesAt: const Duration(hours: 22), slice: const Duration(minutes: 30), blocked: blocked),
    );

Reservation _reservation(String id, {Duration from = const Duration(hours: 14), Duration to = const Duration(hours: 15)}) => Reservation(
      site: librarySite,
      id: id,
      roomName: 'B301',
      date: _day,
      from: from,
      to: to,
      status: 0,
      statusText: '已预约',
      signText: '',
    );

const _useTypes = (useTypes: [UseType(id: 'u1', name: '学习讨论', order: 0), UseType(id: 'u2', name: '小组作业', order: 1)], extraFields: <ExtraField>[]);

void main() {
  group('space_book', () {
    test('缺起止时刻、人数不够时不下单，说清缺什么', () async {
      var booked = 0;
      final data = FakeData(
        onRooms: (_, _) async => [_room(minUsers: 3)],
        onRoomForm: (_) async => _useTypes,
        onBookRoom: (_, _, _, _, _, _, _) async => booked++,
      );
      final context = contextWith(data);
      final ref = context.refs.put('sp', 'room', RoomLink(_room(minUsers: 3), _day));
      final out = _json(await _run(const SpaceBookTool(), context, {'space': ref, 'date': '2026-12-01'}));
      expect(out['status'], 'incomplete');
      expect(out['missing'], [
        'from：从几点开始',
        'to：到几点结束',
        'participants：本空间需 3 人及以上，还要 2 位参与人的学号或工号',
        // 用途不替用户挑，缺了照样列出来，连同可选的几种。
        'purpose：用途，可选 学习讨论、小组作业',
      ]);
      expect(booked, 0);
    });

    test('必填的自由文本栏没给：missing 写明照用户原话填、可与用途相同；给了就带着下单', () async {
      final sent = <Map<String, String>>[];
      final form = (
        useTypes: const [UseType(id: 'u1', name: '面试', order: 0)],
        extraFields: const [ExtraField(field: 'theme', label: '主题', kind: ExtraFieldKind.line, required: true)],
      );
      final data = FakeData(
        reservationList: () async => const [],
        onRooms: (_, _) async => [_room()],
        onRoomForm: (_) async => form,
        onBookRoom: (_, _, _, _, _, _, extras) async => sent.add(extras),
      );
      final context = contextWith(data);
      final ref = context.refs.put('sp', 'room', RoomLink(_room(), _day));
      final base = {'space': ref, 'date': '2026-12-01', 'from': '14:00', 'to': '15:00', 'purpose': '面试'};
      final out = _json(await _run(const SpaceBookTool(), context, base));
      expect(out['missing'], [SpaceBookTool.missingExtra('主题')]);
      expect(SpaceBookTool.missingExtra('主题'), allOf(contains('自由文本'), contains('直接用原话'), contains('可以与 purpose 相同')));
      expect(sent, isEmpty);
      await _run(const SpaceBookTool(), context, {...base, 'extras': {'主题': '面试'}});
      expect(sent, [{'theme': '面试'}]);
    });

    test('描述：附加栏按用户原话填，可与用途相同，不为更具体而追问', () {
      final d = const SpaceBookTool().description;
      expect(d, contains('extras：按用户的原话填写'));
      expect(d, contains('手机号等用户没有说过的不传'));
      expect(systemPrompt(memory: true), contains('不要为了更具体而追问'));
    });

    test('约下研讨间：约完认出新的那条记录，卡上能撤销，撤销后记一笔', () async {
      final calls = <String>[];
      var records = [_reservation('old', from: const Duration(hours: 9), to: const Duration(hours: 10))];
      final data = FakeData(
        reservationList: () async => records,
        onRooms: (_, _) async => [_room()],
        onRoomForm: (_) async => _useTypes,
        onBookingUser: (site, n) async => BookingUser(username: n, fullName: '同学', id: 'id-$n'),
        onBookRoom: (room, date, from, to, useType, people, extras) async {
          calls.add('book ${room.name} ${from.inHours}-${to.inHours} $useType ${[for (final p in people) p.id]}');
          records = [...records, _reservation('new')];
        },
        onCancelReservation: (r) async => calls.add('cancel ${r.id}'),
      );
      final context = contextWith(data);
      final ref = context.refs.put('sp', 'room', RoomLink(_room(), _day));
      final run = await _run(const SpaceBookTool(), context, {
        'space': ref,
        'date': '2026-12-01',
        'from': '14:00',
        'to': '15:00',
        'participants': ['2023000001'],
        'purpose': '小组作业',
      });
      final out = _json(run);
      expect(out['status'], 'done');
      expect(out['people'], '2 人');
      expect(calls, ['book B301 14-15 u2 [id-2023000001]']);
      final booking = (run.output!.cards.single as SpaceBookedCard).booking;
      expect(booking.canUndo, true);
      CardActed? acted;
      booking.onActed = (a) => acted = a;
      await booking.undo();
      expect(calls.last, 'cancel new');
      expect(booking.state, SpaceBookingState.undone);
      expect(acted?.kind, CardActionKind.undoBooking);
      expect(acted?.modelNote, contains('2026-12-01（周二）14:00-15:00 图书馆 · B301'));
    });

    test('改用途：撤销后按新用途重约同一段，记一笔；重约失败时原预约已放掉，明说', () async {
      final calls = <String>[];
      var records = <Reservation>[];
      var refuse = false;
      final data = FakeData(
        reservationList: () async => records,
        onRooms: (_, _) async => [_room()],
        onRoomForm: (_) async => _useTypes,
        onBookRoom: (room, date, from, to, useType, people, extras) async {
          if (refuse) throw const BookingRejected(message: '该时段已被预约');
          calls.add('book $useType');
          records = [_reservation('n${calls.length}')];
        },
        onCancelReservation: (r) async {
          calls.add('cancel ${r.id}');
          records = [];
        },
      );
      final context = contextWith(data);
      final ref = context.refs.put('sp', 'room', RoomLink(_room(), _day));
      final run = await _run(const SpaceBookTool(), context,
          {'space': ref, 'date': '2026-12-01', 'from': '14:00', 'to': '15:00', 'purpose': '学习讨论'});
      expect(_json(run)['follow_up'], '换一个');
      final booking = (run.output!.cards.single as SpaceBookedCard).booking;
      expect(booking.purpose!.current.name, '学习讨论');
      final acted = <CardActed>[];
      booking.onActed = acted.add;
      await booking.changePurpose(_useTypes.useTypes[1]);
      expect(calls, ['book u1', 'cancel n1', 'book u2']);
      expect(booking.purpose!.current.name, '小组作业');
      expect(booking.canUndo, true);
      expect(acted.single.kind, CardActionKind.changePurpose);

      refuse = true;
      await expectLater(booking.changePurpose(_useTypes.useTypes[0]), throwsA(isA<RebookFailed>()));
      expect(booking.state, SpaceBookingState.undone);
      expect(acted.last.modelNote, contains('重约没有成功'));
    });

    group('换成这间', () {
      Room other({List<({Duration from, Duration to})> blocked = const []}) => Room(
            type: _type,
            id: 'r2',
            name: 'B307',
            address: '三层',
            floor: '3',
            capacity: 6,
            policy: const BookPolicy(minDuration: Duration(minutes: 30), maxDuration: Duration(hours: 4), minUsers: 1, maxUsers: 6, openDays: 3),
            availability: DayAvailability(date: _day, opensAt: const Duration(hours: 8), closesAt: const Duration(hours: 22), slice: const Duration(minutes: 30), blocked: blocked),
          );

      /// 约下 B301 14:00-15:00；B307 同一时段空着，可以换。[overlap] 为假时学校不让
      /// 同一账号同一时段约两条。[b307Taken] 为真时 B307 在约之前就被人约走了。
      Future<(SpaceBooking, SwapTarget, List<String>, ToolRun)> setUp({
        bool overlap = true,
        bool b307Taken = false,
        bool cancelFails = false,
        bool offline = false,
      }) async {
        final calls = <String>[];
        var records = <Reservation>[];
        var serial = 0;
        late ToolContext context;
        final data = FakeData(
          reservationList: () async => records,
          onRooms: (_, _) async => [
            _room(),
            other(blocked: b307Taken ? [(from: const Duration(hours: 14), to: const Duration(hours: 15))] : const []),
          ],
          onRoomForm: (_) async => _useTypes,
          onBookRoom: (room, date, from, to, useType, people, extras) async {
            if (room.id == 'r2' && b307Taken) throw const BookingRejected(message: '该时段已被预约');
            if (room.id == 'r2' && offline) throw StateError('网络断开');
            if (!overlap && records.any((r) => r.from == from)) throw const BookingRejected(message: '同一时段已有预约');
            calls.add('book ${room.name}');
            records = [...records, _reservation('n${++serial}')];
          },
          onCancelReservation: (r) async {
            if (cancelFails) throw const BookingRejected(message: '不能取消');
            calls.add('cancel ${r.id}');
            records = [for (final x in records) if (x.id != r.id) x];
          },
        );
        context = contextWith(data);
        final first = context.refs.put('sp', 'room:r1', RoomLink(_room(), _day));
        final second = context.refs.put('sp', 'room:r2', RoomLink(other(), _day));
        final run = await _run(const SpaceBookTool(), context,
            {'space': first, 'date': '2026-12-01', 'from': '14:00', 'to': '15:00', 'purpose': '学习讨论'});
        final item = run.output!.items[second] as SpaceItem;
        return (item.swapFrom!, item.swap!, calls, run);
      }

      test('约成后给出同一时段还能换的几处，默认写法是预约在前、候选在后', () async {
        final (booking, target, _, run) = await setUp();
        final out = _json(run);
        expect(out['id'], 'bk_1');
        expect(out['view'], '<group refs="bk_1"/>\n<list title="同一时段还可预约" refs="sp_2"/>');
        expect(run.output!.items['bk_1'], isA<BookedItem>());
        expect(target.place, '图书馆 · B307');
        expect(booking.canSwapTo(target), true);
      });

      test('能同时段约两条：先约新的、再撤旧的，卡片换成新的那间', () async {
        final (booking, target, calls, _) = await setUp();
        final acted = <CardActed>[];
        booking.onActed = acted.add;
        await booking.swapTo(target);
        expect(calls, ['book B301', 'book B307', 'cancel n1']);
        expect(booking.slot.place, '图书馆 · B307');
        expect(booking.canUndo, true);
        expect(booking.canSwapTo(target), false);
        expect(acted.single.kind, CardActionKind.swapRoom);
      });

      test('学校不让同时段约两条：新的那间仍空着，就先撤旧的、再约新的', () async {
        final (booking, target, calls, _) = await setUp(overlap: false);
        await booking.swapTo(target);
        expect(calls, ['book B301', 'cancel n1', 'book B307']);
        expect(booking.slot.place, '图书馆 · B307');
        expect(booking.state, SpaceBookingState.booked);
      });

      test('新的那间已被人约走：原样报错，原来那条还在', () async {
        final (booking, target, calls, _) = await setUp(b307Taken: true);
        await expectLater(booking.swapTo(target), throwsA(isA<BookingRejected>()));
        expect(calls, ['book B301']);
        expect(booking.slot.place, '图书馆 · B301');
        expect(booking.canUndo, true);
      });

      test('约新的时出了别的错（不是学校拒绝）：原样报错，不去撤原来那条', () async {
        final (booking, target, calls, _) = await setUp(offline: true);
        await expectLater(booking.swapTo(target), throwsA(isA<StateError>()));
        expect(calls, ['book B301']);
        expect(booking.slot.place, '图书馆 · B301');
        expect(booking.canUndo, true);
      });

      test('新的约上了、旧的撤不掉：两条都在，明说', () async {
        final (booking, target, _, _) = await setUp(cancelFails: true);
        final acted = <CardActed>[];
        booking.onActed = acted.add;
        await expectLater(booking.swapTo(target), throwsA(isA<SwapOldKept>()));
        expect(booking.slot.place, '图书馆 · B307');
        expect(acted.single.modelNote, contains('两条都还在'));
      });
    });

    test('约成了却认不出是哪条：不给撤销，并告诉模型', () async {
      final data = FakeData(
        reservationList: () async => const [],
        onRooms: (_, _) async => [_room()],
        onRoomForm: (_) async => _useTypes,
        onBookRoom: (_, _, _, _, _, _, _) async {},
      );
      final context = contextWith(data);
      final ref = context.refs.put('sp', 'room', RoomLink(_room(), _day));
      final run = await _run(const SpaceBookTool(), context, {'space': ref, 'date': '2026-12-01', 'from': '14:00', 'to': '15:00', 'purpose': '学习讨论'});
      expect(_json(run)['note'], contains('不能撤销'));
      expect((run.output!.cards.single as SpaceBookedCard).booking.canUndo, false);
    });

    test('约成以后取不到记录：照样报约成，只是不给撤销', () async {
      var booked = false;
      final data = FakeData(
        reservationList: () async => booked ? throw const BookingRejected(message: '访问过于频繁 请稍后再试') : const <Reservation>[],
        onRooms: (_, _) async => [_room()],
        onRoomForm: (_) async => _useTypes,
        onBookRoom: (_, _, _, _, _, _, _) async => booked = true,
      );
      final context = contextWith(data);
      final ref = context.refs.put('sp', 'room', RoomLink(_room(), _day));
      final run = await _run(const SpaceBookTool(), context, {'space': ref, 'date': '2026-12-01', 'from': '14:00', 'to': '15:00', 'purpose': '学习讨论'});
      expect(run.failure, isNull);
      expect(_json(run)['status'], 'done');
      expect((run.output!.cards.single as SpaceBookedCard).booking.canUndo, false);
    });

    test('时段已被占、没对齐到格、超出时长都不下单', () async {
      final data = FakeData(
        onRooms: (_, _) async => [_room(blocked: [(from: const Duration(hours: 14), to: const Duration(hours: 15))])],
        onRoomForm: (_) async => _useTypes,
      );
      final context = contextWith(data);
      final ref = context.refs.put('sp', 'room', RoomLink(_room(), _day));
      Future<String> fail(String from, String to) async =>
          (await _run(const SpaceBookTool(), context, {'space': ref, 'date': '2026-12-01', 'from': from, 'to': to, 'purpose': '学习讨论'})).failure!;
      expect(await fail('14:00', '15:00'), contains('不可预约'));
      expect(await fail('16:10', '17:00'), contains('对齐'));
      expect(await fail('09:00', '17:00'), contains('30–240 分钟'));
    });

    test('成长空间：按整段时段约，约完认出新的那一单', () async {
      List<ReserveSlot>? sent;
      var orders = <ReserveOrder>[];
      ReserveSlot slot(int id, int h) => ReserveSlot(timeId: id, date: _day, label: '$h:00-${h + 1}:00', from: Duration(hours: h), to: Duration(hours: h + 1), status: 1, margin: 1, total: 1, opensOn: null);
      final data = FakeData(
        onCommunityDetail: (_) async => _detail(),
        onSlots: (_, _) async => [slot(1, 14), slot(2, 15), slot(3, 16)],
        orders: () async => orders,
        onBookCommunity: (id, slots) async {
          sent = slots;
          orders = [const ReserveOrder(id: 77, resourceId: 9, resourceName: '品园三楼讨论室', address: '', periodText: '', statusText: '', cancellable: true)];
          return const ReserveDone();
        },
      );
      final context = contextWith(data);
      final ref = context.refs.put('sp', 'community', const CommunityLink(9, '品园三楼讨论室'));
      final run = await _run(const SpaceBookTool(), context, {'space': ref, 'date': '2026-12-01', 'from': '14:00', 'to': '16:00'});
      expect(_json(run)['status'], 'done');
      // 不用交表的约下即成。
      expect(_json(run)['approval'], '约下即成');
      expect([for (final s in sent!) s.timeId], [1, 2]);
      expect((run.output!.cards.single as SpaceBookedCard).booking.record, isA<CommunityRecord>());
      // 对不上时段边界的不约。
      final bad = await _run(const SpaceBookTool(), context, {'space': ref, 'date': '2026-12-01', 'from': '14:30', 'to': '16:00'});
      expect(bad.failure, contains('按整段时段约'));
    });

    test('成长空间约成以后取不到记录：照样报约成，不给撤销', () async {
      var booked = false;
      final data = FakeData(
        onCommunityDetail: (_) async => _detail(),
        onSlots: (_, _) async => [
          ReserveSlot(timeId: 1, date: _day, label: '14:00-15:00', from: const Duration(hours: 14), to: const Duration(hours: 15), status: 1, margin: 1, total: 1, opensOn: null),
        ],
        orders: () async => booked ? throw Exception('断网') : const <ReserveOrder>[],
        onBookCommunity: (_, _) async {
          booked = true;
          return const ReserveDone();
        },
      );
      final context = contextWith(data);
      final ref = context.refs.put('sp', 'community', const CommunityLink(9, '品园三楼讨论室'));
      final run = await _run(const SpaceBookTool(), context, {'space': ref, 'date': '2026-12-01', 'from': '14:00', 'to': '15:00', 'purpose': '学习讨论'});
      expect(_json(run)['status'], 'done');
      expect((run.output!.cards.single as SpaceBookedCard).booking.record, isNull);
    });

    group('成长空间约好后要交申请表', () {
      ReserveSlot slot(int id, int h) => ReserveSlot(timeId: id, date: _day, label: '$h:00-${h + 1}:00', from: Duration(hours: h), to: Duration(hours: h + 1), status: 1, margin: 1, total: 1, opensOn: null);
      const order = ReserveOrder(id: 88, resourceId: 9, resourceName: '立德公寓305', address: '', periodText: '', statusText: '', cancellable: true);

      HallLaunch application(List<Map<String, Object?>> fields) => HallLaunch(
            appId: 546,
            name: '一站式学生社区空间预约申请表',
            forms: [HallLaunchForm(form: parseHallForm(syntheticForm(fields, id: 2001), const {}), prefill: const {})],
            submitText: '',
            successText: '',
            departId: 1,
            entry: Uri.parse('https://service.ruc.edu.cn/v2/matter/m_start?id=546'),
          );

      final fillable = [
        {'key': 'Input_1', 'type': 'dInput', 'label': '联系电话', 'init': '', 'required': true, 'data': {'value': '0'}},
        {'key': 'Input_2', 'type': 'dInput', 'label': '参与人姓名学号', 'init': '', 'required': true, 'data': {'value': '0'}},
      ];

      ({FakeData data, List<Map<int, Map<String, Object?>>> submitted, List<ReserveOrder> cancelled}) setup(
        HallLaunch launch, {
        ReserveBooked booked = const ReserveNeedsApplication(88),
      }) {
        var orders = <ReserveOrder>[];
        final submitted = <Map<int, Map<String, Object?>>>[];
        final cancelled = <ReserveOrder>[];
        final data = FakeData(
          onCommunityDetail: (_) async => _detail(related: 546),
          onSlots: (_, _) async => [slot(1, 21), slot(2, 22)],
          orders: () async => orders,
          onBookCommunity: (_, _) async {
            if (booked is ReserveNeedsApplication) orders = [order];
            return booked;
          },
          onCancelCommunity: (o) async => cancelled.add(o),
          onHallLaunch: (_) async => launch,
          onHallDraft: (l) async => HallDraft.start(
            await startTestEngine(),
            [for (final f in l.forms) f.form as HallForm],
            {for (final f in l.forms) (f.form as HallForm).id: f.prefill},
            appId: l.appId,
          ),
          applications: () async => const [],
          onHallSubmit: (_, payload) async {
            submitted.add(payload);
            return HallSubmitOutcome.done;
          },
        );
        return (data: data, submitted: submitted, cancelled: cancelled);
      }

      test('约下以后带着预约号起申请表，缺的交给模型问，接着用 hall_fill 填', () async {
        final s = setup(application(fillable));
        final fillings = HallFillings();
        addTearDown(fillings.dispose);
        final context = contextWith(s.data, fillings: fillings);
        final ref = context.refs.put('sp', 'community', const CommunityLink(9, '立德公寓305', category: '小型研讨室'));
        final run = await _run(const SpaceBookTool(), context, {'space': ref, 'date': '2026-12-01', 'from': '21:00', 'to': '23:00'});
        final out = _json(run);
        expect(out['status'], 'held');
        expect(out['booking'], startsWith('bk_'));
        // 表名为空，按类别认作备案制。
        expect(out['category'], '小型研讨室');
        expect(out['approval'], startsWith('备案制'));
        final form = out['application'] as Map;
        expect(form['matter'], startsWith('m_'));
        expect([for (final f in form['missing'] as List) (f as Map)['name']], ['联系电话', '参与人姓名学号']);
        // 先不带预约号看一眼表，约下以后带上预约号起草稿。
        expect(s.data.launchReserveIds, [null, 88]);
        expect(run.output!.cards.single, isA<HallFillCard>());
        expect(fillings.open(546)?.reserveId, 88);

        final fill = await _run(const HallFillTool(), context, {
          'matter': form['matter'],
          'fields': {'联系电话': '13800000000', '参与人姓名学号': '李四 2023000001'},
        });
        expect(_json(fill)['missing'], isEmpty);
        expect(s.cancelled, isEmpty);
      });

      test('表填不了的不去占时段，交给预约页', () async {
        final s = setup(application([
          {'key': 'Unknown_1', 'type': 'dSomethingNew', 'label': '怪栏', 'init': '', 'data': {}},
        ]));
        var booked = false;
        final data = FakeData(
          onCommunityDetail: s.data.onCommunityDetail,
          onHallLaunch: s.data.onHallLaunch,
          onBookCommunity: (_, _) async {
            booked = true;
            return const ReserveDone();
          },
        );
        final context = contextWith(data);
        final ref = context.refs.put('sp', 'community', const CommunityLink(9, '立德公寓305'));
        final run = await _run(const SpaceBookTool(), context, {'space': ref, 'date': '2026-12-01', 'from': '21:00', 'to': '22:00'});
        expect(run.failure, allOf(contains('<open refs="sp_'), isNot(contains('m_…'))));
        expect(booked, isFalse);
      });

      test('有一条没交申请表的旧预约时，提示可以用 booking_cancel 取消', () async {
        final s = setup(application(fillable), booked: const ReservePendingApplication());
        final context = contextWith(s.data);
        final ref = context.refs.put('sp', 'community', const CommunityLink(9, '立德公寓305'));
        final run = await _run(const SpaceBookTool(), context, {'space': ref, 'date': '2026-12-01', 'from': '21:00', 'to': '22:00'});
        expect(run.failure, contains('booking_cancel'));
      });
    });
  });

  group('booking_cancel', () {
    test('不给编号时列出能取消的；给了编号只放卡片，按了才取消', () async {
      final cancelled = <String>[];
      final data = FakeData(
        reservationList: () async => [
          _reservation('a'),
          Reservation(site: librarySite, id: 'past', roomName: 'B302', date: DateTime(2026, 11, 1), from: Duration.zero, to: Duration.zero, status: 0, statusText: '', signText: ''),
        ],
        orders: () async => const [
          ReserveOrder(id: 5, resourceId: 9, resourceName: '品园三楼讨论室', address: '', periodText: '12月2日 9:00-10:00', statusText: '待使用', cancellable: true),
        ],
        onCancelReservation: (r) async => cancelled.add(r.id),
      );
      final context = contextWith(data);
      final list = _json(await _run(const BookingCancelTool(), context, {}));
      expect([for (final b in list['bookings'] as List) b['id']], ['bk_1', 'bk_2']);
      expect((list['bookings'] as List).first['time'], '2026-12-01（周二）14:00-15:00');

      final run = await _run(const BookingCancelTool(), context, {'booking': 'bk_1'});
      expect(_json(run)['note'], contains('按「取消预约」后才会办理'));
      expect(cancelled, isEmpty);
      final cancellation = (run.output!.cards.single as CancelBookingCard).cancellation;
      CardActed? acted;
      cancellation.onActed = (a) => acted = a;
      await cancellation.cancel();
      expect(cancelled, ['a']);
      expect(cancellation.state, CancellationState.cancelled);
      expect(acted?.kind, CardActionKind.cancelBooking);
    });

    test('成长空间的时段是对象形：列表与取消卡上写日期与起止，不露原始数据', () async {
      final order = ReserveOrder.fromJson({
        'id': 6, 'resource_id': 237, 'resource_name': '研讨室-立德公寓310', 'resource_address': '', 'status_name': '待使用', 'is_cancle': 1,
        'period_text': {
          '2026-12-05': {'sub_name': '', 'date': '2026-12-05', 'text': ['21:00-22:00', '22:00-23:00']},
        },
      });
      final data = FakeData(reservationList: () async => const [], orders: () async => [order]);
      final context = contextWith(data);
      final list = _json(await _run(const BookingCancelTool(), context, {}));
      expect((list['bookings'] as List).single['time'], '2026-12-05（周六）21:00-23:00');
      final run = await _run(const BookingCancelTool(), context, {'booking': 'bk_1'});
      final cancellation = (run.output!.cards.single as CancelBookingCard).cancellation;
      expect(cancellation.slot?.date, DateTime(2026, 12, 5));
      expect((cancellation.slot?.from, cancellation.slot?.to), (const Duration(hours: 21), const Duration(hours: 23)));
      expect(cancellation.describe, isNot(contains('{')));
    });

    test('取消失败时回到可按的状态，错误交给界面', () async {
      final data = FakeData(onCancelReservation: (_) async => throw const BookingRejected(message: '已开始使用，不能取消'));
      final context = contextWith(data);
      context.refs.put('bk', 'x', RoomRecord(_reservation('a')));
      final run = await _run(const BookingCancelTool(), context, {'booking': 'bk_1'});
      final cancellation = (run.output!.cards.single as CancelBookingCard).cancellation;
      await expectLater(cancellation.cancel(), throwsA(isA<BookingRejected>()));
      expect(cancellation.state, CancellationState.pending);
    });
  });

  group('hall_fill / hall_submit', () {
    const matter = HallFormMatter(id: 354, name: '户籍材料扫描件线上办理申请', departments: ['保卫处'], views: 0, guide: '', pcOnly: false);

    HallLaunch launch(List<Map<String, Object?>> fields, {Map<String, dynamic> auth = const {}, List<String> steps = const []}) =>
        HallLaunch(
          appId: 354,
          name: matter.name,
          forms: [
            HallLaunchForm(form: parseHallForm(syntheticForm(fields), auth), prefill: const {'User_1': '张三'}),
          ],
          submitText: '',
          successText: '',
          departId: 1,
          entry: matter.entry,
          stepNames: steps,
        );

    final fields = <Map<String, Object?>>[
      {'key': 'User_1', 'type': 'dUser', 'label': '姓名', 'init': '', 'data': {}},
      {'key': 'Input_1', 'type': 'dInput', 'label': '联系电话', 'init': '', 'required': true, 'data': {'value': '0'}},
      {
        'key': 'Radio_1', 'type': 'dRadio', 'label': '个人户口类型', 'init': [], 'required': true,
        'data': {'options': [{'name': '集体户', 'value': '1'}, {'name': '家庭户', 'value': '2'}]},
      },
      {'key': 'Calendar_1', 'type': 'dCalendar', 'label': '预约办理日期', 'init': '', 'data': dateSettings()},
      {'key': 'MultiInput_1', 'type': 'dmultiInputs', 'label': '借用户口办理事项', 'init': '', 'required': true, 'data': {}},
    ];

    FakeData data(
      HallLaunch l, {
      List<HallApplication> Function()? applications,
      void Function(Map<int, Map<String, Object?>>)? submitted,
      Future<Map<String, Object>> Function(String path, String name)? upload,
    }) {
      var calls = 0;
      return FakeData(
        matters: () async => const [matter],
        onHallLaunch: (_) async => l,
        onHallDraft: (l) async => HallDraft.start(
          await startTestEngine(),
          [for (final f in l.forms) f.form as HallForm],
          {for (final f in l.forms) (f.form as HallForm).id: f.prefill},
          appId: l.appId,
        ),
        applications: () async => applications == null ? const [] : (calls++ == 0 ? const [] : applications()),
        onHallSubmit: (_, payload) async {
          submitted?.call(payload);
          return HallSubmitOutcome.done;
        },
        onHallUpload: upload,
      );
    }

    // 照语料里附件栏的设置：不限个数、单个 10 MB、限定格式。
    Map<String, Object?> fileSettings({int maxNum = 0}) => {
          'maxNum': maxNum,
          'MBlimit': '10',
          'limitALL': ['jpg', 'pdf'],
        };

    test('按栏目名填：文字、单选、日期；系统带出的不填；缺的列出来', () async {
      final fillings = HallFillings();
      addTearDown(fillings.dispose);
      final context = contextWith(data(launch(fields, auth: const {'User_1': 'front_readonly'})), fillings: fillings);
      final ref = context.refs.put('m', 'false:354', matter);
      final run = await _run(const HallFillTool(), context, {
        'matter': ref,
        'fields': {'联系电话': '13800000000', '个人户口类型': '集体', '预约办理日期': '2026-12-03'},
      });
      expect(run.failure, isNull, reason: run.content);
      final out = _json(run);
      final byName = {for (final f in out['fields'] as List) f['name']: f};
      expect(byName['姓名'], {'id': 'f1', 'name': '姓名', 'kind': '个人信息', 'value': '张三', 'source': 'system'});
      expect(byName['联系电话']['value'], '13800000000');
      expect(byName['联系电话']['source'], isNull);
      expect(byName['个人户口类型']['value'], '集体户');
      expect(byName['个人户口类型']['options'], ['集体户', '家庭户']);
      expect(byName['预约办理日期']['value'], isNotNull);
      expect(out['missing'], [
        {'id': 'f5', 'name': '借用户口办理事项', 'ask': 'ask'},
      ]);
      final card = run.output!.cards.single as HallFillCard;
      expect(card.filling.prefilled.map((f) => f.label), ['姓名']);
      expect(card.filling.missing.map((f) => f.label), ['借用户口办理事项']);
    });

    test('地区按字典认、国家按列表认；人员只能按工号搜的直接要工号，几个人对得上时交给 ask_user', () async {
      final fillings = HallFillings();
      addTearDown(fillings.dispose);
      final placeFields = <Map<String, Object?>>[
        {'key': 'Region_1', 'type': 'dRegion', 'label': '出发地', 'init': {}, 'required': true, 'data': {'limitval': '4', 'verifyFull': true}},
        {'key': 'Region_2', 'type': 'dRegion', 'label': '生源所在地', 'init': {}, 'data': {'limitval': '2'}},
        {'key': 'CountryV2_1', 'type': 'dCountryV2', 'label': '访问国家/地区', 'init': [], 'data': {'multiple': true, 'hideCountry': [1]}},
        {'key': 'UserSearch_1', 'type': 'dUserSearch', 'label': '审批人', 'init': {}, 'data': {'search_field': ['number'], 'selectShow': '3'}},
        {'key': 'UserSearch_2', 'type': 'dUserSearch', 'label': '导师', 'init': {}, 'data': {'search_field': ['name', 'number'], 'selectShow': '3'}},
      ];
      const regions = [
        RegionNode(label: '北京市', value: '11', children: [
          RegionNode(label: '海淀区', value: '1108', children: []),
          RegionNode(label: '朝阳区', value: '1105', children: []),
        ]),
        RegionNode(label: '河北省', value: '13', children: [
          RegionNode(label: '石家庄市', value: '1301', children: [RegionNode(label: '长安区', value: '130102', children: [])]),
        ]),
      ];
      final searched = <String>[];
      final l = HallLaunch(
        appId: 354,
        name: matter.name,
        forms: [HallLaunchForm(form: parseHallForm(syntheticForm(placeFields), const {}), prefill: const {})],
        submitText: '',
        successText: '',
        departId: 1,
        entry: matter.entry,
      );
      final fake = FakeData(
        matters: () async => const [matter],
        onHallLaunch: (_) async => l,
        onHallDraft: (l) async => HallDraft.start(
          await startTestEngine(),
          [for (final f in l.forms) f.form as HallForm],
          {for (final f in l.forms) (f.form as HallForm).id: f.prefill},
          appId: l.appId,
        ),
        regions: () async => regions,
        countries: () async => [
          {'id': 1, 'name': '中国'},
          {'id': 2, 'name': '日本'},
          {'id': 3, 'name': '新加坡'},
          {'id': 4, 'name': '美国'},
        ],
        onSearchPeople: (key, keyword) async {
          searched.add('$key $keyword');
          return [
            {'id': 1, 'name': '王芳', 'number': '20001', 'college': '信息学院'},
            {'id': 2, 'name': '王芳', 'number': '20002', 'college': '文学院'},
          ];
        },
      );
      final context = contextWith(fake, fillings: fillings);
      final ref = context.refs.put('m', 'false:354', matter);
      final run = await _run(const HallFillTool(), context, {
        'matter': ref,
        'fields': {
          '出发地': '北京海淀区中关村大街59号',
          '生源所在地': '河北省/石家庄市/长安区',
          '访问国家/地区': ['美国', '日本'],
        },
      });
      expect(run.failure, isNull, reason: run.content);
      final byName = {for (final f in _json(run)['fields'] as List) f['name']: f};
      expect(byName['出发地']['value'], '北京市/海淀区/中关村大街59号');
      expect(byName['出发地']['hint'], '写到详细地址，必须写全');
      // 只要到市一级：区县不要。
      expect(byName['生源所在地']['value'], '河北省/石家庄市');
      // 按国家列表的顺序存。
      expect(byName['访问国家/地区']['value'], '日本、美国');
      expect(byName['审批人']['hint'], contains('直接问工号'));

      final asked = _json(await _run(const HallFillTool(), context, {'matter': ref, 'fields': {'审批人': '王芳', '导师': '王芳', '出发地': '北京市'}}));
      final notFilled = (asked['not_filled'] as List).join('\n');
      expect(notFilled, contains('「王芳」不是工号。请直接问用户要这位老师的工号'));
      expect(notFilled, contains('用 ask_user 问用户是哪一位'));
      expect(notFilled, contains('王芳（信息学院，20001）、王芳（文学院，20002）'));
      expect(notFilled, contains('「北京市」下面还要再写一级（如「北京市/海淀区」）'));
      // 只能按工号搜的那栏没去搜。
      expect(searched, ['UserSearch_2 王芳']);

      final bad = _json(await _run(const HallFillTool(), context, {'matter': ref, 'fields': {'访问国家/地区': '中国', '生源所在地': '火星'}}));
      expect((bad['not_filled'] as List).join('\n'), allOf(contains('没有「中国」'), contains('认不出「火星」里的省份')));
    });

    test('认不出的栏目、不在选项里的值写进 not_filled，其余照填', () async {
      final fillings = HallFillings();
      addTearDown(fillings.dispose);
      final context = contextWith(data(launch(fields)), fillings: fillings);
      final ref = context.refs.put('m', 'false:354', matter);
      final out = _json(await _run(const HallFillTool(), context, {
        'matter': ref,
        'fields': {'邮箱': 'a@b.c', '个人户口类型': '集体宿舍', '借用户口办理事项': '办理护照'},
      }));
      expect(out['not_filled'], [
        startsWith('表上没有「邮箱」这一栏'),
        '「个人户口类型」的选项是：集体户、家庭户，「集体宿舍」不在其中',
      ]);
      expect((out['fields'] as List).firstWhere((f) => f['name'] == '借用户口办理事项')['value'], '办理护照');
    });

    test('再调一次接着填；hall_submit 只放卡片，不提交；按钮按下才提交并认出申请号', () async {
      final fillings = HallFillings();
      addTearDown(fillings.dispose);
      Map<int, Map<String, Object?>>? payload;
      final l = launch(fields);
      final context = contextWith(
        data(l, applications: () => [
              HallApplication(instId: 9001, appId: 354, name: matter.name, status: 0, statusText: '进行中', node: null, created: DateTime(2026, 11, 30), finished: null, viewPage: Uri.parse('https://service.ruc.edu.cn/'), thirdParty: false),
            ], submitted: (p) => payload = p),
        fillings: fillings,
      );
      final ref = context.refs.put('m', 'false:354', matter);
      await _run(const HallFillTool(), context, {'matter': ref, 'fields': {'联系电话': '13800000000', '个人户口类型': '家庭户'}});
      final second = await _run(const HallFillTool(), context, {'matter': ref, 'fields': {'f5': '办理护照'}});
      expect(_json(second)['missing'], isEmpty);
      // 第二次只列变了的栏。
      expect(_json(second)['fields'], isNull);
      expect([for (final f in _json(second)['changed'] as List) f['id']], ['f5']);
      final submit = await _run(const HallSubmitTool(), context, {'matter': ref});
      expect(_json(submit)['note'], contains('按「提交申请」后才会办理'));
      expect(payload, isNull);

      final filling = (submit.output!.cards.single as HallFillCard).filling;
      expect((second.output!.cards.single as HallFillCard).version, isNot(filling.version));
      CardActed? acted;
      filling.onActed = (a) => acted = a;
      await filling.submit();
      expect(payload![1]!['Input_1'], '13800000000');
      expect(payload![1]!['Radio_1'], {'name': '家庭户', 'value': '2'});
      expect(filling.state, HallFillState.submitted);
      expect(acted?.modelNote, contains('申请号 9001'));
      // 提交过的不再接着填：再填同一个事项另起一份。
      expect(fillings.open(354), isNull);
      // 交上去的这份记下来：「往次填写」与沿用上次都从这里取。
      final recorded = (await context.history.of(354)).single;
      expect(recorded.fields, containsPair('联系电话', '13800000000'));
      expect(recorded.fields, containsPair('个人户口类型', '家庭户'));
      expect(recorded.fields, containsPair('借用户口办理事项', '办理护照'));
    });

    test('还有必填栏空着时 hall_submit 列出来', () async {
      final fillings = HallFillings();
      addTearDown(fillings.dispose);
      final context = contextWith(data(launch(fields)), fillings: fillings);
      final ref = context.refs.put('m', 'false:354', matter);
      await _run(const HallFillTool(), context, {'matter': ref});
      final out = _json(await _run(const HallSubmitTool(), context, {'matter': ref}));
      expect(out['missing'], ['联系电话', '个人户口类型', '借用户口办理事项']);
    });

    test('分步骤、只能电脑办的事项交给入口', () async {
      Future<String?> failure(HallLaunch l, {HallFormMatter m = matter}) async {
        final fillings = HallFillings();
        addTearDown(fillings.dispose);
        final context = contextWith(data(l), fillings: fillings);
        final ref = context.refs.put('m', 'x', m);
        return (await _run(const HallFillTool(), context, {'matter': ref})).failure;
      }

      expect(await failure(launch(fields, steps: ['填写', '确认'])), contains('分 2 步'));
      // 只有一步的「分步骤」就是普通的表。
      expect(await failure(launch(fields, steps: ['申请'])), isNull);
      expect(
        await failure(launch(fields), m: const HallFormMatter(id: 1, name: 'x', departments: [], views: 0, guide: '', pcOnly: true)),
        contains('电脑端'),
      );
    });

    test('只有一个选项的声明不进 missing，列在 confirmations；按提交时才选上', () async {
      final fillings = HallFillings();
      addTearDown(fillings.dispose);
      Map<int, Map<String, Object?>>? payload;
      final l = launch([
        ...fields.take(2),
        {
          'key': 'Radio_9', 'type': 'dRadio', 'label': '本人承诺', 'init': [], 'required': true,
          'data': {'options': [{'name': '本人确认所填信息属实', 'value': '1'}]},
        },
        // 选填的单选项是一个动作，不是声明：照普通栏列出，提交时不替用户选。
        {
          'key': 'Radio_8', 'type': 'dRadio', 'label': '销假登记-确认', 'init': [],
          'data': {'options': [{'name': '确认', 'value': '1'}]},
        },
      ]);
      final context = contextWith(data(l, submitted: (p) => payload = p), fillings: fillings);
      final ref = context.refs.put('m', 'false:354', matter);
      final run = await _run(const HallFillTool(), context, {'matter': ref, 'fields': {'联系电话': '13800000000'}});
      final out = _json(run);
      expect(out['missing'], isEmpty);
      expect(out['confirmations'], ['本人承诺：本人确认所填信息属实']);
      expect([for (final f in out['fields'] as List) f['name']], isNot(contains('本人承诺')));
      expect([for (final f in out['fields'] as List) f['name']], contains('销假登记-确认'));
      // 模型填它会被挡回去。
      final again = _json(await _run(const HallFillTool(), context, {'matter': ref, 'fields': {'本人承诺': '本人确认所填信息属实'}}));
      expect(again['not_filled'], [contains('用户按「提交申请」时确认')]);

      // 声明没确认过：只列在申请卡上，按「提交申请」即确认，不另放确认卡。
      expect(run.output!.cards.whereType<DeclarationCard>(), isEmpty);
      expect(run.output!.cards.whereType<HallFillCard>().single.filling.declarationItems, [(title: '本人承诺', content: '本人确认所填信息属实')]);
      expect(out['declarations'], contains('列在申请卡上'));
      final filling = run.output!.cards.whereType<HallFillCard>().single.filling;
      await filling.confirmAll();
      await filling.submit();
      expect(payload![1]!['Radio_9'], {'name': '本人确认所填信息属实', 'value': '1'});
      expect(payload![1]!['Radio_8'], anyOf(isNull, isEmpty));
    });

    test('第一次调用中途出错，重试时照样给整张表', () async {
      final fillings = HallFillings();
      addTearDown(fillings.dispose);
      // 第二份草稿（试选项用的）起不来：这一次调用报错，申请已经记下。
      var drafts = 0;
      final l = launch(fields);
      final context = contextWith(
        FakeData(
          matters: () async => const [matter],
          onHallLaunch: (_) async => l,
          onHallDraft: (l) async {
            if (drafts++ == 1) throw HallEngineError('引擎没起来');
            return HallDraft.start(
              await startTestEngine(),
              [for (final f in l.forms) f.form as HallForm],
              {for (final f in l.forms) (f.form as HallForm).id: f.prefill},
              appId: l.appId,
            );
          },
        ),
        fillings: fillings,
      );
      final ref = context.refs.put('m', 'false:354', matter);
      final broken = await _run(const HallFillTool(), context, {'matter': ref});
      expect(broken.failure ?? broken.content, isNotEmpty);
      expect(_json(broken)['fields'], isNull, reason: broken.content);
      expect(fillings.open(354), isNotNull);
      final retry = _json(await _run(const HallFillTool(), context, {'matter': ref}));
      expect(retry['fields'], isNotNull);
    });

    test('能增删行的重复表整表替换；列名对不上的写进 not_filled', () async {
      final fillings = HallFillings();
      addTearDown(fillings.dispose);
      Map<int, Map<String, Object?>>? payload;
      final l = HallLaunch(
        appId: 354,
        name: matter.name,
        forms: [
          HallLaunchForm(
            form: parseHallForm(syntheticRepeatForm({'showIndex': true, 'indexAssembly': 'Input_1', 'buttons': {'add': true, 'del': true}}), const {}),
            prefill: const {},
          ),
        ],
        submitText: '',
        successText: '',
        departId: 1,
        entry: matter.entry,
      );
      final context = contextWith(data(l, submitted: (p) => payload = p), fillings: fillings);
      final ref = context.refs.put('m', 'false:354', matter);
      final first = _json(await _run(const HallFillTool(), context, {'matter': ref}));
      final table = (first['tables'] as List).single as Map;
      expect(table['name'], '经历');
      expect(table['mode'], '整表替换');
      expect([for (final c in table['columns'] as List) (c['name'], c['source'])], [('序号', 'system'), ('内容', null)]);

      final filled = _json(await _run(const HallFillTool(), context, {
        'matter': ref,
        'rows': {table['id']: [{'内容': '校庆志愿者'}, {'内容': '迎新志愿者'}]},
      }));
      final changed = (filled['changed'] as List).single as Map;
      expect(changed['rows'], [
        {'行': 1, '序号': '1', '内容': '校庆志愿者'},
        {'行': 2, '序号': '2', '内容': '迎新志愿者'},
      ]);
      final wrong = _json(await _run(const HallFillTool(), context, {
        'matter': ref,
        'rows': {table['id']: [{'地点': '本部'}]},
      }));
      expect(wrong['not_filled'], [contains('没有「地点」这一列')]);
      await (fillings.open(354)!).submit();
      expect(payload![1]!['RepeatTable_1'], [
        {'Input_1': 1, 'Input_2': '校庆志愿者'},
        {'Input_1': 2, 'Input_2': '迎新志愿者'},
      ]);
    });

    test('行由系统带出的重复表按行改可写的列，不能增删行', () async {
      final fillings = HallFillings();
      addTearDown(fillings.dispose);
      final definition = syntheticRepeatForm({'buttons': {'add': true, 'del': true}});
      final l = HallLaunch(
        appId: 354,
        name: matter.name,
        forms: [
          HallLaunchForm(
            form: parseHallForm(definition, const {'RepeatTable_1': 'front_readonly', 'Input_1': 'front_readonly', 'Input_2': 'writable'}),
            prefill: const {
              'RepeatTable_1': [
                {'Input_1': '高等数学', 'Input_2': ''},
                {'Input_1': '线性代数', 'Input_2': ''},
              ],
            },
          ),
        ],
        submitText: '',
        successText: '',
        departId: 1,
        entry: matter.entry,
      );
      final context = contextWith(data(l), fillings: fillings);
      final ref = context.refs.put('m', 'false:354', matter);
      final first = _json(await _run(const HallFillTool(), context, {'matter': ref}));
      final table = (first['tables'] as List).single as Map;
      expect(table['mode'], '按行修改');
      final id = table['id'];
      final out = _json(await _run(const HallFillTool(), context, {
        'matter': ref,
        'rows': {id: [{'行': 2, '内容': '缺课'}]},
      }));
      expect(((out['changed'] as List).single as Map)['rows'], [
        {'行': 1, '序号': '高等数学'},
        {'行': 2, '序号': '线性代数', '内容': '缺课'},
      ]);
      final bad = _json(await _run(const HallFillTool(), context, {
        'matter': ref,
        'rows': {id: [{'内容': '缺课'}]},
      }));
      expect(bad['not_filled'], [contains('写明改第几行')]);
      final locked = _json(await _run(const HallFillTool(), context, {
        'matter': ref,
        'rows': {id: [{'行': 1, '序号': '概率论'}]},
      }));
      expect(locked['not_filled'], [contains('由系统填写')]);
    });

    test('没有名字的单个复选是一个勾，给 true／false', () async {
      final fillings = HallFillings();
      addTearDown(fillings.dispose);
      Map<int, Map<String, Object?>>? payload;
      final definition = syntheticRepeatForm({'buttons': {'add': true}});
      final plugins = jsonDecode(definition['plugins'] as String) as Map<String, dynamic>;
      (plugins['rtplugins'] as Map)['Input_2'] = {
        ...(plugins['rtplugins'] as Map)['Input_2'] as Map,
        'type': 'dCheckbox',
        'description': '勾选',
        'data': [],
        'initdata': [],
        'attr': {'data': {'options': [{'name': '  ', 'value': '1'}]}, 'style': {}},
      };
      final l = HallLaunch(
        appId: 354,
        name: matter.name,
        forms: [
          HallLaunchForm(
            form: parseHallForm({...definition, 'plugins': jsonEncode(plugins)},
                const {'RepeatTable_1': 'front_readonly', 'Input_1': 'front_readonly', 'Input_2': 'writable'}),
            prefill: const {
              'RepeatTable_1': [
                {'Input_1': '高等数学', 'Input_2': []},
                {'Input_1': '线性代数', 'Input_2': []},
              ],
            },
          ),
        ],
        submitText: '',
        successText: '',
        departId: 1,
        entry: matter.entry,
      );
      final context = contextWith(data(l, submitted: (p) => payload = p), fillings: fillings);
      final ref = context.refs.put('m', 'false:354', matter);
      final first = _json(await _run(const HallFillTool(), context, {'matter': ref}));
      final table = (first['tables'] as List).single as Map;
      expect((table['columns'] as List).last, {'name': '勾选', 'kind': '勾选（true 或 false）'});
      final out = _json(await _run(const HallFillTool(), context, {
        'matter': ref,
        'rows': {table['id']: [{'行': 2, '勾选': true}]},
      }));
      expect(((out['changed'] as List).single as Map)['rows'], [
        {'行': 1, '序号': '高等数学'},
        {'行': 2, '序号': '线性代数', '勾选': '是'},
      ]);
      await fillings.open(354)!.submit();
      expect((payload![1]!['RepeatTable_1'] as List)[1], {'Input_1': '线性代数', 'Input_2': [{'name': '', 'value': '1'}]});
    });

    group('附件', () {
      final withFiles = [
        ...fields.take(2),
        {'key': 'File_1', 'type': 'dFile', 'label': '签章文件', 'init': [], 'required': true, 'data': fileSettings(maxNum: 1)},
        {'key': 'File_2', 'type': 'dFile', 'label': '其他材料', 'init': [], 'data': fileSettings()},
        {'key': 'File_3', 'type': 'dFile', 'label': '经办人上传', 'init': [], 'data': fileSettings()},
      ];
      const auth = {'File_3': 'front_readonly'};

      test('附件不进 missing，列在 attachments；只能填用户发来的文件；hall_submit 说还缺哪份', () async {
        final fillings = HallFillings();
        addTearDown(fillings.dispose);
        final context = contextWith(data(launch(withFiles, auth: auth)), fillings: fillings);
        final ref = context.refs.put('m', 'false:354', matter);
        final run = await _run(const HallFillTool(), context, {
          'matter': ref,
          'fields': {'联系电话': '13800000000', '签章文件': '协议.pdf'},
        });
        expect(run.failure, isNull, reason: run.content);
        final out = _json(run);
        expect([for (final f in out['fields'] as List) f['name']], ['姓名', '联系电话']);
        expect(out['missing'], isEmpty);
        // 只读的附件栏（经办人上传）不是文件位。
        expect(out['attachments'], [
          {'id': 'f3', 'name': '签章文件', 'required': true, 'format': 'jpg、pdf', 'size': '单个不超过 10 MB', 'count': '最多 1 个'},
          {'id': 'f4', 'name': '其他材料', 'format': 'jpg、pdf', 'size': '单个不超过 10 MB'},
        ]);
        expect(out['not_filled'].single, contains('没有「协议.pdf」这个文件'));
        final submit = _json(await _run(const HallSubmitTool(), context, {'matter': ref}));
        expect(submit['missing'], isNull);
        expect(submit['missing_attachments'], ['签章文件']);
        expect(submit['next'], contains('附件用 hall_fill 填用户发来的文件'));
      });

      test('选文件只记下、不发请求；不合限制的拒掉；按提交才上传，挂成 {name, url, id}', () async {
        final fillings = HallFillings();
        addTearDown(fillings.dispose);
        Map<int, Map<String, Object?>>? payload;
        final uploads = <String>[];
        var failNext = true;
        final context = contextWith(
          data(launch(withFiles, auth: auth), submitted: (p) {
            if (failNext) {
              failNext = false;
              throw StateError('系统繁忙');
            }
            payload = p;
          }, upload: (path, name) async {
            uploads.add(path);
            return {'name': name, 'url': 'https://service.ruc.edu.cn/site/attach/auth-download?file_id=${uploads.length}', 'id': uploads.length};
          }),
          fillings: fillings,
        );
        final ref = context.refs.put('m', 'false:354', matter);
        final run = await _run(const HallFillTool(), context, {'matter': ref, 'fields': {'联系电话': '13800000000'}});
        final filling = (run.output!.cards.single as HallFillCard).filling;
        final [signed, other] = filling.attachments;
        expect([for (final a in filling.missingAttachments) a.id], [signed.id]);

        expect(() => filling.pick(signed, HallPickedFile(path: '/x/a.docx', name: 'a.docx', size: 10)),
            throwsA(isA<AttachmentWrongType>().having((e) => e.extension, 'extension', 'docx')));
        expect(() => filling.pick(signed, HallPickedFile(path: '/x/a.pdf', name: 'a.pdf', size: 11 * 1024 * 1024)),
            throwsA(isA<AttachmentTooLarge>()));
        filling.pick(signed, HallPickedFile(path: '/x/签章.PDF', name: '签章.PDF', size: 1024));
        expect(() => filling.pick(signed, HallPickedFile(path: '/x/b.pdf', name: 'b.pdf', size: 1)),
            throwsA(isA<AttachmentTooMany>()));
        final extra = HallPickedFile(path: '/x/c.jpg', name: 'c.jpg', size: null);
        filling.pick(other, extra);
        filling.pick(other, HallPickedFile(path: '/x/d.jpg', name: 'd.jpg', size: 1));
        filling.unpick(other, extra);
        expect(uploads, isEmpty);
        expect(filling.missingAttachments, isEmpty);

        // 草稿里附件栏还空着：选了文件的不算「必填未填」。
        final problems = await filling.problems(missing: (l) => l, missingInRow: (r, l) => l, tooShort: (l, _) => l, tooLong: (l, _) => l);
        expect([for (final p in problems) p.message], isNot(contains('签章文件')));
        expect(_json(await _run(const HallFillTool(), context, {'matter': ref}))['attachments'][0]['picked_by_user'], 1);

        // 第一次提交被拒：文件已传，再按不重传。
        await expectLater(filling.submit(), throwsA(isA<StateError>()));
        expect(uploads, ['/x/签章.PDF', '/x/d.jpg']);
        expect(filling.state, HallFillState.filling);
        await filling.submit();
        expect(uploads, hasLength(2));
        expect(payload![1]!['File_1'], [
          {'name': '签章.PDF', 'url': 'https://service.ruc.edu.cn/site/attach/auth-download?file_id=1', 'id': 1},
        ]);
        expect(payload![1]!['File_2'], [
          {'name': 'd.jpg', 'url': 'https://service.ruc.edu.cn/site/attach/auth-download?file_id=2', 'id': 2},
        ]);
        expect(filling.state, HallFillState.submitted);
      });

      test('填用户发来的文件：路径写进附件栏，再填就换掉，用户在卡片上选的留着；不合限制的拒掉', () async {
        final tmp = Directory.systemTemp.createTempSync('sent');
        addTearDown(() => tmp.deleteSync(recursive: true));
        for (final name in ['协议.pdf', '说明.pdf', '表.xlsx']) {
          File('${tmp.path}/$name').writeAsStringSync(name);
        }
        final fillings = HallFillings();
        addTearDown(fillings.dispose);
        final context = contextWith(
          data(launch(withFiles, auth: auth)),
          fillings: fillings,
          workspace: ChatWorkspace(shell: () async => '', filesDir: tmp.path),
        );
        final ref = context.refs.put('m', 'false:354', matter);
        Future<Map<String, dynamic>> fill(Map<String, Object?> fields) async =>
            _json(await _run(const HallFillTool(), context, {'matter': ref, 'fields': fields}));
        final out = await fill({'f3': '/files/协议.pdf', '其他材料': ['/files/说明.pdf']});
        expect(out['not_filled'], isNull);
        expect([for (final a in out['attachments'] as List) a['files']], [['/files/协议.pdf'], ['/files/说明.pdf']]);
        final filling = fillings.open(matter.id)!;
        expect(filling.missingAttachments, isEmpty);
        final [_, other] = filling.attachments;
        filling.pick(other, HallPickedFile(path: '/x/c.jpg', name: 'c.jpg', size: 1));

        final refused = await fill({'f3': ['/files/协议.pdf', '/files/说明.pdf'], 'f4': '/files/表.xlsx'});
        expect(refused['not_filled'], ['「签章文件」最多 1 个文件', '「其他材料」只收 jpg、pdf 格式的文件']);
        expect([for (final f in filling.filesOf(other)) f.name], ['说明.pdf', 'c.jpg']);
        final changed = await fill({'f4': <String>[]});
        expect(changed['attachments'][1], allOf(containsPair('picked_by_user', 1), isNot(contains('files'))));
      });

      test('规则藏起来的附件栏不上传', () async {
        final fillings = HallFillings();
        addTearDown(fillings.dispose);
        final uploads = <String>[];
        Map<int, Map<String, Object?>>? payload;
        final l = launch([
          ...fields.take(1),
          {
            'key': 'Radio_9', 'type': 'dRadio', 'label': '是否本人办理', 'init': {'name': '是', 'value': '1'},
            'data': {'options': [{'name': '是', 'value': '1', 'default': 1}, {'name': '否', 'value': '2'}]},
          },
          {'key': 'File_1', 'type': 'dFile', 'label': '上传委托书', 'init': [], 'data': fileSettings()},
          {
            'key': 'ShowHide_1', 'type': 'dShowHide', 'label': '委托书显隐', 'init': '',
            'data': showHide('Radio_9', '2', ['File_1']),
          },
        ]);
        final context = contextWith(
          data(l, submitted: (p) => payload = p, upload: (path, name) async {
            uploads.add(path);
            return {'name': name, 'url': 'u', 'id': 1};
          }),
          fillings: fillings,
        );
        final ref = context.refs.put('m', 'false:354', matter);
        final run = await _run(const HallFillTool(), context, {'matter': ref, 'fields': {'是否本人办理': '否'}});
        final filling = (run.output!.cards.single as HallFillCard).filling;
        final slot = filling.attachments.single;
        filling.pick(slot, HallPickedFile(path: '/x/委托书.pdf', name: '委托书.pdf', size: 1));
        await _run(const HallFillTool(), context, {'matter': ref, 'fields': {'是否本人办理': '是'}});
        expect(filling.attachments, isEmpty);
        await filling.submit();
        expect(uploads, isEmpty);
        expect(payload![1]!['File_1'], isEmpty);
      });

      test('重复表每行一个文件位；整表替换后没改的行带着文件，改过的行要重选', () async {
        final fillings = HallFillings();
        addTearDown(fillings.dispose);
        final definition = syntheticRepeatForm({'buttons': {'add': true, 'del': true}});
        final plugins = jsonDecode(definition['plugins'] as String) as Map<String, dynamic>;
        final repeat = plugins['plugins']['RepeatTable_1'] as Map<String, dynamic>;
        final trs = repeat['attr']['data']['tableData']['trs'] as List;
        (trs[0]['tds'] as List).add({'dataid': 'Text_3'});
        (trs[1]['tds'] as List).add({'dataid': 'File_3'});
        final rt = plugins['rtplugins'] as Map<String, dynamic>;
        rt['Text_3'] = {...rt['Text_2'], 'key': 'Text_3', 'data': '上传材料'};
        rt['File_3'] = {
          'key': 'File_3', 'type': 'dFile', 'description': '上传材料', 'data': [], 'initdata': [],
          'lkey': 'RepeatTable_1', 'pkey': 'RepeatTable_1', 'mobileshow': true,
          'status': {'isshow': true, 'issave': true, 'readonly': false},
          'attr': {'data': fileSettings(), 'style': {}},
        };
        final l = HallLaunch(
          appId: 354,
          name: matter.name,
          forms: [
            HallLaunchForm(
              form: parseHallForm({...definition, 'plugins': jsonEncode(plugins)}, const {'File_3': 'require'}),
              prefill: const {},
            ),
          ],
          submitText: '',
          successText: '',
          departId: 1,
          entry: matter.entry,
        );
        Map<int, Map<String, Object?>>? payload;
        final context = contextWith(
          data(l, submitted: (p) => payload = p, upload: (path, name) async => {'name': name, 'url': 'u/$name', 'id': name.length}),
          fillings: fillings,
        );
        final ref = context.refs.put('m', 'false:354', matter);
        final run = await _run(const HallFillTool(), context, {
          'matter': ref,
          'rows': {'经历': [{'内容': '张三'}, {'内容': '李四'}]},
        });
        expect(run.failure, isNull, reason: run.content);
        final out = _json(run);
        expect(out['tables'].single['columns'].last, containsPair('kind', '附件'));
        expect([for (final a in out['attachments'] as List) a['name']], ['经历第 1 行的上传材料', '经历第 2 行的上传材料']);
        final filling = (run.output!.cards.single as HallFillCard).filling;
        expect(filling.missingAttachments, hasLength(2));
        final [first, second] = filling.attachments;
        filling.pick(first, HallPickedFile(path: '/x/张三.pdf', name: '张三.pdf', size: 1));
        filling.pick(second, HallPickedFile(path: '/x/李四.pdf', name: '李四.pdf', size: 1));

        // 李四改成王五，另在前面加一行：张三那行挪到第 2 行，文件跟着走。
        final again = _json(await _run(const HallFillTool(), context, {
          'matter': ref,
          'rows': {'经历': [{'内容': '赵六'}, {'内容': '张三'}, {'内容': '王五'}]},
        }));
        expect(again['attachments_cleared'], ['经历第 2 行的上传材料']);
        expect([for (final a in again['attachments'] as List) a['picked_by_user']], [null, 1, null]);
        expect([for (final a in filling.missingAttachments) filling.attachmentLabel(a)], ['经历第 1 行的上传材料', '经历第 3 行的上传材料']);

        final model = _json(await _run(const HallFillTool(), context, {
          'matter': ref,
          'rows': {'经历': [{'内容': '赵六', '上传材料': 'x.pdf'}]},
        }));
        expect(model['not_filled'].single, contains('在 fields 中按 attachments 里的 id 填写'));

        for (final a in filling.missingAttachments) {
          filling.pick(a, HallPickedFile(path: '/x/${a.row}.pdf', name: '${a.row}.pdf', size: 1));
        }
        await filling.submit();
        final rows = payload![1]!['RepeatTable_1'] as List;
        expect([for (final r in rows) (r as Map)['Input_2']], ['赵六', '张三', '王五']);
        expect([for (final r in rows) [for (final f in (r as Map)['File_3'] as List) (f as Map)['name']]], [
          ['0.pdf'],
          ['张三.pdf'],
          ['2.pdf'],
        ]);
      });
    });

    group('分两步', () {
      const twoStep = HallFormMatter(id: 394, name: '校级学生组织服务经历证明', departments: ['校团委'], views: 0, guide: '', pcOnly: false);
      final chooser = parseHallForm(syntheticForm([
        {'key': 'User_1', 'type': 'dUser', 'label': '姓名', 'init': '', 'data': {}},
        {
          'key': 'Radio_5', 'type': 'dRadio', 'label': '选择学生组织', 'init': [], 'required': true,
          'data': {'options': [{'name': '校团委', 'value': '1'}, {'name': '党委学生工作部（处）', 'value': '2'}]},
        },
      ], id: 1521), const {'User_1': 'front_readonly', 'Radio_5': 'require'});
      final application = parseHallForm(syntheticForm([
        {'key': 'Input_70', 'type': 'dInput', 'label': '联系电话', 'init': '', 'required': true, 'data': {'value': '0'}},
        {
          'key': 'Select_37', 'type': 'dSelect', 'label': '证明用途', 'init': {},
          'data': {'options': [{'name': '升学', 'value': '1'}, {'name': '就业', 'value': '2'}]},
        },
      ], id: 1494), const {'Input_70': 'require'});

      /// 仿服务端：记着走到第几步、上一步选过什么。
      ({FakeData data, List<String> posts, void Function(int) jump}) server({
        HallFormParse? first,
        int start = 0,
        bool finishOnFirst = false,
      }) {
        var step = start;
        Map<String, dynamic> remembered = const {};
        final posts = <String>[];
        HallLaunch at(int s) => HallLaunch(
              appId: 394,
              name: twoStep.name,
              forms: [
                if (s == 0)
                  HallLaunchForm(form: first ?? chooser, prefill: {'User_1': '张三', ...remembered})
                else
                  HallLaunchForm(form: application, prefill: const {}),
              ],
              submitText: '',
              successText: '',
              departId: 1,
              entry: twoStep.entry,
              stepNames: const ['选择学生组织', '填写申请'],
              step: s,
            );
        final data = FakeData(
          matters: () async => const [twoStep],
          onHallLaunch: (_) async => at(step),
          onHallDraft: (l) async => HallDraft.start(
            await startTestEngine(),
            [for (final f in l.forms) f.form as HallForm],
            {for (final f in l.forms) (f.form as HallForm).id: f.prefill},
            appId: l.appId,
          ),
          applications: () async => const [],
          onHallSubmit: (l, payload) async {
            expect(l.step, step, reason: '交的是服务端现在这一步');
            posts.add('submit ${payload.keys.join(',')} ${jsonEncode({for (final e in payload.entries) '${e.key}': e.value})}');
            if (step == 0 && !finishOnFirst) {
              remembered = {'Radio_5': payload[1521]!['Radio_5']};
              step = 1;
              return HallSubmitOutcome.nextStep;
            }
            return HallSubmitOutcome.done;
          },
          onHallBack: (
            save: (l, payload) async => posts.add('save ${payload.keys.join(',')}'),
            launch: (_) async {
              posts.add('prev');
              step -= 1;
              return at(step);
            },
          ),
        );
        return (data: data, posts: posts, jump: (s) => step = s);
      }

      test('第一步只有选项：选好后 next 只交第一步的表，换成整张第二步；hall_submit 在第一步不放卡', () async {
        final fillings = HallFillings();
        addTearDown(fillings.dispose);
        final s = server();
        final context = contextWith(s.data, fillings: fillings);
        final ref = context.refs.put('m', 'false:394', twoStep);
        final opened = _json(await _run(const HallFillTool(), context, {'matter': ref}));
        expect(opened['step']['current'], '第 1 步，共 2 步：选择学生组织');
        expect(opened['step']['next'], contains('step: "next"'));
        final early = await _run(const HallSubmitTool(), context, {'matter': ref});
        expect(early.failure, contains('还在「选择学生组织」这一步'));

        final run = await _run(const HallFillTool(), context, {'matter': ref, 'fields': {'选择学生组织': '校团委'}, 'step': 'next'});
        expect(run.failure, isNull, reason: run.content);
        final out = _json(run);
        expect(s.posts, hasLength(1));
        expect(s.posts.single, startsWith('submit 1521 '));
        expect(s.posts.single, contains('"Radio_5":{"name":"校团委","value":"1"}'));
        expect(out['step']['current'], '第 2 步，共 2 步：填写申请');
        expect(out['step']['done'], [
          {'name': '选择学生组织', 'choices': {'选择学生组织': '校团委'}},
        ]);
        // 换了一步就是整张新表。
        expect([for (final f in out['fields'] as List) f['name']], ['联系电话', '证明用途']);
        expect(out['changed'], isNull);

        await _run(const HallFillTool(), context, {'matter': ref, 'fields': {'联系电话': '13800000000'}});
        final submit = await _run(const HallSubmitTool(), context, {'matter': ref});
        expect(submit.failure, isNull);
        final filling = (submit.output!.cards.single as HallFillCard).filling;
        await filling.submit();
        expect(s.posts.last, startsWith('submit 1494 '));
        expect(s.posts.last, contains('13800000000'));
        expect(filling.state, HallFillState.submitted);
      });

      test('back 先存一下这一步、再取上一步，同一次调用的 fields 填在第一步上', () async {
        final fillings = HallFillings();
        addTearDown(fillings.dispose);
        final s = server();
        final context = contextWith(s.data, fillings: fillings);
        final ref = context.refs.put('m', 'false:394', twoStep);
        await _run(const HallFillTool(), context, {'matter': ref, 'fields': {'选择学生组织': '校团委'}, 'step': 'next'});
        final back = _json(await _run(const HallFillTool(), context, {
          'matter': ref,
          'fields': {'选择学生组织': '党委学生工作部（处）'},
          'step': 'back',
        }));
        expect(s.posts.skip(1).toList(), ['save 1494', 'prev']);
        expect(back['step']['current'], '第 1 步，共 2 步：选择学生组织');
        expect(back['step']['done'], isNull);
        final radio = (back['fields'] as List).firstWhere((f) => f['name'] == '选择学生组织') as Map;
        expect(radio['value'], '党委学生工作部（处）');
        final again = _json(await _run(const HallFillTool(), context, {'matter': ref, 'step': 'next'}));
        expect(again['step']['done'][0]['choices'], {'选择学生组织': '党委学生工作部（处）'});
      });

      test('第一步没选好不交；进度在别处变过不交、这一份作废', () async {
        final fillings = HallFillings();
        addTearDown(fillings.dispose);
        final s = server();
        final context = contextWith(s.data, fillings: fillings);
        final ref = context.refs.put('m', 'false:394', twoStep);
        final empty = _json(await _run(const HallFillTool(), context, {'matter': ref, 'step': 'next'}));
        expect(empty['not_filled'].single, contains('「选择学生组织」还没选'));
        expect(s.posts, isEmpty);

        s.jump(1);
        final moved = await _run(const HallFillTool(), context, {'matter': ref, 'fields': {'选择学生组织': '校团委'}, 'step': 'next'});
        expect(moved.failure, contains('进度在别处变过'));
        expect(s.posts, isEmpty);
        expect(fillings.open(394), isNull);
        // 重新打开就是服务端现在的那一步；前面选了什么不知道。
        final resumed = _json(await _run(const HallFillTool(), context, {'matter': ref}));
        expect(resumed['step']['current'], '第 2 步，共 2 步：填写申请');
        expect(resumed['step']['done'], contains('不知道'));
      });

      test('交第一步时服务端说已办完：照实说已提交，不能再交', () async {
        final fillings = HallFillings();
        addTearDown(fillings.dispose);
        final s = server(finishOnFirst: true);
        final context = contextWith(s.data, fillings: fillings);
        final ref = context.refs.put('m', 'false:394', twoStep);
        final run = await _run(const HallFillTool(), context, {'matter': ref, 'fields': {'选择学生组织': '校团委'}, 'step': 'next'});
        expect(_json(run)['status'], 'done');
        expect(_json(run)['note'], contains('申请已直接发起'));
        expect((run.output!.cards.single as HallFillCard).filling.state, HallFillState.submitted);
        expect(fillings.open(394), isNull);
        // 第一步交上去就办完了：交的这一步照样记下。
        expect((await context.history.of(394)).single.fields, containsPair('选择学生组织', '校团委'));
      });

      test('第一步就要填写文字的（如在学证明）交给入口', () async {
        final fillings = HallFillings();
        addTearDown(fillings.dispose);
        final s = server(
          first: parseHallForm(syntheticForm([
            {
              'key': 'Select_92', 'type': 'dSelect', 'label': '所需证明类别', 'init': {}, 'required': true,
              'data': {'options': [{'name': '中文版', 'value': '1'}]},
            },
            {'key': 'Input_139', 'type': 'dInput', 'label': '英文名第一行', 'init': '', 'data': {'value': '0'}},
          ], id: 1521), const {}) as HallForm,
        );
        final context = contextWith(s.data, fillings: fillings);
        final ref = context.refs.put('m', 'false:394', twoStep);
        final run = await _run(const HallFillTool(), context, {'matter': ref});
        expect(run.failure, allOf(contains('英文名第一行'), contains('<open refs="m_')));
      });
    });

    test('第一次调用给出选了某个选项会多出来的栏', () async {
      final fillings = HallFillings();
      addTearDown(fillings.dispose);
      final l = launch([
        {
          'key': 'Radio_1', 'type': 'dRadio', 'label': '是否本人办理', 'init': [], 'required': true,
          'data': {'options': [{'name': '是', 'value': '1'}, {'name': '否', 'value': '2'}]},
        },
        {'key': 'Input_1', 'type': 'dInput', 'label': '代办人姓名', 'init': '', 'required': true, 'data': {'value': '0'}},
        {
          'key': 'ShowHide_1', 'type': 'dShowHide', 'label': '显隐', 'init': '',
          'data': showHide('Radio_1', '2', ['Input_1']),
        },
      ], auth: const {'Input_1': 'require'});
      final context = contextWith(data(l), fillings: fillings);
      final ref = context.refs.put('m', 'false:354', matter);
      final out = _json(await _run(const HallFillTool(), context, {'matter': ref}));
      final radio = (out['fields'] as List).firstWhere((f) => f['name'] == '是否本人办理') as Map;
      expect(radio['reveals'], {'否': ['代办人姓名（必填）']});
    });

    test('和上次一样：按记下的先后填，前一栏的值显示出来的栏照样填上', () async {
      final fillings = HallFillings();
      addTearDown(fillings.dispose);
      final l = launch([
        {
          'key': 'Radio_1', 'type': 'dRadio', 'label': '是否本人办理', 'init': [], 'required': true,
          'data': {'options': [{'name': '是', 'value': '1'}, {'name': '否', 'value': '2'}]},
        },
        {'key': 'Input_1', 'type': 'dInput', 'label': '代办人姓名', 'init': '', 'required': true, 'data': {'value': '0'}},
        {
          'key': 'ShowHide_1', 'type': 'dShowHide', 'label': '显隐', 'init': '',
          'data': showHide('Radio_1', '2', ['Input_1']),
        },
      ], auth: const {'Input_1': 'require'});
      final history = MemoryHallHistory();
      await history.record(HallRecord(
        at: DateTime(2026, 11, 20),
        matter: 354,
        fields: const {'是否本人办理': '否', '代办人姓名': '王某'},
        tables: const {},
      ));
      final context = contextWith(data(l), fillings: fillings, history: history);
      final ref = context.refs.put('m', 'false:354', matter);
      await _run(const HallFillTool(), context, {'matter': ref});
      final run = await _run(const HallFillTool(), context, {'matter': ref, 'reuse': 'last'});
      expect(run.failure, isNull, reason: run.content);
      final filling = fillings.open(354)!;
      expect(filling.textOf(filling.fieldNamed('代办人姓名')), '王某');
      expect(filling.fieldFrom(filling.fieldNamed('代办人姓名')), DateTime(2026, 11, 20));
      expect(_json(run)['missing'], isEmpty);
    });
  });
}

ReserveResourceDetail _detail({int? related}) => ReserveResourceDetail(
      id: 9,
      name: '品园三楼讨论室',
      campus: '',
      building: '',
      address: '',
      capacity: 8,
      notice: '',
      subType: 0,
      needsReason: false,
      needsTeamSize: false,
      needsCaptcha: false,
      rangeType: 'd',
      daysAhead: (0, 2),
      slotLimit: null,
      relatedMatterId: related,
      relatedMatterName: related == null ? null : '一站式学生社区空间预约申请表',
    );

/// 逻辑显隐的设置：单选 [radio] 选了 [value] 时显示 [plugins]，否则藏起来。写法照
/// 「户籍材料原件预约」的 ShowHide_52。
Map<String, Object?> showHide(String radio, String value, List<String> plugins) => {
      'num': 1,
      'keyval': {
        '{p_$radio}': {'key': radio, 'type': 'plugin', 'evalVar': '_this.keyVal.${radio}Data'},
      },
      'controls': [
        {'conkey': '0', 'setInfo': {'isShow': 0, 'isEmpty': 2, 'plugins': plugins, 'isRequired': 2}},
        {'conkey': '1', 'setInfo': {'isShow': 1, 'isEmpty': 2, 'plugins': plugins, 'isRequired': 2}},
      ],
      'conditions': [
        {'name': '其他', 'expression': '{p_$radio}!=$value'},
        {'name': '选中', 'expression': '{p_$radio}==$value'},
      ],
    };
