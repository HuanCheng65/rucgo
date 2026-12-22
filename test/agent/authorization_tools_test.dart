/// 写操作经过授权关：各办理方式下预约、取消、提交的走向。
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/actions.dart';
import 'package:rucgo/agent/authorization.dart';
import 'package:rucgo/agent/chat.dart';
import 'package:rucgo/agent/hall_filling.dart';
import 'package:rucgo/agent/intent_check.dart';
import 'package:rucgo/agent/results.dart';
import 'package:rucgo/agent/tool.dart';
import 'package:rucgo/agent/tools/booking_cancel.dart';
import 'package:rucgo/agent/tools/hall_fill.dart';
import 'package:rucgo/agent/tools/space_book.dart';
import 'package:rucgo/systems/booking/booking.dart';
import 'package:rucgo/systems/booking/booking_site.dart';
import 'package:rucgo/systems/hall/form.dart';
import 'package:rucgo/systems/hall/form_draft.dart';
import 'package:rucgo/systems/hall/hall.dart';

import '../support/hall_engine.dart';
import '../support/hall_forms.dart';
import 'fake_data.dart';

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

Map<String, dynamic> _json(ToolRun run) => jsonDecode(run.content) as Map<String, dynamic>;

void main() {
  late List<String> calls;
  late List<Reservation> records;

  FakeData bookingData() {
    calls = [];
    records = [];
    return FakeData(
      reservationList: () async => records,
      onRooms: (_, _) async => [_room()],
      onRoomForm: (_) async => _useTypes,
      onBookingUser: (site, n) async => BookingUser(username: n, fullName: '同学', id: 'id-$n'),
      onBookRoom: (room, date, from, to, useType, people, extras) async {
        calls.add('book ${room.name} ${from.inHours}-${to.inHours}');
        records = [...records, _reservation('new', from: from, to: to)];
      },
      onCancelReservation: (r) async => calls.add('cancel ${r.id}'),
    );
  }

  Future<ToolRun> book(ToolContext context, AuthSession session, {String to = '16:00'}) {
    final ref = context.refs.put('sp', 'room', RoomLink(_room(), _day));
    return ToolBox([const SpaceBookTool()], context: context, authorization: session).run(ToolCall(
      id: 'c',
      name: 'space_book',
      arguments: jsonEncode({
        'space': ref,
        'date': '2026-12-01',
        'from': '14:00',
        'to': to,
        'participants': ['2023000001'],
        'purpose': '小组作业',
      }),
    ));
  }

  test('每次确认：预约做成待确认卡片，按「预约」才约；勾了始终允许，办成时交出规则', () async {
    final store = MemoryAuthStore(const AuthSettings(mode: AuthMode.ask));
    final context = contextWith(bookingData(), auth: store);
    final run = await book(context, testAuthSession(store));
    final out = _json(run);
    expect(out['booked'], false);
    expect(out['waiting_for_user'], contains('按「预约」后才会预约'));
    expect(calls, isEmpty);
    expect(run.auth, isNull, reason: '按办理方式做成卡片，不是拦下');
    final pending = (run.output!.cards.single as PendingBookingCard).booking;
    expect(pending.participants, ['2023000001']);
    expect(pending.purpose, '小组作业');
    expect(pending.confirm.scope?.place, '图书馆');
    expect(pending.confirm.scope?.subject, '研讨间');
    PendingConfirm? confirmed;
    pending.confirm.onConfirmed = (p) => confirmed = p;
    CardActed? acted;
    pending.onActed = (a) => acted = a;
    pending.confirm.toggleAllow();
    await pending.book();
    expect(calls, ['book B301 14-16']);
    expect(pending.state, PendingBookingState.booked);
    expect(pending.result!.cards.single, isA<SpaceBookedCard>());
    expect(confirmed?.allow, isTrue);
    expect(acted?.kind, CardActionKind.confirmBooking);
    expect(acted?.done, contains('预约 图书馆 · B301'));
  });

  test('每次确认：按「暂不预约」不约，记一笔', () async {
    final store = MemoryAuthStore(const AuthSettings(mode: AuthMode.ask));
    final context = contextWith(bookingData(), auth: store);
    final pending = ((await book(context, testAuthSession(store))).output!.cards.single as PendingBookingCard).booking;
    CardActed? acted;
    pending.onActed = (a) => acted = a;
    pending.decline();
    expect(pending.state, PendingBookingState.declined);
    expect(calls, isEmpty);
    expect(acted?.kind, CardActionKind.declined);
  });

  test('自动模式：核对看到用真实数据写成的一句话，通过就直接约', () async {
    final store = MemoryAuthStore();
    final model = ScriptedCheckModel(['是']);
    final context = contextWith(bookingData(), auth: store);
    final run = await book(context, testAuthSession(store, model: model));
    expect(_json(run)['booked'], true);
    expect(calls, ['book B301 14-16']);
    expect(
      model.requests.single.last.content,
      contains('<待核对>\n预约 图书馆 · B301，2026-12-01（周二）14:00-16:00，共 2 人，参与人 同学（2023000001），用途：小组作业\n</待核对>'),
    );
    expect(model.requests.single.last.content, isNot(contains('sp_')));
  });

  test('自动模式：没通过就不约，理由与改法退回给助手，过程行写原因', () async {
    final store = MemoryAuthStore();
    final model = ScriptedCheckModel(['否', '理由：用户说两小时，这一步是三小时\n改法：改成两小时以内\n结论：否']);
    final context = contextWith(bookingData(), auth: store);
    final run = await book(context, testAuthSession(store, model: model), to: '17:00');
    final out = _json(run);
    expect(calls, isEmpty);
    expect(out['not_authorized'], contains('用户说两小时，这一步是三小时'));
    expect(out['how_to_pass'], '改成两小时以内');
    expect(out['next'], contains('ask_user'));
    expect(run.auth?.kind, AuthNoteKind.denied);
    expect(run.failure, isNull);
  });

  test('自动模式：核对出错，做成卡片并在过程行写明没核对成', () async {
    final store = MemoryAuthStore();
    final context = contextWith(bookingData(), auth: store);
    final run = await book(context, testAuthSession(store, model: ScriptedCheckModel([Exception('连接超时')])));
    expect(_json(run)['authorization'], contains('没能完成核对'));
    expect(run.output!.cards.single, isA<PendingBookingCard>());
    expect(run.auth?.kind, AuthNoteKind.checkFailed);
    expect(run.auth?.detail, contains('连接超时'));
    expect(calls, isEmpty);
  });

  test('核对途中用户按了停止：结论回来时不再办理', () async {
    final store = MemoryAuthStore();
    final release = Completer<void>();
    final stop = Completer<void>();
    final model = _Waiting(release.future);
    final context = contextWith(bookingData(), auth: store);
    final ref = context.refs.put('sp', 'room', RoomLink(_room(), _day));
    final running = ToolBox([const SpaceBookTool()], context: context, authorization: testAuthSession(store, model: model)).run(
      ToolCall(
        id: 'c',
        name: 'space_book',
        arguments: jsonEncode({'space': ref, 'date': '2026-12-01', 'from': '14:00', 'to': '16:00', 'purpose': '小组作业'}),
      ),
      cancelled: stop.future,
    );
    await pumpEventQueue();
    stop.complete();
    release.complete();
    final run = await running;
    expect(run.failure, contains('没有办理'));
    expect(calls, isEmpty);
  });

  test('全部直接办理：取消预约直接取消，卡片是已取消', () async {
    final store = MemoryAuthStore(const AuthSettings(mode: AuthMode.all));
    final context = contextWith(bookingData(), auth: store);
    context.refs.put('bk', 'x', RoomRecord(_reservation('a')));
    final run = await ToolBox([const BookingCancelTool()], context: context, authorization: testAuthSession(store))
        .run(const ToolCall(id: 'c', name: 'booking_cancel', arguments: '{"booking":"bk_1"}'));
    expect(_json(run)['cancelled'], true);
    expect(calls, ['cancel a']);
    expect((run.output!.cards.single as CancelBookingCard).cancellation.state, CancellationState.cancelled);
  });

  group('hall_submit', () {
    const matter = HallFormMatter(id: 354, name: '户籍材料扫描件线上办理申请', departments: ['保卫处'], views: 0, guide: '', pcOnly: false);
    final fields = <Map<String, Object?>>[
      {'key': 'User_1', 'type': 'dUser', 'label': '姓名', 'init': '', 'data': {}},
      {'key': 'Input_1', 'type': 'dInput', 'label': '联系电话', 'init': '', 'required': true, 'data': {'value': '0'}},
      {
        'key': 'Radio_9', 'type': 'dRadio', 'label': '本人承诺', 'init': [], 'required': true,
        'data': {'options': [{'name': '本人确认所填信息属实', 'value': '1'}]},
      },
    ];
    final launch = HallLaunch(
      appId: 354,
      name: matter.name,
      forms: [HallLaunchForm(form: parseHallForm(syntheticForm(fields), const {}), prefill: const {'User_1': '张三'})],
      submitText: '',
      successText: '',
      departId: 1,
      entry: matter.entry,
    );

    test('声明没确认不提交；第一次提交一律给预览卡；之后核对通过直接提交，回执上能撤回', () async {
      final fillings = HallFillings();
      addTearDown(fillings.dispose);
      var submits = 0;
      var listed = 0;
      final revoked = <int>[];
      final application = HallApplication(
        instId: 9001, appId: 354, name: matter.name, status: 0, statusText: '进行中', node: null,
        created: DateTime(2026, 11, 30), finished: null, viewPage: Uri.parse('https://service.ruc.edu.cn/'), thirdParty: false, revocable: true,
      );
      final data = FakeData(
        matters: () async => const [matter],
        onHallLaunch: (_) async => launch,
        onHallDraft: (l) async => HallDraft.start(
          await startTestEngine(),
          [for (final f in l.forms) f.form as HallForm],
          {for (final f in l.forms) (f.form as HallForm).id: f.prefill},
          appId: l.appId,
        ),
        // 每次提交前记一次、提交后认一次：提交后的那次多出这一条。
        applications: () async {
          final before = listed.isEven;
          listed++;
          return before ? const [] : [application];
        },
        onHallSubmit: (_, _) async {
          submits++;
          return HallSubmitOutcome.done;
        },
      )..onHallRevoke = (id) async => revoked.add(id);
      final store = MemoryAuthStore();
      final model = ScriptedCheckModel(['是']);
      final context = contextWith(data, fillings: fillings, auth: store);
      final box = ToolBox(const [HallFillTool(), HallSubmitTool()], context: context, authorization: testAuthSession(store, model: model));
      Future<ToolRun> call(String name, Map<String, Object?> args) =>
          box.run(ToolCall(id: 'c', name: name, arguments: jsonEncode(args)));
      final ref = context.refs.put('m', 'false:354', matter);

      final fill = await call('hall_fill', {'matter': ref, 'fields': {'联系电话': '13800000000'}});
      // 须知与声明只列在申请卡上，不另放确认卡。
      expect(fill.output!.cards.whereType<DeclarationCard>(), isEmpty);

      // 声明没确认、助手自己要提交：不提交，另放一张确认卡挡住。
      final held = await call('hall_submit', {'matter': ref});
      expect(_json(held)['not_submitted'], contains('确认这个事项的须知与本人声明'));
      final declaration = held.output!.cards.whereType<DeclarationCard>().single.declaration;
      await declaration.confirm();
      expect((await store.read()).declared(354, declaration.record.digest), isTrue);

      // 第一次提交：预览卡，不核对。
      final first = await call('hall_submit', {'matter': ref});
      expect(_json(first)['waiting_for_user'], contains('按「提交申请」才会提交'));
      expect(submits, 0);
      expect(model.requests, isEmpty);
      final filling = first.output!.cards.whereType<HallFillCard>().single.filling;
      expect(filling.pending, isNotNull);
      await filling.confirmAll();
      await filling.submit();
      expect(submits, 1);
      expect(filling.pending, isNull);
      expect((await store.read()).submitted, {354});
      expect(filling.canRevoke, isTrue);
      await filling.revoke();
      expect(revoked, [9001]);
      expect(filling.state, HallFillState.revoked);

      // 之后同一事项：核对通过就直接提交，结果是回执。直接提交不算用户在卡片上按的。
      final refill = await call('hall_fill', {'matter': ref, 'fields': {'联系电话': '13800000001'}});
      refill.output!.cards.whereType<HallFillCard>().single.filling.onActed = (a) => fail('直接提交不该记成按卡片：${a.modelNote}');
      final second = await call('hall_submit', {'matter': ref});
      expect(_json(second)['submitted'], true, reason: second.content);
      expect(_json(second)['receipt'], contains('已提交'));
      expect(submits, 2);
      expect(
        model.requests.single.last.content,
        contains('提交「户籍材料扫描件线上办理申请」申请（交给保卫处审核），提交后撤不回；各栏：姓名=张三；联系电话=13800000001'),
      );
    });

    test('在申请卡上按「提交申请」即记下确认：原文不变，之后助手再提交不再放确认卡', () async {
      final fillings = HallFillings();
      addTearDown(fillings.dispose);
      var submits = 0;
      final data = FakeData(
        matters: () async => const [matter],
        onHallLaunch: (_) async => launch,
        onHallDraft: (l) async => HallDraft.start(
          await startTestEngine(),
          [for (final f in l.forms) f.form as HallForm],
          {for (final f in l.forms) (f.form as HallForm).id: f.prefill},
          appId: l.appId,
        ),
        applications: () async => const [],
        onHallSubmit: (_, _) async {
          submits++;
          return HallSubmitOutcome.done;
        },
      );
      final store = MemoryAuthStore();
      final context = contextWith(data, fillings: fillings, auth: store);
      final box = ToolBox(const [HallFillTool(), HallSubmitTool()], context: context, authorization: testAuthSession(store, model: ScriptedCheckModel(['是'])));
      Future<ToolRun> call(String name, Map<String, Object?> args) =>
          box.run(ToolCall(id: 'c', name: name, arguments: jsonEncode(args)));
      final ref = context.refs.put('m', 'false:354', matter);

      final fill = await call('hall_fill', {'matter': ref, 'fields': {'联系电话': '13800000000'}});
      expect(fill.output!.cards.whereType<DeclarationCard>(), isEmpty);
      expect(_json(fill)['declarations'], contains('按「提交申请」即确认'));
      final filling = fill.output!.cards.whereType<HallFillCard>().single.filling;
      await filling.confirmAll();
      await filling.submit();
      expect(submits, 1);
      final digest = filling.declarationDigest;
      // 记下是不等待的：让它落地。
      await pumpEventQueue();
      expect((await store.read()).declared(354, digest), isTrue);

      final refill = await call('hall_fill', {'matter': ref, 'fields': {'联系电话': '13800000001'}});
      expect(_json(refill)['declarations'], '须知与本人声明用户已经确认过。');
      final second = await call('hall_submit', {'matter': ref});
      expect(second.output!.cards.whereType<DeclarationCard>(), isEmpty);
      expect(_json(second)['submitted'], true, reason: second.content);
      expect(submits, 2);
    });
  });
}

/// 等 [release] 完成才答「是」的核对模型。
class _Waiting implements CheckModel {
  _Waiting(this.release);

  final Future<void> release;

  @override
  Future<String> answer(List<ChatMessage> messages, {required int maxTokens}) async {
    await release;
    return '是';
  }
}
