// 替用户办事的能力：确认卡上写的是学校那边的名字，用户不同意就不发，办完让页面重取。
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/capabilities/campus/activity_registration.dart';
import 'package:rucgo/capabilities/campus/bookings.dart';
import 'package:rucgo/capabilities/campus/card_loss.dart';
import 'package:rucgo/capabilities/campus/common.dart';
import 'package:rucgo/capabilities/campus/evaluation.dart';
import 'package:rucgo/capabilities/campus/hall_revoke.dart';
import 'package:rucgo/capabilities/campus/repairs.dart';
import 'package:rucgo/capabilities/campus/spaces.dart';
import 'package:rucgo/capabilities/campus/visitors.dart';
import 'package:rucgo/capabilities/capability.dart';
import 'package:rucgo/capabilities/registry.dart';
import 'package:rucgo/miniapp/builder/app_look.dart';
import 'package:rucgo/state/booking.dart';
import 'package:rucgo/state/campus_actions.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/state/evaluation.dart';
import 'package:rucgo/state/repair.dart';
import 'package:rucgo/state/visitor.dart';
import 'package:rucgo/systems/activities/activities_repository.dart';
import 'package:rucgo/systems/activities/activity.dart' hide Campus;
import 'package:rucgo/systems/booking/booking.dart';
import 'package:rucgo/systems/booking/booking_repository.dart';
import 'package:rucgo/systems/booking/booking_site.dart';
import 'package:rucgo/systems/booking/space_catalog.dart';
import 'package:rucgo/systems/evaluation.dart';
import 'package:rucgo/systems/hall/hall.dart';
import 'package:rucgo/systems/hall/hall_repository.dart';
import 'package:rucgo/systems/repair/repair.dart';
import 'package:rucgo/systems/repair/repair_repository.dart';
import 'package:rucgo/systems/reserve/reserve.dart';
import 'package:rucgo/systems/reserve/reserve_repository.dart';
import 'package:rucgo/systems/smartcard/smartcard.dart';
import 'package:rucgo/systems/smartcard/smartcard_repository.dart';
import 'package:rucgo/systems/visitor/visitor.dart';
import 'package:rucgo/systems/visitor/visitor_repository.dart';

class _Caller implements CapabilityCaller {
  _Caller(this.scopes);

  bool agree = true;
  final asked = <(String verb, String summary)>[];

  @override
  String get id => 'app:test';
  @override
  String get name => '测试应用';
  @override
  final Set<String> scopes;

  @override
  Future<bool> confirm(Capability capability, String summary) async {
    asked.add((capability.verb, summary));
    return agree;
  }
}

abstract class _Fake {
  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('不该用到 ${invocation.memberName}');
}

final _venue = Venue(
  site: librarySite,
  id: '1',
  name: '图书馆',
  floors: 5,
  opensAt: const Duration(hours: 8),
  closesAt: const Duration(hours: 22),
  order: 1,
  campusId: '0',
);
final _type = RoomType(venue: _venue, id: '2', name: '小组学习室', order: 1);
final _day = DateTime(2026, 12, 23);

class _Booking extends _Fake implements BookingRepository {
  final booked = <String>[];
  final cancelled = <String>[];

  @override
  Future<List<Room>> rooms({required RoomType type, required DateTime date}) async => [
        Room(
          type: type,
          id: '3',
          name: '503',
          address: '图书馆5层',
          floor: '5',
          capacity: 4,
          policy: const BookPolicy(
            minDuration: Duration(minutes: 30),
            maxDuration: Duration(hours: 2),
            minUsers: 2,
            maxUsers: 4,
            openDays: 3,
          ),
          availability: DayAvailability(
            date: date,
            opensAt: const Duration(hours: 8),
            closesAt: const Duration(hours: 22),
            slice: const Duration(minutes: 30),
            blocked: const [(from: Duration(hours: 8), to: Duration(hours: 12))],
          ),
        ),
      ];

  @override
  Future<List<UseType>> useTypes(BookingSite site) async => const [UseType(id: 'u1', name: '学习讨论', order: 1)];

  @override
  Future<List<ExtraField>> extraFields(Room room) async =>
      const [ExtraField(field: 'title', label: '主题', kind: ExtraFieldKind.line, required: true)];

