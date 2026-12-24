/// 校医院「医疗服务」（xyywx.ruc.edu.cn）的数据与解析。
///
/// 那边是一套服务端渲染的 PHP 网页，没有 JSON 接口，这里从网页里读。读不出时抛
/// [FormatException]，只说缺什么、**不带网页原文**：网页里是病历、处方与登录身份。
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:html/dom.dart';
import 'package:html/parser.dart' as html;

/// 上午、下午两场。
enum HospitalHalf {
  morning(code: '1', name: '上午', pickUpBy: Duration(hours: 11)),
  afternoon(code: '2', name: '下午', pickUpBy: Duration(hours: 16, minutes: 30));

  const HospitalHalf({required this.code, required this.name, required this.pickUpBy});

  /// 网页里的编号（`dutytype`）与叫法。
  final String code;
  final String name;

  /// 几点以前要到医院取号，学校网页上写的。
  final Duration pickUpBy;
}

/// 学校拒绝了挂号或取消。[code] 是接口回的那个词（`repeat`、`failture`……）。
class HospitalRefused implements Exception {
  const HospitalRefused(this.code);

  final String code;

  @override
  String toString() => 'HospitalRefused($code)';
}

/// 账号下还没有就诊人，挂不了号，也没有记录。要到学校网页上添加。
class HospitalNoPatient implements Exception {
  const HospitalNoPatient();

  @override
  String toString() => 'HospitalNoPatient: 个人中心里没有就诊人';
}

/// 进入时取下的身份。[openid] 就是登录凭证，任何人拿到都能看病历，不写进日志与报错。
class HospitalIdentity {
  const HospitalIdentity({required this.openid, required this.patient});

  factory HospitalIdentity.fromHome(String page) {
    final openid = RegExp(r'''[?&]openid=([^&"'\s]+)''').firstMatch(page)?[1];
    if (openid == null) throw const FormatException('校医院个人中心里没有 openid');
    final select = html.parse(page).querySelector('select#patientid');
    if (select == null) throw const FormatException('校医院个人中心里没有就诊人一栏');
    final options = select.querySelectorAll('option').where((o) => (o.attributes['value'] ?? '').isNotEmpty).toList();
    final chosen = options.where((o) => o.attributes.containsKey('selected')).firstOrNull ?? options.firstOrNull;
    return HospitalIdentity(openid: Uri.decodeQueryComponent(openid), patient: chosen?.attributes['value']);
  }

  final String openid;

  /// 就诊人的编号，还没有就诊人时为空。
  final String? patient;

  @override
  String toString() => 'HospitalIdentity(…)';
}

/// 一个号别：多数科室只有一个，口腔科分普通、副主任医师、主任医师。
class HospitalClinic {
  const HospitalClinic({required this.department, required this.code, required this.name});

  final String department;
  final String code;

  /// 学校的叫法，如「口腔科专家(副主任医师)」。
  final String name;

  /// 括号里的职称，普通号为空。
  String? get rank => RegExp(r'[(（]([^)）]+)[)）]\s*$').firstMatch(name)?[1];
}

/// 一个半天的号。[left] 为 0 是约满。
class HospitalSession {
  const HospitalSession({required this.date, required this.half, required this.left, required this.query});

  final DateTime date;
  final HospitalHalf half;
  final int left;

  /// 确认页要的参数，不含身份；约满时为空。
  final Map<String, String> query;

  bool get open => left > 0 && query.isNotEmpty;
}

/// 一个号别的一天。没放号、停诊的两个半天都为空。
class HospitalDay {
  const HospitalDay({required this.date, this.morning, this.afternoon});

  final DateTime date;
  final HospitalSession? morning;
  final HospitalSession? afternoon;

  HospitalSession? of(HospitalHalf half) => half == HospitalHalf.morning ? morning : afternoon;
}

typedef HospitalSchedule = ({HospitalClinic clinic, List<HospitalDay> days});

/// 一个科室的各个号别。
class HospitalDepartment {
  const HospitalDepartment(this.name, this.schedules);

