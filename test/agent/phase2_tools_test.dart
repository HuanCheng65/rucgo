/// 第 2 期写操作工具：活动、访客、挂失、评教，以及取消扩到活动与访客。各自经过授权关。
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/actions.dart';
import 'package:rucgo/agent/authorization.dart';
import 'package:rucgo/agent/chat.dart';
import 'package:rucgo/agent/intent_check.dart';
import 'package:rucgo/agent/results.dart';
import 'package:rucgo/agent/tool.dart';
import 'package:rucgo/agent/tools/activities.dart';
import 'package:rucgo/agent/tools/booking_cancel.dart';
import 'package:rucgo/agent/tools/card_loss.dart';
import 'package:rucgo/agent/tools/evaluation.dart';
import 'package:rucgo/agent/tools/visitor_book.dart';
import 'package:rucgo/state/activities.dart' show ScoreBreakdown;
import 'package:rucgo/state/evaluation.dart' show EvaluationRound;
import 'package:rucgo/systems/activities/activity.dart';
import 'package:rucgo/systems/smartcard/smartcard.dart';
import 'package:rucgo/systems/undergraduate/evaluation.dart';
import 'package:rucgo/systems/visitor/visitor.dart';

import 'fake_data.dart';

Map<String, dynamic> _json(ToolRun run) => jsonDecode(run.content) as Map<String, dynamic>;

Future<ToolRun> _call(ToolContext context, AgentTool tool, Map<String, Object?> args, {CheckModel? check}) =>
    ToolBox([tool], context: context, authorization: testAuthSession(context.auth, model: check))
        .run(ToolCall(id: 'c', name: tool.name, arguments: jsonEncode(args)));

ToolContext _context(FakeData data, {AuthMode mode = AuthMode.reversible, List<String> said = const []}) => ToolContext(
      data: data,
      refs: RefTable(),
      now: testNow,
      auth: MemoryAuthStore(AuthSettings(mode: mode)),
      said: said,
    );

final _lecture = ActivitySummary(
  id: 7,
  name: '形势与政策讲座：数字经济',
  begin: DateTime(2026, 12, 3, 14),
  end: DateTime(2026, 12, 3, 16),
  location: '明德堂',
  poster: null,
  type: const ActivityType(95, 22, 108),
  campus: null,
  awardsPoints: true, points: 5,
  progress: '报名中',
  registration: '进行中', seats: Seats.left,
  capacity: 200,
  registered: 50,
);

ActivityDetail _detail({bool teamOnly = false}) => ActivityDetail(
      id: 7,
      name: _lecture.name,
      summary: '',
      description: '',
      begin: _lecture.begin,
      end: _lecture.end,
      location: _lecture.location,
      contacts: '',
      poster: null,
      needsRegistration: true,
      capacity: 200,
      registrationOpens: null,
      registrationCloses: null,
      teamOnly: teamOnly, points: 5,
      extras: const [],
      type: _lecture.type,
    );

RegistrationState _state(RegistrationAction action, {String label = '我要报名', int? id}) =>
    RegistrationState(action: action, label: label, note: '', registrationId: id);

FakeData _activities({required List<String> calls, RegistrationAction start = RegistrationAction.register, String? phone = '13800001234'}) {
  var registered = start == RegistrationAction.cancel;
  return FakeData()
    ..onUpcomingActivities = (() async => [_lecture])
    ..onActivityDetail = ((_) async => _detail())
    ..onActivityRegistration = ((_) async => registered ? _state(RegistrationAction.cancel, label: '取消报名', id: 55) : _state(start))
    ..onActivityContactPhone = (() async => phone)
    ..onActivityTypeNames = (() async => {const ActivityKind(3, 108): '形势与政策讲座'})
    ..onRegisterActivity = ((id) async {
      calls.add('register $id');
      registered = true;
      return '报名成功';
    })
    ..onCancelActivity = ((id) async {
      calls.add('cancel $id');
      registered = false;
      return '已取消';
    })
    ..onJoinedActivities = (() async => [
          JoinedActivity(id: 7, name: _lecture.name, begin: _lecture.begin, end: _lecture.end, location: '明德堂', poster: null, type: _lecture.type),
        ])
    ..onActivityScores = (() async => ScoreBreakdown([
          (
            record: ScoreRecord(activityId: 1, activity: '读书会', smallType: 22, category: '', kind: '参与分', score: 2, time: DateTime(2026, 10, 1)),
            kind: const ActivityKind(3, 108),
          ),
        ]));
}