  @override
  Future<List<BookingUser>> searchUsers(BookingSite site, String key) async =>
      [if (key == '2023000002') const BookingUser(username: '2023000002', fullName: '李四')];

  @override
  Future<BookingUser> verifyUser(BookingSite site, BookingUser user) async => user.withId('x9');

  @override
  Future<void> book({
    required Room room,
    required DateTime date,
    required Duration from,
    required Duration to,
    required String useTypeId,
    List<BookingUser> participants = const [],
    Map<String, String> extras = const {},
  }) async =>
      booked.add('${room.id} ${ymd(date)} ${hm(from)}-${hm(to)} $useTypeId ${participants.map((p) => p.id)} $extras');

  @override
  Future<List<Reservation>> reservations(BookingSite site, {int page = 1, int pageSize = 20}) async => [
        if (site == librarySite)
          for (final (id, status) in [('r1', 0), ('r2', 1)])
            Reservation(
              site: site,
              id: id,
              roomName: '503',
              date: _day,
              from: const Duration(hours: 14),
              to: const Duration(hours: 16),
              status: status,
              statusText: status == 0 ? '已预约' : '已取消',
              signText: '',
            ),
      ];

  @override
  Future<void> cancel(Reservation reservation) async => cancelled.add(reservation.id);
}

class _Reserve extends _Fake implements ReserveRepository {
  final cancelled = <int>[];

  @override
  Future<List<ReserveOrder>> orders({int page = 1, int pageSize = 20}) async => [
        for (final (id, ok) in [(1, true), (2, false)])
          ReserveOrder(
            id: id,
            resourceId: 9,
            resourceName: '研讨室 101',
            address: '知行 1 号楼',
            periodText: '12月23日 19:00-21:00',
            statusText: ok ? '已预约' : '已完成',
            cancellable: ok,
          ),
      ];

  @override
  Future<void> cancel(ReserveOrder order) async => cancelled.add(order.id);
}

class _Activities extends _Fake implements ActivitiesRepository {
  RegistrationAction action = RegistrationAction.register;
  final done = <String>[];

  @override
  Future<ActivityDetail> detail(int id) async => ActivityDetail(
        id: id,
        name: '通识讲座',
        summary: '',
        description: '',
        begin: DateTime(2026, 12, 25, 19),
        end: DateTime(2026, 12, 25, 21),
        location: '逸夫会堂',
        contacts: '',
        poster: null,
        needsRegistration: true,
        capacity: 100,
        registrationOpens: null,
        registrationCloses: null,
        teamOnly: false, points: 5,
        extras: const [],
        type: const ActivityType(1),
      );

  @override
  Future<RegistrationState> registration(int id) async => RegistrationState(
        action: action,
        label: action == RegistrationAction.register ? '候补报名' : '名额已满',
        note: '',
        registrationId: action == RegistrationAction.cancel ? 77 : null,
      );

  @override
  Future<String?> contactPhone() async => '13800001111';

  @override
  Future<String> register(int id) async {
    done.add('register $id');
    return '报名成功';
  }

  @override
  Future<String> cancel(int registrationId) async {
    done.add('cancel $registrationId');
    return '';
  }
}

const _campus = VisitorCampus(id: 'c1', name: '中关村校区');

class _Visitors extends _Fake implements VisitorRepository {
  VisitorRequest? sent;
  VisitorFailure? failure;
  final cancelled = <String>[];
  late final list = [_booking('o1', 'b1', '王五', 23), _booking('o2', 'b1', '王五', 24)];

  static VisitorBooking _booking(String id, String batch, String name, int day) => VisitorBooking(
        orderId: id,
        visitBatch: batch,
        name: name,
        phone: '138****1111',
        purpose: '探亲访友',
        start: DateTime(2026, 12, day),
        end: DateTime(2026, 12, day, 23, 55),
        status: VisitorStatus.valid,
        campus: '中关村校区',
        gates: '东门',
      );

  @override
  Future<List<VisitorBooking>> bookings({int past = 60, int ahead = 30}) async => [...list];