  final String name;
  final List<HospitalSchedule> schedules;

  bool get open => schedules.any((s) => s.days.any((d) => HospitalHalf.values.any((h) => d.of(h)?.open ?? false)));

  /// 几个号别合起来看，那半天还有没有号。没有放号为空。
  bool? openAt(DateTime date, HospitalHalf half) {
    bool? result;
    for (final s in schedules) {
      for (final d in s.days) {
        if (d.date != date) continue;
        if (d.of(half) case final session?) result = (result ?? false) || session.open;
      }
    }
    return result;
  }
}

/// 全院一周的号。
class HospitalBoard {
  const HospitalBoard({required this.dates, required this.departments});

  /// 7 天，从明天起。
  final List<DateTime> dates;
  final List<HospitalDepartment> departments;

  bool released(DateTime date) =>
      departments.any((d) => HospitalHalf.values.any((h) => d.openAt(date, h) != null));
}

/// 具体的一个时段，如 15:44–15:45，提交时原样交回 [value]。
class HospitalTime {
  const HospitalTime({required this.value, required this.start});

  final String value;
  final Duration start;
}

/// 确认页：可选的时段，与提交要带的几样。
class HospitalForm {
  const HospitalForm({required this.session, required this.times, required this.fields});

  final HospitalSession session;
  final List<HospitalTime> times;

  /// 除身份与时段之外要提交的，其中 `sign` 是学校签的。
  final Map<String, String> fields;
}

/// 要挂的号。
class HospitalOrder {
  const HospitalOrder({required this.clinic, required this.form, required this.time});

  final HospitalClinic clinic;
  final HospitalForm form;
  final HospitalTime time;

  DateTime get start => form.session.date.add(time.start);
}

/// 一条挂号记录。
class HospitalBooking {
  const HospitalBooking({
    required this.department,
    required this.kind,
    required this.start,
    required this.active,
    required this.cardNumber,
    required this.serial,
    required this.cancelKey,
  });

  final String department;

  /// 「普通门诊」。
  final String kind;

  /// 建议候诊时间，就是挂号时选的时段。
  final DateTime start;

  /// 状态是「预约」。取消了的、已经就诊的都不是。
  final bool active;

  /// 门诊号码，也是条码的内容。
  final String cardNumber;

  /// 预约序号。
  final String serial;

  /// 取消要带的三样，按网页上的次序：yyxh、regid、patientid。网页没给取消键时为空。
  final ({String yyxh, String regid, String patient})? cancelKey;

  DateTime get day => DateTime(start.year, start.month, start.day);
  HospitalHalf get half => start.hour < 12 ? HospitalHalf.morning : HospitalHalf.afternoon;

  /// 最晚取号的时刻。
  DateTime get pickUpBy => day.add(half.pickUpBy);

  /// 当天要到窗口取消，网页上只能取消以后几天的。
  bool cancellable(DateTime now) => active && cancelKey != null && day.isAfter(DateTime(now.year, now.month, now.day));
}

/// 一次门诊。
typedef HospitalVisit = ({String department, DateTime date});

/// 一笔收费。[prescription] 与 [invoice] 用来查明细。
typedef HospitalBill = ({DateTime date, int cents, String prescription, String invoice});

/// 收费明细里的一种药。
typedef HospitalMedicine = ({String name, String quantity, int cents});

/// 一份体检报告。
typedef HospitalCheckup = ({String id, DateTime date});

/// 就诊记录里的一条。
sealed class HospitalRecord {
  const HospitalRecord(this.date);

  final DateTime date;
}

/// 同一天的门诊与收费。学校的两份记录之间只有日期对得上，同一天看了两个科时分不出哪笔钱是哪个科的，
/// 所以一天合成一条。
class OutpatientRecord extends HospitalRecord {
  const OutpatientRecord(super.date, {required this.departments, required this.bills});

  final List<String> departments;
  final List<HospitalBill> bills;

  int? get cents => bills.isEmpty ? null : bills.fold<int>(0, (sum, b) => sum + b.cents);
}

