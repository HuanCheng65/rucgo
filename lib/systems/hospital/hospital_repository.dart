import 'dart:async';
import 'dart:io' show HttpException;
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:intl/intl.dart';

import '../../auth/session_manager.dart';
import '../../auth/topology.dart';
import '../../net/http_client.dart';
import 'hospital.dart';

/// 校医院的「医疗服务」网页，见 [hospitalSystem]。
///
/// 每一页都靠参数里的 openid 认人，进入时取一次（[_enter]）留着用。网址里带着它，所以这里抛出去的错都
/// 不带网址的参数（[_quiet]）：报错会被用户复制给别人看。
class HospitalRepository {
  HospitalRepository(this._sessions, {DateTime Function()? clock}) : _clock = clock ?? DateTime.now;

  final SessionManager _sessions;
  final DateTime Function() _clock;

  static final _base = Uri.parse('https://xyywx.ruc.edu.cn');

  /// 一次最多同时开几页。全院的号要二十来页，全放出去怕那边吃不消。
  static const _parallel = 4;

  Future<HospitalIdentity>? _identity;

  Future<HospitalIdentity> _enter() => _identity ??= () async {
    try {
      return HospitalIdentity.fromHome(await _quiet(() => _sessions.probe(hospitalSystem)));
    } catch (_) {
      // 失败的不能留着，否则之后每次都直接拿到这次的错。
      _identity = null;
      rethrow;
    }
  }();

  Future<(String openid, String patient)> _patient() async {
    final id = await _enter();
    // 没有就诊人时不留着：去网页上添加以后，回来重试就该有了。
    final patient = id.patient;
    if (patient == null) {
      _identity = null;
      throw const HospitalNoPatient();
    }
    return (id.openid, patient);
  }

  /// 发请求并取出网页。
  static Future<String> _quiet(Future<Response<dynamic>> Function() send) async {
    final Response<dynamic> response;
    try {
      response = await send();
    } on SecondFactorRequired catch (e) {
      throw SecondFactorRequired(e.system, _bare(e.url), _bare(e.terminal), e.response);
    } on SessionExpired catch (e) {
      throw SessionExpired(e.system, _bare(e.url), _bare(e.terminal), e.response);
    } on DioException catch (e) {
      throw DioException(
        requestOptions: RequestOptions(path: '${_bare(e.requestOptions.uri)}'),
        type: e.type,
        message: e.message,
        // HttpException 打印出来带着整条网址。
        error: switch (e.error) {
          HttpException(:final message) => HttpException(message),
          final other => other,
        },
      );
    } on StateError catch (e) {
      // 「重定向超过 20 跳」这类，话里写着网址。
      throw StateError(e.message.replaceAll(RegExp(r'\?\S*'), ''));
    }
    final status = response.statusCode ?? 0;
    if (status != 200) throw StateError('校医院 ${response.requestOptions.uri.path} 回了 HTTP $status');
    return '${response.data ?? ''}';
  }

  static Uri _bare(Uri url) => Uri(scheme: url.scheme, host: url.host, path: url.path);

  Future<String> _page(String path, String openid, [Map<String, String> query = const {}]) =>
      _quiet(() => _sessions.get(hospitalSystem, _base.replace(path: path, queryParameters: {'openid': openid, ...query})));

  Future<String> _post(String path, Map<String, String> fields) =>
      _quiet(() => _sessions.postForm(hospitalSystem, _base.replace(path: path), fields));

  static String _ymd(DateTime day) => DateFormat('yyyy-MM-dd').format(day);

  /// 一段时间里的记录，几种查询页的参数都一样。
  Future<String> _history(String path, {required DateTime from, required DateTime to}) async {
    final (openid, patient) = await _patient();
    return _post(path, {'openid': openid, 'startday': _ymd(from), 'endday': _ymd(to), 'patientid': patient});
  }

  static Future<List<R>> _each<T, R>(List<T> items, Future<R> Function(T item) run) async {
    final results = List<R?>.filled(items.length, null);
    var next = 0;
    Future<void> worker() async {
      while (next < items.length) {
        final i = next++;
        results[i] = await run(items[i]);
      }
    }

    await Future.wait([for (var i = 0; i < _parallel; i++) worker()], eagerError: true);
    return results.cast<R>();
  }

  /// 科室与号别很少变，取一次留着。
  List<HospitalClinic>? _clinics;

  Future<List<HospitalClinic>> _allClinics(String openid) async {
    if (_clinics case final known?) return known;
    final departments = parseDepartments(await _page('/reg1.php', openid));
    final clinics = await _each(
      departments,
      (d) async => parseClinics(d.name, await _page('/reg2.php', openid, d.query)),
    );
    return _clinics = [for (final list in clinics) ...list];
  }

  /// 科室按常用的先后排，学校以后新加的接在后面。
  static const _order = ['内科', '外科', '口腔科', '皮肤科', '眼科', '耳鼻喉科', '妇科', '中医科', '针灸科', '推拿按摩科'];