  @override
  Future<void> submit(VisitorRequest request) async {
    sent = request;
    if (failure case final f?) {
      if (f.code == 'partial') list.add(_booking('o3', 'b2', request.visitors.first.name, 25));
      throw f;
    }
    list.add(_booking('o3', 'b2', request.visitors.first.name, 25));
  }

  @override
  Future<void> cancel(VisitorBooking booking) async => cancelled.add(booking.visitBatch);
}

const _repairForm = RepairForm(
  id: 281,
  name: '校园网报修',
  description: '',
  department: '信息技术中心',
  fields: [
    RepairField(control: 'IDCode', type: RepairFieldType.identity, name: 'IDCode', label: '学工号', required: true),
    RepairField(
      control: 'Radio',
      type: RepairFieldType.choice,
      name: 'Radio_1',
      label: '故障类型',
      required: true,
      options: [RepairOption(label: '无线网络', value: 'wifi'), RepairOption(label: '有线网络', value: 'wired')],
    ),
    RepairField(control: 'Input', type: RepairFieldType.text, name: 'Input_1', label: '故障地点', required: true),
    RepairField(control: 'UploadFiles', type: RepairFieldType.files, name: 'Files_1', label: '故障照片', required: false),
    RepairField(control: 'MobilePhone', type: RepairFieldType.contact, name: 'mobilePhone', label: '手机', required: true),
  ],
);

class _Repair extends _Fake implements RepairRepository {
  final sent = <Map<String, Object>>[];
  final uploaded = <String>[];

  @override
  Future<String> upload(String path, String name) async {
    uploaded.add(name);
    return 'stored-$name';
  }

  @override
  Future<void> submit(RepairKind kind, Map<String, Object> body) async => sent.add(body);
}

class _Card extends _Fake implements SmartcardRepository {
  String status = '正常';

  @override
  Future<CardHolder> cardHolder() async => CardHolder(serial: '2023000001', name: '张三', status: status);
  @override
  Future<void> reportLoss(CardHolder holder) async => status = '挂失';
  @override
  Future<void> cancelLoss(CardHolder holder) async => status = '正常';
}

class _Hall extends _Fake implements HallRepository {
  final revoked = <int>[];

  @override
  Future<List<HallApplication>> applications({int page = 1, int pageSize = 20}) async => [
        for (final (id, ok) in [(1, true), (2, false)])
          HallApplication.fromRecord({
            ..._application,
            'instId': id,
            'revocable': ok,
          }),
      ];

  @override
  Future<void> revoke(int instId) async => revoked.add(instId);
}

/// 照 [HallApplication.toRecord] 的写法。
final _application = HallApplication(
  instId: 1,
  appId: 5,
  name: '在读证明',
  status: 0,
  statusText: '审批中',
  node: '学院审批',
  created: DateTime(2026, 12, 20, 9),
  finished: null,
  viewPage: Uri.parse('https://service.ruc.edu.cn/x'),
  thirdParty: false,
).toRecord();

final _batch = EvaluationBatch(
  const {},
  system: EvaluationSystem.undergraduate,
  id: 11,
  name: '2026 秋季期末评教',
  start: DateTime(2020),
  end: DateTime(2099),
);

class _Evaluation extends _Fake implements EvaluationSource {
  final answers = <String, EvaluationAnswers>{};
  final submitted = <String>[];

  static const _options = [
    QuestionOption(id: 1, label: 'A. 非常满意', level: '非常满意', score: 60),
    QuestionOption(id: 2, label: 'B. 满意', level: '满意', score: 50),
  ];

  @override
  Future<bool> evaluationForbidden(EvaluationBatch batch) async => false;
  @override
  Future<bool> evaluationWindowOpen(EvaluationBatch batch) async => true;

  @override
  Future<List<EvaluationCourse>> evaluationCourses(EvaluationBatch batch) async => [
        for (final (id, name) in [('a', '高等数学'), ('b', '大学英语')])
          EvaluationCourse(
            const {},
            id: id,
            name: name,
            teacher: '赵老师',
            className: '1 班',
            saved: answers.containsKey(id),
            submitted: submitted.contains(id),
          ),
      ];