class CheckupRecord extends HospitalRecord {
  const CheckupRecord(super.date, this.id);

  final String id;
}

/// 合成一张清单，新的在前。
List<HospitalRecord> hospitalRecords({
  required List<HospitalVisit> visits,
  required List<HospitalBill> bills,
  required List<HospitalCheckup> checkups,
}) {
  final days = {for (final v in visits) v.date, for (final b in bills) b.date};
  return [
    for (final day in days)
      OutpatientRecord(
        day,
        departments: {for (final v in visits) if (v.date == day) v.department}.toList(),
        bills: [for (final b in bills) if (b.date == day) b],
      ),
    for (final c in checkups) CheckupRecord(c.date, c.id),
  ]..sort((a, b) => b.date.compareTo(a.date));
}

// ---------------------------------------------------------------------------
// 从网页里读
// ---------------------------------------------------------------------------

String _text(Node node) => (node.text ?? '').replaceAll(RegExp(r'[\s\u00a0]+'), ' ').trim();

Map<String, String> _query(String link) {
  final at = link.indexOf('?');
  return at < 0 ? const {} : Uri.splitQueryString(link.substring(at + 1));
}

DateTime _date(String text) {
  final m = RegExp(r'(\d{4})-(\d{1,2})-(\d{1,2})').firstMatch(text);
  if (m == null) throw const FormatException('校医院网页上的日期读不出');
  return DateTime(int.parse(m[1]!), int.parse(m[2]!), int.parse(m[3]!));
}

/// 「46.20」「18.6元」换成分。
int _cents(String text) {
  final m = RegExp(r'(\d+)(?:\.(\d{1,2}))?').firstMatch(text.replaceAll(',', ''));
  if (m == null) throw const FormatException('校医院网页上的金额读不出');
  return int.parse(m[1]!) * 100 + int.parse((m[2] ?? '').padRight(2, '0'));
}

/// 科室列表：名字（去掉校区）与下一页要的参数，不含身份。
List<({String name, Map<String, String> query})> parseDepartments(String page) {
  final list = [
    for (final a in html.parse(page).querySelectorAll('a[href*="reg2.php"]'))
      (
        name: _text(a).replaceAll(RegExp(r'[(（][^)）]*校区[)）]'), '').trim(),
        query: _query(a.attributes['href']!)..remove('openid'),
      ),
  ];
  if (list.isEmpty) throw const FormatException('校医院的科室列表是空的');
  return list;
}

/// 一个科室的号别。
List<HospitalClinic> parseClinics(String department, String page) => [
  for (final a in html.parse(page).querySelectorAll('a[href*="reg3.php"]'))
    if (_query(a.attributes['href']!) case {'deptcode': final String code, 'deptname': final String name})
      HospitalClinic(department: department, code: code, name: name),
];

/// 一个号别的 7 天。日期条只写月日，年份按 [today] 推。
///
/// 停诊、没放号的那天，下面照样可能留着号源数字与挂号键（2026-12-24 实测，次日的就是），以日期条上的状态
/// 为准。
List<HospitalDay> parseSchedule(String page, DateTime today) {
  final doc = html.parse(page);
  final strip = doc.querySelectorAll('.mson, .eson');
  if (strip.isEmpty) throw const FormatException('校医院的排班页上没有日期');
  return [
    for (final tab in strip)
      () {
        final at = RegExp(r'(\d{1,2})/(\d{1,2})').firstMatch(_text(tab.querySelector('.center') ?? tab));
        if (at == null) throw const FormatException('校医院排班页的日期读不出');
        final month = int.parse(at[1]!);
        // 年底看到的 1 月是明年的。
        final date = DateTime(month < today.month ? today.year + 1 : today.year, month, int.parse(at[2]!));
        final state = _text(tab.querySelector('.bottom') ?? tab);
        if (!state.contains('有排班') && !state.contains('已约满')) return HospitalDay(date: date);
        final sessions = _sessions(doc.getElementById('week${tab.id}'), date);
        return HospitalDay(
          date: date,
          morning: sessions[HospitalHalf.morning],
          afternoon: sessions[HospitalHalf.afternoon],
        );
      }(),
  ];
}

