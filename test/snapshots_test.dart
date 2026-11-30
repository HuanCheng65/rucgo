import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/state/snapshots.dart';
import 'package:rucgo/state/sources.dart';
import 'package:rucgo/systems/activities/activity.dart';
import 'package:rucgo/systems/cache.dart';
import 'package:rucgo/systems/graduate/grades.dart';
import 'package:rucgo/systems/graduate/timetable.dart';
import 'package:rucgo/systems/hall/hall.dart';
import 'package:rucgo/systems/portal/schedule.dart';
import 'package:rucgo/systems/smartcard/smartcard.dart';
import 'package:rucgo/systems/undergraduate/evaluation.dart';
import 'package:rucgo/systems/undergraduate/exams.dart';
import 'package:rucgo/systems/undergraduate/transcript.dart';

/// 存在内存里的快照，过一遍 JSON：落盘时就是这样存的。
class _Memory implements SnapshotStore {
  final files = <String, String>{};

  @override
  Future<Cached<Object?>?> read(String key) async {
    final saved = files[key];
    if (saved == null) return null;
    final envelope = jsonDecode(saved) as Map<String, dynamic>;
    return Cached(value: envelope['body'], fetchedAt: DateTime.parse(envelope['fetchedAt'] as String));
  }

  @override
  Future<void> write(String key, Object? body, {required DateTime at}) async =>
      files[key] = jsonEncode({'fetchedAt': at.toIso8601String(), 'body': body});

  @override
  Future<void> remove(String key) async => files.remove(key);

  @override
  Future<void> clear() async => files.clear();
}

/// 编码、过一遍 JSON、再读回来。
T _roundTrip<T>(SnapshotCodec<T> codec, T value) => codec.decode(jsonDecode(jsonEncode(codec.encode(value))));

const _account = Source('account', Duration(minutes: 15));

CardAccount _card(int cents) => CardAccount(
      balance: cents,
      statusLabel: '正常',
      validUntil: DateTime(2030),
      lastTradeAt: DateTime(2026, 11, 30, 12, 5),
      serial: '2023000000',
      holder: '某某',
      kind: '本科生',
    );