  /// 全院 7 天的号。
  Future<HospitalBoard> board() async {
    final openid = (await _enter()).openid;
    final clinics = await _allClinics(openid);
    final today = _clock();
    final schedules = await _each<HospitalClinic, HospitalSchedule>(
      clinics,
      (c) async => (
        clinic: c,
        days: parseSchedule(await _page('/reg3.php', openid, {'deptcode': c.code, 'deptname': c.name, 'patientid': ''}), today),
      ),
    );
    int rank(String name) => switch (_order.indexOf(name)) {
      -1 => _order.length,
      final i => i,
    };
    final names = [...{for (final c in clinics) c.department}];
    final at = {for (final (i, n) in names.indexed) n: i};
    names.sort((a, b) => rank(a) != rank(b) ? rank(a).compareTo(rank(b)) : at[a]!.compareTo(at[b]!));
    return HospitalBoard(
      dates: {for (final s in schedules) for (final d in s.days) d.date}.toList()..sort(),
      departments: [
        for (final n in names) HospitalDepartment(n, [for (final s in schedules) if (s.clinic.department == n) s]),
      ],
    );
  }

  /// 打开确认页，取这半天可选的时段。只是看，不会挂上号。
  Future<HospitalForm> form(HospitalSession session) async {
    final (openid, _) = await _patient();
    return parseForm(session, await _page('/reg4.php', openid, session.query));
  }

  /// 挂号。**只发一次，不重试**（登录失效的除外，那时学校没有受理）：说不清学校有没有收到时，去看预约记录里有没有这一条，有就是挂上了。
  Future<void> book(HospitalOrder order) async {
    final (openid, patient) = await _patient();
    final String answer;
    try {
      answer = (await _post('/confirm.php', {
        ...order.form.fields,
        'openid': openid,
        'patientid': patient,
        'jzsd': order.time.value,
      })).trim();
    } on DioException catch (e) {
      if (isOffline(e)) rethrow;
      final all = await bookings();
      if (all.any((b) => b.active && b.department == order.clinic.department && b.start == order.start)) return;
      rethrow;
    }
    // 学校就是这么拼的。
    if (answer != 'sucess') throw HospitalRefused(RegExp(r'^\w{1,20}$').hasMatch(answer) ? answer : 'unknown');
  }

  /// 挂过的号，往前一个月到往后半个月，近的在前。
  Future<List<HospitalBooking>> bookings() async {
    final today = _clock();
    return parseBookings(await _history('/regcancel.php',
        from: DateTime(today.year, today.month - 1, today.day), to: DateTime(today.year, today.month, today.day + 15)));
  }

  /// 取消。学校的取消是一个打开就生效的网址，只打开一次，再以预约记录里的状态为准。
  Future<void> cancel(HospitalBooking booking) async {
    final key = booking.cancelKey;
    if (key == null) throw StateError('这条挂号没有取消键');
    final (openid, _) = await _patient();
    Object? failure;
    StackTrace? trace;
    try {
      final page = await _page('/regcancel.php', openid,
          {'cancel': '1', 'yyxh': key.yyxh, 'regid': key.regid, 'patientid': key.patient});
      if (page.contains('取消成功')) return;
    } on DioException catch (e, s) {
      if (isOffline(e)) rethrow;
      (failure, trace) = (e, s);
    }
    final still = (await bookings()).any((b) => b.active && b.cancelKey == key);
    if (!still) return;
    if (failure != null) Error.throwWithStackTrace(failure, trace!);
    throw const HospitalRefused('cancel');
  }

  /// 门诊、收费与体检，近三年的。
  Future<List<HospitalRecord>> records() async {
    final today = _clock();
    final from = DateTime(today.year - 3, today.month, today.day);
    // 一前一后地取：并发时一个登录失效，另外几个的错没人接。
    final visits = parseVisits(await _history('/medical.php', from: from, to: today));
    final bills = parseBills(await _history('/invoicelist.php', from: from, to: today));
    final checkups = parseCheckups(await _history('/tjbg.php', from: from, to: today));
    return hospitalRecords(visits: visits, bills: bills, checkups: checkups);
  }

  /// 几笔收费的药品。
  Future<List<HospitalMedicine>> medicines(List<HospitalBill> bills) async {
    final openid = (await _enter()).openid;
    return [
      for (final b in bills)
        if (b.invoice.isNotEmpty)
          ...parseMedicines(await _page('/invoiceinfo.php', openid, {'cf': b.prescription, 'fp': b.invoice})),
    ];
  }

  /// 一份体检报告的 PDF。
  Future<Uint8List> checkupPdf(String id) async {
    final (openid, patient) = await _patient();
    return parseCheckupPdf(await _page('/tjbg_zx_info.php', openid, {'tjbh': id, 'patientid': patient}));
  }
}