/// 一天里的「上午号源」「下午号源」两块：标题在前，数字与挂号键在它后面的 `.listdiv` 里。
Map<HospitalHalf, HospitalSession> _sessions(Element? day, DateTime date) {
  final found = <HospitalHalf, HospitalSession>{};
  HospitalHalf? half;
  for (final e in day?.children ?? const <Element>[]) {
    if (e.classes.contains('tw')) {
      half = HospitalHalf.values.where((h) => _text(e).contains(h.name)).firstOrNull;
    } else if (half != null && e.classes.contains('listdiv')) {
      final left = RegExp(r'剩余号源[：:]\s*(\d+)').firstMatch(_text(e));
      if (left == null) throw const FormatException('校医院排班页的剩余号源读不出');
      final link = [
        for (final b in e.querySelectorAll('[onclick]'))
          RegExp(r"reg4\.php\?[^']+").firstMatch(b.attributes['onclick']!)?[0],
      ].nonNulls.firstOrNull;
      found[half] = HospitalSession(
        date: date,
        half: half,
        left: int.parse(left[1]!),
        query: link == null ? const {} : (_query(link)..remove('openid')),
      );
    }
  }
  return found;
}

/// 确认页。时段只认「15:44:00-15:45:00」这种写法：口腔科的下拉里见过一项只写「1」，看不出是几点，
/// 不列出来。
HospitalForm parseForm(HospitalSession session, String page) {
  final doc = html.parse(page);
  final select = doc.querySelector('select[name=jzsd]');
  if (select == null) throw const FormatException('校医院确认页上没有就诊时段');
  String field(String name) {
    final m = RegExp("var\\s+$name\\s*=\\s*'([^']*)'").firstMatch(page);
    if (m == null) throw FormatException('校医院确认页上没有 $name');
    return m[1]!;
  }

  final fields = {
    for (final name in const ['deptcode', 'deptname', 'doctcode', 'doctname', 'dutydate', 'dutytype', 'sign', 'ysfwf'])
      name: field(name),
  };
  // 提交的是页面脚本里写的那一天，和用户点的对不上就不能往下走。
  if (_date(fields['dutydate']!) != session.date || fields['dutytype'] != session.half.code) {
    throw const FormatException('校医院确认页的日期与所选的不同');
  }
  return HospitalForm(
    session: session,
    times: [
      for (final o in select.querySelectorAll('option'))
        if (RegExp(r'^(\d{1,2}):(\d{2}):\d{2}-').firstMatch(o.attributes['value'] ?? '') case final m?)
          if (!RegExp(r'剩余\s*0(?!\d)').hasMatch(_text(o)))
            HospitalTime(
              value: o.attributes['value']!,
              start: Duration(hours: int.parse(m[1]!), minutes: int.parse(m[2]!)),
            ),
    ],
    fields: fields,
  );
}

/// 网页上的一条条记录。几条都在同一个 `.block12` 里，各占一个小块，一行一个 `.block12d`，所以按这些行的
/// 上一层来分。
Iterable<Element> _entries(Document doc) =>
    {for (final line in doc.querySelectorAll('.block12 .block12d')) ?line.parent};

/// 预约记录，近的在前。
List<HospitalBooking> parseBookings(String page) {
  final doc = html.parse(page);
  if (doc.querySelector('[name=startday]') == null) throw const FormatException('不是校医院的预约记录页');
  return [
    for (final entry in _entries(doc))
      if (_text(entry).contains('建议候诊时间')) _booking(entry),
  ]..sort((a, b) => b.start.compareTo(a.start));
}