void main() {
  group('各种数据存了能原样读回来', () {
    test('日程：起点对得上才算', () {
      final day = DateTime(2026, 11, 30);
      final days = [
        ScheduleDay(day: day, events: [
          ScheduleEvent(
            title: '网络与通信01',
            location: '立德807',
            note: '课程:网络与通信01',
            category: '课表',
            categoryId: -2,
            from: DateTime(2026, 11, 30, 13, 30),
            to: DateTime(2026, 11, 30, 15, 5),
          ),
        ]),
      ];
      final back = _roundTrip(scheduleCodec(day), days);
      expect(back.single.day, day);
      expect(back.single.events.single.title, '网络与通信01');
      expect(back.single.events.single.from, DateTime(2026, 11, 30, 13, 30));

      final stored = jsonDecode(jsonEncode(scheduleCodec(day).encode(days)));
      expect(() => scheduleCodec(day.add(const Duration(days: 1))).decode(stored), throwsFormatException);
    });

    test('余额、电量', () {
      expect(_roundTrip(cardAccountCodec, _card(8630)).balance, 8630);
      final (dorm, power) = _roundTrip(dormPowerCodec, (
        const MyDorm(
            building: DormBuilding(name: '知行1号楼', group: '1'), floor: '5', room: DormRoom(id: '532')),
        const Electricity(kwh: 45.5, pricePerKwh: 0.48),
      ));
      expect(dorm!.room.id, '532');
      expect(power!.kwh, 45.5);
      expect(_roundTrip(dormPowerCodec, (null, null)), (null, null));
    });

    test('成绩（研究生、本科）', () {
      const term = Term(code: '20261', name: '2026-2027学年 第一学期');
      final grades = _roundTrip(graduateGradesCodec, [
        (term, [
          const Grade(term: term, code: 'C1', course: '网络与通信', category: '专业必修课', credits: 3,
              score: '92', scale: '百分制', passed: true, attempt: '首修', percent: 92, gradePoint: 4),
        ]),
      ]);
      expect(grades.single.$2.single.course, '网络与通信');
      expect(grades.single.$2.single.credits, 3.0);

      final transcript = _roundTrip(
        transcriptCodec,
        const UndergradTranscript([
          UndergradTerm(name: '2025-2026-2', earnedCredits: 20, gpa: '3.8', gradedCredits: 20, gradedPoints: 76,
              courses: [
                UndergradCourse(name: '数据库系统概论', category: '专业课', nature: '必修', credits: 3, score: '88',
                    gradePoint: 3.7, components: [('平时', '90')]),
              ]),
        ], withheld: 1),
      );
      expect(transcript.withheld, 1);
      expect(transcript.terms.single.courses.single.components.single, ('平时', '90'));
    });

    test('考试、评教、申请、积分', () {
      final exams = _roundTrip(examsCodec, [
        (
          const ExamBatch(id: 'q', term: '2026-2027-1', name: '期末考试', note: null),
          [
            const Exam(course: '高等数学（下）', time: '2027-01-05 08:00-10:00', session: '第一周上午', weekday: 2,
                room: '公教一 1102', seat: '12', className: null, conflict: false),
          ],
        ),
      ]);
      expect(exams.single.$2.single.seat, '12');

      final batches = _roundTrip(evaluationBatchesCodec, [
        EvaluationBatch({'id': 'b', 'pjpc_name': '期末评教', 'kssj': '2026-11-20 00:00:00', 'jssj': '2026-12-06 00:00:00'}),
      ]);
      expect(batches.single.name, '期末评教');
      final (forbidden, courses) = _roundTrip(evaluationRoundCodec, (
        false,
        [EvaluationCourse({'ids': 'c', 'kc_name': '数据库', 'sfsavecode': '0', 'sfsubmitcode': '1'})],
      ));
      expect(forbidden, isFalse);
      expect(courses.single.submitted, isTrue);

      final apps = _roundTrip(hallApplicationsCodec, [
        HallApplication(instId: 1, appId: 2, name: '在校证明', status: 2, statusText: '已办结', node: null,
            created: DateTime(2026, 11, 20), finished: DateTime(2026, 11, 21), viewPage: Uri.parse('https://example.invalid/1'),
            thirdParty: false),
      ]);
      expect(apps.single.finished, DateTime(2026, 11, 21));

      final scores = _roundTrip(scoresCodec, [
        (
          record: ScoreRecord(activityId: 9, activity: '形策讲座', smallType: 22, category: '形势与政策', kind: '参加',
              score: 2, time: DateTime(2026, 10, 1, 19)),
          kind: const ActivityKind(3, ActivityType.currentAffairsLecture),
        ),
      ]);
      expect(scores.single.kind, const ActivityKind(3, ActivityType.currentAffairsLecture));
      expect(scores.single.record.score, 2);
    });
  });

  group('冷启动先读盘', () {
    late DateTime now;
    late _Memory disk;
    late int calls;
    late FutureProvider<CardAccount> account;

    ProviderContainer start() {
      final c = ProviderContainer(retry: (_, _) => null, overrides: [
        sourceClockProvider.overrideWithValue(() => now),
        snapshotStoreProvider.overrideWithValue(disk),
      ]);
      addTearDown(c.dispose);
      return c;
    }

    setUp(() {
      now = DateTime(2026, 11, 30, 12);
      disk = _Memory();
      calls = 0;
      account = FutureProvider<CardAccount>(
        (ref) => ref.source(_account, () async => _card(1000 * ++calls), snapshot: cardAccountCodec),
        name: 'account',
      );
    });

    Future<CardAccount> look(ProviderContainer c) async {
      final sub = c.listen(account, (_, _) {});
      final value = await c.read(account.future);
      await Future<void>.delayed(Duration.zero);
      sub.close();
      return value;
    }

    test('取到就写盘；下次冷启动没过期：直接用盘上的，不发请求', () async {
      expect((await look(start())).balance, 1000);
      expect(disk.files, contains('account'));

      now = now.add(const Duration(minutes: 10));
      final again = start();
      expect((await look(again)).balance, 1000);
      expect(calls, 1);
      expect(again.read(sourceLedgerProvider.notifier).isFresh(account), isTrue);
    });

    test('盘上的过期了：先给旧的，再补一次', () async {
      await look(start());
      now = now.add(const Duration(hours: 1));

      final c = start();
      final seen = <int?>[];
      final sub = c.listen(account, (_, next) => seen.add(next.value?.balance), fireImmediately: true);
      expect((await c.read(account.future)).balance, 1000);
      // 画完旧的那一帧之后才补。
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(await c.read(account.future).then((a) => a.balance), 2000);
      sub.close();
      expect(calls, 2);
      expect(seen, containsAllInOrder([1000, 2000]));
    });

    test('读不了的快照丢掉，照常去取', () async {
      disk.files['account'] = jsonEncode({
        'fetchedAt': now.toIso8601String(),
        'body': {'v': snapshotVersion, 'data': {'balance': '不是数'}},
      });
      expect((await look(start())).balance, 1000);
      expect(calls, 1);
      expect(jsonDecode(disk.files['account']!)['body']['data']['balance'], 1000);
    });

    test('格式号对不上：丢掉', () async {
      disk.files['account'] = jsonEncode({
        'fetchedAt': now.toIso8601String(),
        'body': {'v': snapshotVersion - 1, 'data': cardAccountCodec.encode(_card(5))},
      });
      expect((await look(start())).balance, 1000);
    });
  });
}