void main() {
  group('活动', () {
    test('activity_search：近期活动给 ac_ 编号与 view；积分按类别；报过的', () async {
      final context = _context(_activities(calls: []));
      final upcoming = _json(await _call(context, const ActivitySearchTool(), {}));
      expect(upcoming['activities'], [
        {'id': 'ac_1', 'name': _lecture.name, 'time': '2026-12-03（周四）14:00-16:00', 'place': '明德堂', 'kind': '形势与政策讲座', 'registration': '进行中', 'seats_left': true, 'points': 5},
      ]);
      expect(upcoming['view'], '<list refs="ac_1"/>');
      final scores = _json(await _call(context, const ActivitySearchTool(), {'scope': 'scores'}));
      expect(scores['total'], 2);
      expect(scores['by_kind'], [{'kind': '形势与政策讲座', 'points': 2, 'records': 1}]);
      final joined = _json(await _call(context, const ActivitySearchTool(), {'scope': 'joined'}));
      expect((joined['activities'] as List).single['over'], false);
    });

    test('activity_search：传 activity 给简介；链接、图片、海报编号；接着能报名', () async {
      final data = _activities(calls: [])
        ..onActivityDetail = ((id) async => ActivityDetail(
              id: id, name: _lecture.name, summary: '讲座简介', location: '明德堂',
              description: '<p>主讲人介绍。</p><p><a href="/files/a.pdf">日程.pdf</a></p><p><img src="/upload/x.png" alt="流程"></p>',
              begin: _lecture.begin, end: _lecture.end, contacts: '王老师', poster: Uri.parse('https://xwzx.ruc.edu.cn/upload/poster.jpg'),
              needsRegistration: true, capacity: 200, registrationOpens: DateTime(2026, 12, 1, 9), registrationCloses: null,
              teamOnly: false, points: 5, extras: const [(label: '主讲人', value: '李老师')], type: _lecture.type,
            ));
      final context = _context(data);
      await _call(context, const ActivitySearchTool(), {});
      const tool = ActivitySearchTool();
      final run = await _call(context, tool, {'activity': 'ac_1'});
      final json = _json(run);
      final a = json['activity'] as Map;
      expect(a['id'], 'ac_1');
      expect(a['time'], '2026-12-03（周四）14:00-16:00');
      expect(a['registration_opens'], '2026-12-01 09:00');
      expect(a.containsKey('registration_closes'), isFalse);
      expect(a['contacts'], '王老师');
      expect(a['more'], {'主讲人': '李老师'});
      expect(a['content'], allOf(contains('主讲人介绍。'), contains('f_1'), contains('img_1')));
      expect(a['poster'], 'img_2');
      expect(json['view'], '<list refs="ac_1"/>');
      expect(tool.leadsTo(run.output!), ['activity_join']);
      expect(_json(await _call(context, tool, {'activity': 'ac_9'}))['error'], contains('ac_9'));
    });

    test('activity_search：按日期筛在截条数之前；超过上限时写明还有没列出的', () async {
      ActivitySummary at(int id, String name, DateTime begin, DateTime end) => ActivitySummary(
            id: id,
            name: name,
            begin: begin,
            end: end,
            location: '立德楼811',
            poster: null,
            type: _lecture.type,
            campus: null,
            awardsPoints: false, points: null,
            progress: '报名中',
            registration: '进行中', seats: Seats.left,
            capacity: 100,
            registered: 0,
          );
      final list = [
        at(1, '苏州校区行程', DateTime(2026, 11, 30, 8), DateTime(2026, 12, 9, 17)),
        for (var i = 0; i < 24; i++) at(10 + i, '读书会 $i', DateTime(2026, 12, 3 + i ~/ 4, 9 + i % 4), DateTime(2026, 12, 3 + i ~/ 4, 10 + i % 4)),
        at(2, '尼采《查拉图斯特拉如是说》哲学与创作第二讲', DateTime(2026, 12, 9, 9), DateTime(2026, 12, 9, 12, 30)),
        at(3, '科普启航｜2026年12月9日科普宣讲', DateTime(2026, 12, 9, 13, 30), DateTime(2026, 12, 9, 16)),
        at(4, '第三讲', DateTime(2026, 12, 10, 9), DateTime(2026, 12, 10, 12, 30)),
      ];
      final data = _activities(calls: [])..onUpcomingActivities = (() async => list);

      final all = _json(await _call(_context(data), const ActivitySearchTool(), {}));
      expect((all['activities'] as List).length, ActivitySearchTool.maxItems);
      expect(all['total'], list.length);
      expect(all['more'], contains('只列出最早的'));

      final day = _json(await _call(_context(data), const ActivitySearchTool(), {'from': '2026-12-09', 'to': '2026-12-09'}));
      expect([for (final a in day['activities'] as List) a['name']], ['苏州校区行程', list[25].name, list[26].name]);
      expect(day.containsKey('truncated'), false);

      final span = _json(await _call(_context(data), const ActivitySearchTool(), {'from': '2026-12-09', 'to': '2026-12-10'}));
      expect((span['activities'] as List).length, 4);

      final none = _json(await _call(_context(data), const ActivitySearchTool(), {'from': '2026-12-20'}));
      expect(none['activities'], isEmpty);
      expect(none['note'], '还没结束的活动里没有2026-12-20 当天的');
    });

    test('activity_join：可撤销档直接报，卡上能取消；按的是学校给的按钮字；始终允许按类别', () async {
      final calls = <String>[];
      final context = _context(_activities(calls: calls));
      await _call(context, const ActivitySearchTool(), {});
      final run = await _call(context, const ActivityJoinTool(), {'activity': 'ac_1'});
      expect(_json(run)['status'], 'done', reason: run.content);
      expect(calls, ['register 7']);
      final result = (run.output!.cards.single as ActionResultCard).result;
      expect(result.canUndo, isTrue);
      await result.undoIt();
      expect(calls, ['register 7', 'cancel 55']);
      expect(result.state, ActionResultState.undone);
    });

    test('activity_join：每次确认档放待确认卡片，主键用学校给的「候补报名」；自动模式核对看到按钮字与手机尾号', () async {
      final calls = <String>[];
      final data = _activities(calls: calls)..onActivityRegistration = ((_) async => _state(RegistrationAction.register, label: '候补报名'));
      final ask = _context(data, mode: AuthMode.ask);
      await _call(ask, const ActivitySearchTool(), {});
      final pending = (await _call(ask, const ActivityJoinTool(), {'activity': 'ac_1'})).output!.cards.single as PendingActionCard;
      expect(pending.action.confirmLabel, '候补报名');
      expect(pending.action.confirm.scope?.subject, '形势与政策讲座');
      expect(calls, isEmpty);

      final check = ScriptedCheckModel(['是']);
      final auto = _context(data, mode: AuthMode.auto);
      await _call(auto, const ActivitySearchTool(), {});
      await _call(auto, const ActivityJoinTool(), {'activity': 'ac_1'}, check: check);
      expect(check.requests.single.last.content, contains('候补报名「形势与政策讲座：数字经济」，2026-12-03（周四）14:00-16:00，明德堂，联系手机：尾号 1234'));
    });

    test('activity_join：已报过、只能团队报名、没登记手机号的不报', () async {
      final calls = <String>[];
      final already = _context(_activities(calls: calls, start: RegistrationAction.cancel));
      await _call(already, const ActivitySearchTool(), {});
      expect(_json(await _call(already, const ActivityJoinTool(), {'activity': 'ac_1'}))['note'], contains('之前已经报名'));

      final noPhone = _context(_activities(calls: calls, phone: null));
      await _call(noPhone, const ActivitySearchTool(), {});
      expect((await _call(noPhone, const ActivityJoinTool(), {'activity': 'ac_1'})).failure, contains('手机号'));

      final team = _context(_activities(calls: calls)..onActivityDetail = ((_) async => _detail(teamOnly: true)));
      await _call(team, const ActivitySearchTool(), {});
      expect((await _call(team, const ActivityJoinTool(), {'activity': 'ac_1'})).failure, contains('团队报名'));
      expect(calls, isEmpty);
    });
  });

  group('访客预约', () {
    const campus = VisitorCampus(id: 'c1', name: '中关村校区');
    late List<String> calls;
    late List<VisitorBooking> bookings;

    FakeData visitors({bool approval = false}) {
      calls = [];
      bookings = [];
      return FakeData()
        ..onVisitorCampuses = (() async => [campus])
        ..onVisitorRules = ((_) async => CampusRules(
              gates: const [VisitorGate(id: 'g1', name: '东门')],
              needsApprover: approval,
              days: 7,
              notice: '',
            ))
        ..onVisitorPurposes = (() async => ['参访游玩', '会议培训'])
        ..onVisitorApprovers = (() async => [const VisitorApprover(id: 'a1', name: '王老师')])
        ..onPastVisitors = (() async => [
              const PastVisitor(name: '李华', phone: '13900005678', identityNumber: '110101199001011234', identityType: IdentityType.idCard),
            ])
        ..onVisitorBookings = (() async => bookings)
        ..onSubmitVisitor = ((request) async {
          calls.add('submit ${[for (final v in request.visitors) v.name].join(',')} ${request.days.length}天');
          bookings = [
            for (final v in request.visitors)
              VisitorBooking(
                orderId: 'o-${v.name}',
                visitBatch: 'batch1',
                name: v.name,
                phone: '139****5678',
                purpose: request.purpose,
                start: request.days.first,
                end: request.days.first.add(const Duration(hours: 23)),
                status: approval ? VisitorStatus.pending : VisitorStatus.valid,
                campus: campus.name,
                gates: '东门',
              ),
          ];
        })
        ..onCancelVisitor = ((b) async => calls.add('cancel ${b.visitBatch}'));
    }

    test('不给访客时只列出往期访客，手机号与证件号只给末尾几位', () async {
      final run = await _call(_context(visitors()), const VisitorBookTool(), {});
      final out = _json(run);
      expect(out['status'], isNull);
      expect(out['next'], contains('没有预约'));
      expect(out['past_visitors'], [
        {'id': 'pv_1', 'name': '李华', 'phone': '尾号 5678', 'id_number': '尾号 1234'},
      ]);
      expect(run.content, isNot(contains('13900005678')));
      expect(run.content, isNot(contains('110101199001011234')));
    });

    test('往期访客直接约；核对看到的是来源与末尾几位；卡上能整批取消', () async {
      final check = ScriptedCheckModel(['是']);
      final context = _context(visitors(), mode: AuthMode.auto, said: ['帮李华约明天进校参观']);
      await _call(context, const VisitorBookTool(), {});
      final run = await _call(
        context,
        const VisitorBookTool(),
        {'visitors': [{'past': 'pv_1'}], 'dates': ['2026-12-01'], 'purpose': '参访游玩'},
        check: check,
      );
      expect(_json(run)['status'], 'done', reason: run.content);
      expect(calls, ['submit 李华 1天']);
      final intent = check.requests.single.last.content;
      expect(intent, contains('李华（往期访客），手机尾号 5678，证件尾号 1234'));
      expect(intent, isNot(contains('13900005678')));
      final result = (run.output!.cards.single as ActionResultCard).result;
      await result.undoIt();
      expect(calls.last, 'cancel batch1');
    });

    test('用户的话里没有的姓名、手机号、证件号不收，不提交', () async {
      final context = _context(visitors(), said: ['帮我朋友张三约明天进校']);
      final run = await _call(context, const VisitorBookTool(), {
        'visitors': [{'name': '张三', 'phone': '13700001111', 'id_number': '110101200001011111'}],
        'dates': ['2026-12-01'],
        'purpose': '参访游玩',
      });
      expect(_json(run)['problems'].single, contains('不在用户说过的话里'));
      expect(calls, isEmpty);
    });

    test('要审批的日子按撤不回处理：可撤销档也放待确认卡片', () async {
      final context = _context(visitors(approval: true), said: ['帮李华约明天进校']);
      await _call(context, const VisitorBookTool(), {});
      final run = await _call(context, const VisitorBookTool(), {
        'visitors': [{'past': 'pv_1'}],
        'dates': ['2026-12-01'],
        'purpose': '参访游玩',
        'approvers': ['王老师'],
      });
      expect(run.output!.cards.single, isA<PendingActionCard>(), reason: run.content);
      expect(calls, isEmpty);
    });
  });

  group('挂失', () {
    test('挂失：状态现取；已挂失的不再挂；挂失后卡上能解挂', () async {
      var lost = false;
      final calls = <String>[];
      final data = FakeData()
        ..onCardHolder = (() async => CardHolder(serial: '2023000123', name: '张三', status: lost ? '挂失' : '正常'))
        ..onReportCardLoss = ((_) async {
          calls.add('loss');
          lost = true;
        })
        ..onCancelCardLoss = ((_) async {
          calls.add('unloss');
          lost = false;
        });
      final context = _context(data);
      final run = await _call(context, const CardLossTool(), {'action': 'report'});
      expect(_json(run)['status'], 'done');
      expect(_json(await _call(context, const CardLossTool(), {'action': 'report'}))['note'], contains('已挂失'));
      await (run.output!.cards.single as ActionResultCard).result.undoIt();
      expect(calls, ['loss', 'unloss']);
    });
  });

  group('评教', () {
    final batch = jwBatch({
      'id': 'b1',
      'pjpc_name': '2026-2027学年秋季学期期末评教',
      'kssj': '2026-11-20 00:00:00',
      'jssj': '2026-12-27 00:00:00',
      'pjdffscode': '1',
      'sfxxbt': '0',
    });
    Map<String, dynamic> option(String id, String label, num score) => {'id': id, 'showOption_name': label, 'fz': score};
    Questionnaire form({bool requiredText = false}) => jwQuestionnaire({
          'tmdata': [
            for (final i in [1, 2])
              {
                'id': 'q$i',
                'tmlbcode': '1',
                'tmlxcode': '1',
                'tmname': '第 $i 题',
                'index': '$i',
                'options': [option('q$i-a', 'A. 非常满意', 5), option('q$i-b', 'B. 满意', 4)],
              },
            {'id': 'q3', 'tmlbcode': requiredText ? '1' : '4', 'tmlxcode': '4', 'tmname': '意见', 'index': '3', 'options': []},
          ],
        });
    EvaluationCourse course(String id, {bool saved = false, bool submitted = false}) => jwCourse({
          'ids': id,
          'kc_name': '课程$id',
          'teacher_name': '老师$id',
          'sfsavecode': saved ? '1' : '0',
          'sfsubmitcode': submitted ? '1' : '0',
        });

    test('evaluation_fill：列出待评的课与档位；按用户说的档位保存，已保存的不覆盖；评语只收原话', () async {
      final saved = <String>[];
      var courses = [course('1'), course('2', saved: true)];
      final data = FakeData()
        ..onEvaluationBatches = (() async => [batch])
        ..onEvaluationRound = ((b) async => EvaluationRound(batch: b, forbidden: false, courses: courses))
        ..onEvaluationForm = ((b, c) async => (form(), null))
        ..onSaveEvaluation = ((b, c, f, answers) async => saved.add('${c.id}:${answers.single.values.join(',')}:${answers.text.values.join()}'));
      final context = _context(data, said: ['评教都给非常满意，评语写老师讲得很清楚']);
      final listing = _json(await _call(context, const EvaluationFillTool(), {}));
      expect(listing['levels'], ['非常满意', '满意']);
      expect([for (final c in listing['courses'] as List) c['id']], ['pj_1', 'pj_2']);

      final out = _json(await _call(context, const EvaluationFillTool(), {
        'ratings': [
          {'course': 'all', 'level': '非常满意', 'comment': '老师讲得很清楚'},
          {'course': 'pj_2', 'level': '满意'},
        ],
      }));
      expect(saved, ['1:q1-a,q2-a:老师讲得很清楚']);
      expect(out['saved'].single, contains('各项都选「非常满意」'));
      expect(out['not_saved'].single, contains('已保存过'));

      final made = await _call(context, const EvaluationFillTool(), {
        'ratings': [{'course': 'pj_1', 'level': '满意', 'comment': '我编的评语'}],
      });
      expect(made.failure, contains('不是用户的原话'));
    });

    test('evaluation_fill：单独指定的课不算在 all 里，先写后写都一样', () async {
      for (final allFirst in [true, false]) {
        final saved = <String>[];
        final data = FakeData()
          ..onEvaluationBatches = (() async => [batch])
          ..onEvaluationRound = ((b) async => EvaluationRound(batch: b, forbidden: false, courses: [course('1'), course('2')]))
          ..onEvaluationForm = ((b, c) async => (form(), null))
          ..onSaveEvaluation = ((b, c, f, a) async => saved.add('${c.id}:${a.single.values.join(',')}'));
        final context = _context(data);
        await _call(context, const EvaluationFillTool(), {});
        const all = {'course': 'all', 'level': '非常满意'}, one = {'course': 'pj_2', 'level': '满意'};
        await _call(context, const EvaluationFillTool(), {'ratings': allFirst ? [all, one] : [one, all]});
        expect(saved, unorderedEquals(['1:q1-a,q2-a', '2:q1-b,q2-b']));
      }
    });

    test('evaluation_fill：要求选项不能全同的批次不替用户换着选；必填评语没给写进 missing', () async {
      final distinct = jwBatch({...batch.raw, 'sfxxbt': '1'});
      final saved = <String>[];
      final data = FakeData()
        ..onEvaluationBatches = (() async => [distinct])
        ..onEvaluationRound = ((b) async => EvaluationRound(batch: b, forbidden: false, courses: [course('1')]))
        ..onEvaluationForm = ((b, c) async => (form(), null))
        ..onSaveEvaluation = ((b, c, f, a) async => saved.add('${c.id}'));
      final context = _context(data);
      await _call(context, const EvaluationFillTool(), {});
      final out = _json(await _call(context, const EvaluationFillTool(), {'ratings': [{'course': 'pj_1', 'level': '非常满意'}]}));
      expect(out['not_saved'].single, contains('不能都选同一档'));
      expect(saved, isEmpty);

      final text = FakeData()
        ..onEvaluationBatches = (() async => [batch])
        ..onEvaluationRound = ((b) async => EvaluationRound(batch: b, forbidden: false, courses: [course('1')]))
        ..onEvaluationForm = ((b, c) async => (form(requiredText: true), null));
      final ctx = _context(text);
      await _call(ctx, const EvaluationFillTool(), {});
      final missing = _json(await _call(ctx, const EvaluationFillTool(), {'ratings': [{'course': 'pj_1', 'level': '非常满意'}]}));
      expect(missing['missing'].single, contains('必填的评语'));
    });

    test('evaluation_submit：没保存的不交；撤不回，可撤销档放卡片；核对的话由重读的答案写成', () async {
      final submitted = <String>[];
      final answers = EvaluationAnswers(single: {'q1': 'q1-a', 'q2': 'q2-b'});
      final data = FakeData()
        ..onEvaluationBatches = (() async => [batch])
        ..onEvaluationWindowOpen = ((_) async => true)
        ..onEvaluationRound = ((b) async => EvaluationRound(batch: b, forbidden: false, courses: [course('1', saved: true)]))
        ..onEvaluationForm = ((b, c) async => (form(), answers))
        ..onSubmitEvaluations = ((b, cs) async => submitted.addAll([for (final c in cs) '${c.id}']));
      final reversible = _context(data);
      final card = await _call(reversible, const EvaluationSubmitTool(), {});
      expect(card.output!.cards.single, isA<PendingActionCard>());
      expect(submitted, isEmpty);

      final check = ScriptedCheckModel(['是']);
      final auto = _context(data, mode: AuthMode.auto);
      final run = await _call(auto, const EvaluationSubmitTool(), {}, check: check);
      expect(_json(run)['status'], 'done');
      expect(submitted, ['1']);
      expect(check.requests.single.last.content, contains('课程1（老师1）：总分 9/10，「非常满意」1 项，「满意」1 项'));
    });
  });

  group('取消扩到活动与访客', () {
    test('列出还没结束、能取消的活动报名与访客预约（按批）；取消活动用报名记录标识', () async {
      final calls = <String>[];
      final data = _activities(calls: calls, start: RegistrationAction.cancel)
        ..onVisitorBookings = (() async => [
              for (final name in ['李华', '王明'])
                VisitorBooking(
                  orderId: 'o-$name',
                  visitBatch: 'batch9',
                  name: name,
                  phone: '',
                  purpose: '参访游玩',
                  start: DateTime(2026, 12, 2),
                  end: DateTime(2026, 12, 2, 23),
                  status: VisitorStatus.valid,
                  campus: '中关村校区',
                  gates: '东门',
                ),
            ]);
      final context = _context(data, mode: AuthMode.all);
      final list = _json(await _call(context, const BookingCancelTool(), {}));
      final rows = [for (final b in list['bookings'] as List) '${b['kind']} ${b['place']}'];
      expect(rows, ['活动报名 ${_lecture.name}', '访客预约 访客 李华、王明']);
      final ids = [for (final b in list['bookings'] as List) b['id'] as String];
      final run = await _call(context, const BookingCancelTool(), {'booking': ids.first});
      expect(_json(run)['status'], 'done', reason: run.content);
      expect(calls, ['cancel 55']);
    });
  });
}