HospitalBooking _booking(Element entry) {
  final lines = [for (final e in entry.querySelectorAll('.block12d')) _text(e)];
  String? after(String label) {
    for (final line in lines) {
      final m = RegExp('$label[：:]\\s*(\\S+(?: \\d{1,2}:\\d{2})?)').firstMatch(line);
      if (m != null) return m[1];
    }
    return null;
  }

  final at = after('建议候诊时间') ?? '';
  final clock = RegExp(r' (\d{1,2}):(\d{2})').firstMatch(at);
  if (clock == null) throw const FormatException('校医院预约记录的时间读不出');
  final place = lines.where((l) => !l.contains(RegExp('[：:]')) && l.contains(' - ')).firstOrNull;
  if (place == null) throw const FormatException('校医院预约记录里没有科室');
  final split = place.indexOf(' - ');
  final cancel = [
    for (final e in entry.querySelectorAll('[onclick]'))
      RegExp(r"cancel\(\s*'([^']*)'\s*,\s*'([^']*)'\s*,\s*'([^']*)'").firstMatch(e.attributes['onclick']!),
  ].nonNulls.firstOrNull;
  return HospitalBooking(
    department: place.substring(0, split).trim(),
    kind: place.substring(split + 3).trim(),
    start: _date(at).add(Duration(hours: int.parse(clock[1]!), minutes: int.parse(clock[2]!))),
    active: after('状态') == '预约',
    cardNumber: after('门诊号码') ?? '',
    serial: after('预约序号') ?? '',
    cancelKey: cancel == null ? null : (yyxh: cancel[1]!, regid: cancel[2]!, patient: cancel[3]!),
  );
}

/// 表格里表头以下的各行。[header] 是表头里一定有的一栏，找不到表头就是没有记录；[form] 为真时先确认
/// 开的确实是查询页。
Iterable<List<Element>> _rows(String page, String header, {bool form = true}) {
  final doc = html.parse(page);
  if (form && doc.querySelector('[name=startday]') == null) throw FormatException('不是校医院的查询页（$header）');
  return doc
      .querySelectorAll('tr')
      .map((r) => r.children)
      .skipWhile((cells) => !cells.any((c) => _text(c) == header))
      .skip(1);
}

/// 门诊记录：科室、性质、日期。
List<HospitalVisit> parseVisits(String page) => [
  for (final cells in _rows(page, '科室'))
    if (cells.length >= 3) (department: _text(cells[0]), date: _date(_text(cells[2]))),
];

/// 缴费记录：病人性质、总计金额、收费日期、详情。
List<HospitalBill> parseBills(String page) => [
  for (final cells in _rows(page, '总计金额'))
    if (cells.length >= 4)
      () {
        final query = _query(cells[3].querySelector('a[href*="invoiceinfo.php"]')?.attributes['href'] ?? '');
        return (
          date: _date(_text(cells[2])),
          cents: _cents(_text(cells[1])),
          prescription: query['cf'] ?? '',
          invoice: query['fp'] ?? '',
        );
      }(),
];

/// 一笔收费的药品：病人姓名、药品名称、药品数量、药品单价。
List<HospitalMedicine> parseMedicines(String page) => [
  for (final cells in _rows(page, '药品名称', form: false))
    if (cells.length >= 4) (name: _text(cells[1]), quantity: _text(cells[2]), cents: _cents(_text(cells[3]))),
];

/// 体检报告。
List<HospitalCheckup> parseCheckups(String page) {
  final doc = html.parse(page);
  if (!page.contains('体检')) throw const FormatException('不是校医院的体检报告页');
  return [
    for (final entry in _entries(doc))
      if (RegExp(r'检测编号[：:]\s*(\S+)').firstMatch(_text(entry)) case final m?)
        (id: m[1]!, date: _date(RegExp(r'报告日期[：:]\s*(\S+)').firstMatch(_text(entry))?[1] ?? '')),
  ];
}

/// 体检报告的网页里嵌着一份 PDF（`data:application/pdf;base64,…`）。
Uint8List parseCheckupPdf(String page) {
  final m = RegExp(r'data:application/pdf;base64,([A-Za-z0-9+/=\s]+)').firstMatch(page);
  if (m == null) throw const FormatException('校医院的体检报告网页里没有 PDF');
  return base64.decode(m[1]!.replaceAll(RegExp(r'\s'), ''));
}
