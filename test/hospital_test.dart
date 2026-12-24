import 'dart:convert';
import 'dart:io' show HttpException;

import 'package:cookie_jar/cookie_jar.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/auth/session_manager.dart';
import 'package:rucgo/auth/session_store.dart';
import 'package:rucgo/net/http_client.dart';
import 'package:rucgo/state/hospital.dart';
import 'package:rucgo/systems/hospital/hospital.dart';
import 'package:rucgo/systems/hospital/hospital_repository.dart';
import 'package:rucgo/ui/hospital/barcode.dart';

import 'support/hospital.dart';

/// 校医院网页的解析与请求，用合成的网页走一遍。不连学校。

class _Store implements SessionStore {
  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('不该用到 ${invocation.memberName}');
}

HospitalRepository _repo(HospitalServer server) => HospitalRepository(
      SessionManager(
        store: _Store(),
        http: RucHttp(jar: CookieJar(), userAgent: 'test', adapter: server),
      ),
      clock: () => DateTime(2026, 12, 26, 20),
    );

Matcher _refused(String code) => throwsA(isA<HospitalRefused>().having((e) => e.code, 'code', code));

void main() {
  group('读网页', () {
    test('科室去掉校区，号别认出职称', () {
      final departments = parseDepartments(hospitalReg1);
      expect(departments.map((d) => d.name), ['口腔科', '内科']);
      expect(departments.first.query, isNot(contains('openid')));
      final clinics = parseClinics('口腔科', hospitalReg2('124'));
      expect(clinics.map((c) => c.code), ['004', '1240']);
      expect(clinics.map((c) => c.rank), [null, '副主任医师']);
    });

    test('一周的号：已停止的那天不算数，约满是 0，跨年的 1 月算明年', () {
      final days = parseSchedule(hospitalReg3, DateTime(2026, 12, 26));
      expect(days.map((d) => d.date), [DateTime(2026, 12, 27), DateTime(2026, 12, 28), DateTime(2027, 1, 2)]);
      expect(days[0].morning, isNull);
      expect(days[1].morning!.left, 1);
      expect(days[1].morning!.open, isTrue);
      expect(days[1].morning!.query, containsPair('dutystr', '2026-12-28 1 上午'));
      expect(days[1].morning!.query, isNot(contains('openid')));
      expect(days[1].afternoon!.open, isFalse);
      expect(days[2].morning!.left, 12);
      expect(days[2].afternoon, isNull);
    });

    test('确认页：只列写明几点、还有号的；日期对不上就报错', () {
      final session = parseSchedule(hospitalReg3, DateTime(2026, 12, 26))[1].morning!;
      final form = parseForm(session, hospitalReg4());
      expect(form.times.map((t) => t.value), ['08:10:00-08:20:00', '09:20:00-09:30:00']);
      expect(form.times.last.start, const Duration(hours: 9, minutes: 20));
      expect(form.fields['sign'], hasLength(32));
      expect(() => parseForm(session, hospitalReg4(date: '2026-12-29')), throwsFormatException);
      expect(() => parseForm(session, hospitalReg4(type: '2')), throwsFormatException);
    });

    test('挂号记录：状态、时间、条码与取消键；注释里的旧取消键不算', () {
      final list = parseBookings(hospitalBookings([
        hospitalBookingBlock(),
        hospitalBookingBlock(state: '取消', department: '外科', at: '2026-12-30 15:44', cancel: false),
      ]));
      expect(list.map((b) => b.department), ['外科', '口腔科']);
      expect(list.first.active, isFalse);
      expect(list.first.cancelKey, isNull);
      expect(list.first.pickUpBy, DateTime(2026, 12, 30, 16, 30));
      final b = list.last;
      expect(b.start, DateTime(2026, 12, 28, 9, 20));
      expect((b.kind, b.cardNumber, b.serial), ('普通门诊', '1234567890', '32614'));
      expect(b.cancelKey, (yyxh: '77', regid: '88', patient: '900001'));
      expect(b.cancellable(DateTime(2026, 12, 27, 23, 59)), isTrue);
      expect(b.cancellable(DateTime(2026, 12, 28)), isFalse);
      expect(() => parseBookings('<html>登录</html>'), throwsFormatException);
    });

    test('前面有取消了的，后面挂上的那条照样读到，各用各的取消键', () {
      final list = parseBookings(hospitalBookings([
        hospitalBookingBlock(state: '取消', department: '外科', at: '2026-12-30 15:44', cancel: false),
        hospitalBookingBlock(department: '内科', at: '2026-12-28 14:00'),
      ]));
      expect(list, hasLength(2));
      final active = list.singleWhere((b) => b.active);
      expect((active.department, active.start), ('内科', DateTime(2026, 12, 28, 14)));
      expect(active.cancelKey, isNotNull);
      expect(list.singleWhere((b) => !b.active).cancelKey, isNull);
    });

    test('报错里没有网页原文', () {
      for (final read in [parseBookings, parseVisits, parseBills, parseCheckups, parseCheckupPdf, HospitalIdentity.fromHome]) {
        expect(
          () => read('<p>张三 openid SECRET</p>'),
          throwsA(isA<FormatException>().having((e) => '$e', '文字', isNot(anyOf(contains('张三'), contains('SECRET'))))),
        );
      }
    });

    test('身份打印出来不带 openid', () {
      expect('${HospitalIdentity.fromHome(hospitalHome)}', isNot(contains('OPENID')));
    });
  });

  group('请求', () {
    test('全院的号：科室按常用的先后排，号别合在一科里', () async {
      final board = await _repo(HospitalServer()).board();
      expect(board.departments.map((d) => d.name), ['内科', '口腔科']);
      expect(board.departments.last.schedules, hasLength(2));
      expect(board.dates, hasLength(3));
      expect(board.released(DateTime(2026, 12, 27)), isFalse);
      expect(board.departments.last.openAt(DateTime(2026, 12, 28), HospitalHalf.afternoon), isFalse);
    });

    Future<HospitalOrder> order(HospitalRepository repo) async {
      final board = await repo.board();
      final schedule = board.departments.last.schedules.first;
      final form = await repo.form(schedule.days[1].morning!);
      return HospitalOrder(clinic: schedule.clinic, form: form, time: form.times.last);
    }

    test('挂号：只提交一次，带上签名、就诊人与选的时间', () async {
      final server = HospitalServer();
      final repo = _repo(server);
      final o = await order(repo);
      expect(o.start, DateTime(2026, 12, 28, 9, 20));
      expect(server.paths, isNot(contains('/confirm.php')), reason: '选时间时不能提交');
      await repo.book(o);
      final sent = server.requests.where((r) => r.path == '/confirm.php').single;
      expect(sent.method, 'POST');
      expect(sent.fields, {
        'openid': 'OPENID', 'patientid': '900001', 'deptcode': '004', 'deptname': '口腔科', 'doctcode': '',
        'doctname': '', 'dutydate': '2026-12-28', 'dutytype': '1', 'sign': '0123456789abcdef0123456789abcdef',
        'jzsd': '09:20:00-09:30:00', 'ysfwf': '',
      });
    });

    test('学校拒绝：带上原因；回了一整页网页时不把它带出来', () async {
      final server = HospitalServer()..confirm = () => 'repeat';
      final repo = _repo(server);
      final o = await order(repo);
      await expectLater(repo.book(o), _refused('repeat'));
      server.confirm = () => '<html>张三</html>';
      await expectLater(repo.book(o), _refused('unknown'));
    });

    test('提交后连接断了：预约记录里有就是挂上了，没有才报错，都不再提交', () async {
      final server = HospitalServer()..confirm = () => throw const HttpException('连接关闭');
      final repo = _repo(server);
      final o = await order(repo);
      await repo.book(o);
      expect(server.paths.where((p) => p == '/confirm.php'), hasLength(1));
      server.bookings = [];
      await expectLater(
        repo.book(o),
        throwsA(isA<DioException>().having((e) => '$e', '文字', isNot(contains('OPENID')))),
      );
      expect(server.paths.where((p) => p == '/confirm.php'), hasLength(2));
    });

    test('取消：网址只打开一次；没说成功时以记录为准', () async {
      final server = HospitalServer();
      final repo = _repo(server);
      final booking = (await repo.bookings()).single;
      await repo.cancel(booking);
      final sent = server.requests.where((r) => r.fields['cancel'] == '1').single;
      expect(sent.fields, {'openid': 'OPENID', 'cancel': '1', 'yyxh': '77', 'regid': '88', 'patientid': '900001'});

      server.cancelled = '<html></html>';
      await expectLater(repo.cancel(booking), _refused('cancel'));
      server.bookings = [hospitalBookingBlock(state: '取消', cancel: false)];
      await repo.cancel(booking);
    });

    test('就诊记录：同一天的门诊与收费合成一条，新的在前', () async {
      final repo = _repo(HospitalServer());
      final records = await repo.records();
      expect(records.map((r) => r.date), [
        DateTime(2026, 12, 9), DateTime(2026, 11, 18), DateTime(2026, 9, 8), DateTime(2025, 9, 9), //
      ]);
      final first = records.first as OutpatientRecord;
      expect((first.departments.single, first.cents), ('皮肤科', 4620));
      expect((records[1] as OutpatientRecord).cents, isNull);
      expect(await repo.medicines(first.bills), [
        (name: '糠酸莫米松乳膏', quantity: '1', cents: 1860),
        (name: '氯雷他定片', quantity: '2', cents: 1380),
      ]);
      expect(utf8.decode(await repo.checkupPdf((records.last as CheckupRecord).id)), '%PDF-1.4');
    });

    test('没有就诊人：说清楚；去网页上添加以后再来就好了', () async {
      final server = HospitalServer()..home = hospitalHomeEmpty;
      final repo = _repo(server);
      await expectLater(repo.bookings(), throwsA(isA<HospitalNoPatient>()));
      server.home = hospitalHome;
      expect(await repo.bookings(), hasLength(1));
    });
  });

  test('条码与学校画的一致', () {
    // 学校 barcode.php?regcode=1234567890 的条空宽度。
    const school = '211232' '112232' '131123' '331121' '241112' '214121' '124211' '2331112';
    expect(code128('1234567890').join(), school);
    // 单数位一字一个，不丢末位。
    expect(code128('123').length, 6 * 5 + 7);
    expect(() => code128('张'), throwsArgumentError);
  });

  test('放号时刻：6:10 以前是今天，以后是明天', () {
    expect(nextHospitalRelease(DateTime(2026, 12, 31, 5)), DateTime(2026, 12, 31, 6, 10));
    expect(nextHospitalRelease(DateTime(2026, 12, 31, 6, 10)), DateTime(2027, 1, 1, 6, 10));
  });
}