  @override
  Future<(Questionnaire, EvaluationAnswers?)> evaluationForm(EvaluationBatch batch, EvaluationCourse course) async => (
        const Questionnaire({}, intro: '', questions: [
          Question({}, id: 'q1', title: '总体评价', role: QuestionRole.required, kind: QuestionKind.single, options: _options),
          Question({}, id: 'q2', title: '建议', role: QuestionRole.optional, kind: QuestionKind.text, maxLength: 10),
        ]),
        answers['${course.id}'],
      );

  @override
  Future<void> saveEvaluation(EvaluationBatch batch, EvaluationCourse course, Questionnaire form, EvaluationAnswers a) async =>
      answers['${course.id}'] = a;

  @override
  Future<void> submitEvaluations(EvaluationBatch batch, List<EvaluationCourse> courses) async =>
      submitted.addAll([for (final c in courses) '${c.id}']);
}

void main() {
  final booking = _Booking();
  final reserve = _Reserve();
  final activities = _Activities();
  final repair = _Repair();
  final card = _Card();
  final hall = _Hall();
  final evaluation = _Evaluation();
  late _Visitors visitors;
  late ProviderContainer container;
  late CapabilityRegistry registry;
  late _Caller caller;

  const typeId = 'bookingLibrary:1:2';

  setUp(() {
    visitors = _Visitors();
    container = ProviderContainer(retry: (_, _) => null, overrides: [
      bookingRepositoryProvider.overrideWithValue(booking),
      reserveRepositoryProvider.overrideWithValue(reserve),
      spaceCatalogProvider.overrideWith((ref, _) async => SpaceCatalog(
            campuses: [CampusGroup(name: '中关村校区', venues: [_venue])],
            failures: const {},
          )),
      roomTypesProvider.overrideWith((ref, _) async => [_type]),
      activitiesRepositoryProvider.overrideWithValue(activities),
      visitorRepositoryProvider.overrideWithValue(visitors),
      visitorCampusesProvider.overrideWith((ref) async => const [_campus]),
      campusRulesProvider.overrideWith((ref, _) async => const CampusRules(
            gates: [VisitorGate(id: 'g1', name: '东门'), VisitorGate(id: 'g2', name: '西门')],
            needsApprover: false,
            days: 7,
            notice: '须知',
          )),
      visitorPurposesProvider.overrideWith((ref) async => const ['探亲访友']),
      pastVisitorsProvider.overrideWith((ref) async => const [
            PastVisitor(
              name: '王五',
              phone: '13812345678',
              identityNumber: '110101199001011234',
              identityType: IdentityType.idCard,
            ),
          ]),
      repairRepositoryProvider.overrideWithValue(repair),
      repairSetupProvider.overrideWith((ref, _) async => (
            form: _repairForm,
            identity: const RepairIdentity(idCode: '2023000001', fullName: '张三', contacts: {'mobilePhone': '13800001111'}),
            route: const RepairRoute(flowId: 't2', assignees: [RepairAssignee(type: 'user', code: 'u1', name: '王工')]),
          )),
      smartcardRepositoryProvider.overrideWithValue(card),
      hallRepositoryProvider.overrideWithValue(hall),
      evaluationBatchesProvider.overrideWith((ref) async => [_batch]),
      evaluationSourceProvider.overrideWith((ref, _) => evaluation),
    ]);
    final data = CampusData(() async => container);
    registry = CapabilityRegistry([
      ...spaceCapabilities(
        () async => reserve,
        book: (room, slots) => container.read(campusActionsProvider).bookCommunity(room.id, slots, name: room.name),
        cancel: (order) => container.read(campusActionsProvider).cancelCommunity(order),
      ),
      ...bookingCapabilities(data),
      ...activityRegistrationCapabilities(data),
      ...visitorCapabilities(data),
      ...repairCapabilities(data, (caller, id) async => id == 'good' ? File('/tmp/good.jpg') : null),
      ...cardLossCapabilities(data),
      ...evaluationCapabilities(data),
      ...hallRevokeCapabilities(data),
    ]);
    caller = _Caller({for (final c in registry.all) c.scope});
  });
  tearDown(() => container.dispose());

  Matcher fails(String code, [String? said]) => throwsA(isA<CapabilityError>()
      .having((e) => e.code, 'code', code)
      .having((e) => e.message, 'message', said == null ? anything : contains(said)));

  test('会改学校那边的都要确认、有自己的摘要和按钮，权限有说法', () {
    final writes = [for (final c in registry.all) if (c.consequence != Consequence.read) c];
    expect(writes.length, 14);
    for (final c in writes) {
      expect(c.consequence.needsConfirm, isTrue, reason: c.name);
      expect(c.summarize, isNotNull, reason: c.name);
      expect(c.verb, isNot('确定'), reason: c.name);
      expect(c.scope, isNot(contains(':read')), reason: c.name);
    }
    for (final c in registry.all) {
      if (c.consequence != Consequence.read) expect(scopeLine(c.scope), isNotNull, reason: '${c.scope} 添加时没有说法');
      if (c.consequence == Consequence.read) expect(c.scope, endsWith(':read'), reason: c.name);
    }
  });

  test('用户不同意就不办', () async {
    caller.agree = false;
    await expectLater(registry.call('card.loss.report@1', null, caller), fails(CapabilityError.declined));
    await expectLater(registry.call('space.bookings.cancel@1', {'id': 'r1'}, caller), fails(CapabilityError.declined));
    expect(card.status, '正常');
    expect(booking.cancelled, isEmpty);
  });

  test('约图书馆：查到房间，按规则核对，确认卡写学校的名字', () async {
    final venues = await registry.call('space.venues.list@1', null, caller) as List;
    expect((venues.single as Map)['id'], 'bookingLibrary:1');
    final types = await registry.call('space.types.list@1', {'venue': 'bookingLibrary:1'}, caller) as List;
    expect(types, [{'id': typeId, 'name': '小组学习室'}]);
    final rooms = await registry.call('space.rooms.list@1', {'type': typeId, 'date': '2026-12-23'}, caller) as List;
    final room = (rooms.single as Map)['id'];
    expect((rooms.single as Map)['busy'], [{'from': '08:00', 'to': '12:00'}]);

    final ask = {
      'room': room,
      'date': '2026-12-23',
      'from': '14:00',
      'to': '16:00',
      'purpose': 'u1',
      'participants': ['2023000002'],
      'extras': {'title': '期末复习'},
    };
    await registry.call('space.book@1', ask, caller);
    expect(caller.asked.single, ('预约', '预约 图书馆 · 503\n12月23日 周三 14:00–16:00\n共 2 人\n参与人 李四（2023000002）\n用途：学习讨论\n主题：期末复习'));
    expect(booking.booked, ['3 2026-12-23 14:00-16:00 u1 (x9) {title: 期末复习}']);

    Future<Object?> book(Map<String, Object?> change) => registry.call('space.book@1', {...ask, ...change}, caller);
    await expectLater(book({'from': '10:00', 'to': '11:00'}), fails(CapabilityError.schoolError, '不可预约'));
    await expectLater(book({'from': '14:10'}), fails(CapabilityError.invalid, '30 分钟'));
    await expectLater(book({'to': '17:00'}), fails(CapabilityError.invalid, '30–120'));
    await expectLater(book({'participants': <String>[]}), fails(CapabilityError.invalid, '2–4 人'));
    await expectLater(book({'participants': ['404']}), fails(CapabilityError.invalid, '404'));
    await expectLater(book({'extras': <String, Object?>{}}), fails(CapabilityError.invalid, '主题'));
    await expectLater(book({'purpose': 'nope'}), fails(CapabilityError.invalid, '用途'));
    expect(booking.booked.length, 1);
    expect(caller.asked.length, 1);
  });

  test('取消预约：图书馆的与成长空间的', () async {
    await registry.call('space.bookings.cancel@1', {'id': 'r1'}, caller);
    expect(caller.asked.last, ('取消预约', '取消 503 的预约\n12月23日 周三 14:00–16:00\n取消后该时段释放，不能恢复'));
    expect(booking.cancelled, ['r1']);
    await expectLater(registry.call('space.bookings.cancel@1', {'id': 'r2'}, caller), fails(CapabilityError.schoolError));
    await expectLater(registry.call('space.bookings.cancel@1', {'id': 'zz'}, caller), fails(CapabilityError.invalid));

    await registry.call('spaces.cancel@1', {'id': 1}, caller);
    expect(reserve.cancelled, [1]);
    await expectLater(registry.call('spaces.cancel@1', {'id': 2}, caller), fails(CapabilityError.schoolError, '已完成'));
  });

  test('活动：照学校按钮的说法确认；满员、已报名不发请求', () async {
    expect(await registry.call('activities.register@1', {'id': 5}, caller), {'message': '报名成功'});
    expect(caller.asked.single.$2, '候补报名「通识讲座」\n12月25日 周五 19:00–21:00\n逸夫会堂\n联系手机：尾号 1111\n报名后可以取消');
    activities.action = RegistrationAction.none;
    await expectLater(registry.call('activities.register@1', {'id': 5}, caller), fails(CapabilityError.schoolError, '名额已满'));
    activities.action = RegistrationAction.cancel;
    await registry.call('activities.cancel@1', {'id': 5}, caller);
    expect(activities.done, ['register 5', 'cancel 77']);
  });

  test('访客：往期访客只给末四位，预约时由 App 填上；部分没约上把原因带回', () async {
    final past = await registry.call('visitor.past.list@1', null, caller) as List;
    expect(past.single, {'id': '王五/5678/1234', 'name': '王五', 'phone': '5678', 'idNumber': '1234'});
    expect('$past', isNot(contains('1381234')));

    final ask = {
      'dates': [ymd(today())],
      'gates': ['g1'],
      'purpose': '其他',
      'purposeDetail': '参观',
      'visitors': [
        {'past': '王五/5678/1234', 'plate': '京A12345'},
        {'name': '赵六', 'phone': '139 0000 2222', 'idNumber': '11010119900101222x'},
      ],
    };
    visitors.failure = const VisitorFailure('partial', '赵六 已有预约');
    final r = await registry.call('visitor.book@1', ask, caller);
    expect(r, {
      'booked': [{'id': 'o3', 'name': '王五', 'date': '2026-12-25'}],
      'message': '赵六 已有预约',
    });
    expect(visitors.sent!.visitors.first.identityNumber, '110101199001011234');
    expect(visitors.sent!.visitors.last.identityNumber, '11010119900101222X');
    final summary = caller.asked.single.$2;
    expect(summary, contains('王五，手机尾号 5678，证件尾号 1234，车牌 京A12345'));
    expect(summary, contains('校门：中关村校区 东门'));
    expect(summary, contains('事由：参观'));
    expect(summary, isNot(contains('13812345678')));

    visitors.failure = const VisitorFailure('9', '超出人数');
    await expectLater(registry.call('visitor.book@1', ask, caller), fails(CapabilityError.schoolError, '超出人数'));
    await expectLater(registry.call('visitor.book@1', {...ask, 'dates': ['2020-01-01']}, caller), fails(CapabilityError.invalid));
    await expectLater(registry.call('visitor.book@1', {...ask, 'gates': ['g9']}, caller), fails(CapabilityError.invalid));

    await registry.call('visitor.cancel@1', {'id': 'o2'}, caller);
    expect(caller.asked.last.$2, '取消 王五 的入校预约\n12月23日 周三、12月24日 周四\n同一次提交的几天、几位一起取消，不能恢复');
    expect(visitors.cancelled, ['b1']);
  });

  test('报修：按表核对，联系方式用登记的，照片确认后才上传', () async {
    final form = await registry.call('repair.form.get@1', {'kind': 'network'}, caller) as Map;
    expect([for (final f in form['fields'] as List) (f as Map)['name']], ['Radio_1', 'Input_1', 'Files_1', 'mobilePhone']);
    expect('$form', isNot(contains('13800001111')));

    final values = {'Radio_1': 'wifi', 'Input_1': '知行 1 号楼 532', 'Files_1': ['good']};
    caller.agree = false;
    await expectLater(registry.call('repair.submit@1', {'kind': 'network', 'values': values}, caller), fails(CapabilityError.declined));
    expect(repair.uploaded, isEmpty);
    caller.agree = true;
    await registry.call('repair.submit@1', {'kind': 'network', 'values': values}, caller);
    expect(caller.asked.last,
        ('提交', '提交「校园网报修」给信息技术中心\n故障类型：无线网络\n故障地点：知行 1 号楼 532\n故障照片：1 张\n手机：13800001111'));
    expect(repair.sent.single['bizData'], {
      'IDCode': '2023000001',
      'Radio_1': 'wifi',
      'Input_1': '知行 1 号楼 532',
      'Files_1': ['stored-good.jpg'],
      'mobilePhone': '13800001111',
    });

    Future<Object?> submit(Map<String, Object?> v) => registry.call('repair.submit@1', {'kind': 'network', 'values': v}, caller);
    await expectLater(submit({'Radio_1': 'wifi'}), fails(CapabilityError.invalid, '故障地点'));
    await expectLater(submit({...values, 'Radio_1': 'x'}), fails(CapabilityError.invalid, '无线网络'));
    await expectLater(submit({...values, 'IDCode': '1'}), fails(CapabilityError.invalid, 'IDCode'));
    await expectLater(submit({...values, 'Files_1': ['bad']}), fails(CapabilityError.invalid, 'bad'));
    expect(repair.sent.length, 1);
  });

  test('挂失、解挂：已是那个状态就不再办', () async {
    await expectLater(registry.call('card.loss.cancel@1', null, caller), fails(CapabilityError.schoolError, '没有挂失'));
    await registry.call('card.loss.report@1', null, caller);
    expect(caller.asked.single, ('挂失', '挂失校园卡（学工号尾号 0001）\n挂失后不能消费，可以再解挂'));
    expect(await registry.call('card.loss.get@1', null, caller), {'lost': true, 'status': '挂失'});
    await expectLater(registry.call('card.loss.report@1', null, caller), fails(CapabilityError.schoolError, '已挂失'));
    await registry.call('card.loss.cancel@1', null, caller);
    expect(card.status, '正常');
  });

  test('评教：先保存再提交，确认卡写学校算出的得分', () async {
    Future<Object?> save(Map<String, Object?> answers) => registry.call('evaluation.save@1', {
          'batch': '11',
          'items': [
            {'course': 'a', 'answers': answers},
          ],
        }, caller);
    await expectLater(registry.call('evaluation.submit@1', {'batch': '11', 'courses': ['a']}, caller),
        fails(CapabilityError.schoolError, '还没有保存'));
    await expectLater(save({}), fails(CapabilityError.invalid, 'q1'));
    await expectLater(save({'q1': {'options': ['9']}}), fails(CapabilityError.invalid));
    await expectLater(save({'q1': {'options': ['1']}, 'q2': {'text': '太长太长太长太长太长太长'}}), fails(CapabilityError.invalid, '10 字'));

    final answers = {'q1': {'options': ['1']}, 'q2': {'text': '讲得清楚'}};
    expect(await save(answers), {'saved': ['a']});
    expect(caller.asked.last.$2, '保存「2026 秋季期末评教」1 门课的评价\n高等数学（赵老师）：总分 60/60，各项都选「非常满意」，评语：讲得清楚\n提交前可以修改');
    final form = await registry.call('evaluation.form.get@1', {'batch': '11', 'course': 'a'}, caller) as Map;
    expect(form['answers'], answers);

    expect(await registry.call('evaluation.submit@1', {'batch': '11', 'courses': ['a']}, caller), {'submitted': ['a']});
    expect(caller.asked.last.$2, allOf(contains('高等数学（赵老师）：总分 60/60'), endsWith('提交后不能修改')));
    await expectLater(save(answers), fails(CapabilityError.schoolError, '已提交'));
  });

  test('撤回申请：只能撤学校说能撤的', () async {
    await registry.call('hall.applications.revoke@1', {'id': 1}, caller);
    expect(caller.asked.single, ('撤回申请', '撤回「在读证明」，12月20日 周日提交，现在在「学院审批」。撤回后要重新提交。'));
    expect(hall.revoked, [1]);
    await expectLater(registry.call('hall.applications.revoke@1', {'id': 2}, caller), fails(CapabilityError.schoolError, '审批中'));
  });
}
