/// 人大通（访客预约）的数据：校区、校门、事由，自己发起的预约，以及要提交的表单。
///
/// 规则照网页（2026-11-30 读网页脚本与接口得出）：每人每天每次只能选一个校区；至少
/// 选一个校门；事由必选，选「其他」要写明；校区要求审批时（节假日）要选审批人；只能
/// 约几日之内（`innerOrderDay`，现为 7）。
library;

import '../json.dart';

/// 服务端的统一信封：`{code: "0", msg, data}`。`msg` 是网页的本地化键，不是给人看的
/// 句子；出错时由仓库查网页的译文表换成文字。
class VisitorFailure implements Exception {
  const VisitorFailure(this.code, this.message);

  final String code;

  /// 已换成文字的说法；查不到译文时是服务端给的键原样。
  final String message;

  @override
  String toString() => 'VisitorFailure($code, $message)';
}

class VisitorCampus {
  const VisitorCampus({required this.id, required this.name});

  factory VisitorCampus.fromJson(Map<String, dynamic> json) => VisitorCampus(
        id: json['parkId'] as String,
        name: '${json['parkName']}'.trim(),
      );

  final String id;
  final String name;
}

/// 一个校区要守的规矩：能进的校门、要不要审批人、能约几天、须知。
class CampusRules {
  const CampusRules({
    required this.gates,
    required this.needsApprover,
    required this.days,
    required this.notice,
  });

  /// 校门（网页叫「预约校门」，接口叫权限组）。
  final List<VisitorGate> gates;

  /// 要选审批人。网页按 `needApproval` 判断「是不是节假日」。
  final bool needsApprover;

  /// 从今天起能约几天。
  final int days;

  /// 预约须知全文。
  final String notice;

  factory CampusRules.fromJson(List<Map<String, dynamic>> params, List<VisitorGate> gates) {
    String? param(String name) =>
        params.where((p) => p['paramName'] == name).firstOrNull?['content'] as String?;
    final approval = param('needApproval');
    if (approval != '0' && approval != '1') {
      throw FormatException('人大通的 needApproval 是「$approval」');
    }
    // 有的校区不配这一项（2026-11-30 实测中关村没有），网页那时按 7 天算，「只能预约
    // 7 日内的时间」也是写死在网页里的。配了就照配的。
    final configured = param('innerOrderDay');
    final days = configured == null ? 7 : int.tryParse(configured);
    if (days == null || days < 1) {
      throw FormatException('人大通的 innerOrderDay 是「$configured」');
    }
    return CampusRules(
      gates: gates,
      needsApprover: approval == '1',
      days: days,
      notice: (param('innerWebOrderBefore') ?? '').trim(),
    );
  }
}

class VisitorGate {
  const VisitorGate({required this.id, required this.name});

  factory VisitorGate.fromJson(Map<String, dynamic> json) => VisitorGate(
        id: json['privilegeGroupId'] as String,
        name: '${json['privilegeGroupName']}'.trim(),
      );

  final String id;
  final String name;
}

class VisitorApprover {
  const VisitorApprover({required this.id, required this.name});

  factory VisitorApprover.fromJson(Map<String, dynamic> json) => VisitorApprover(
        id: '${json['personId']}',
        name: '${json['name']}'.trim(),
      );

  final String id;
  final String name;
}

/// 证件类型，值是接口里的编号。网页只列这三种。
enum IdentityType {
  idCard(111),
  passport(414),
  other(990);

  const IdentityType(this.code);

  final int code;

  static IdentityType? ofCode(int? code) =>
      IdentityType.values.where((t) => t.code == code).firstOrNull;
}

/// 车牌颜色，值是接口里的编号。默认蓝牌，小客车绝大多数是。
enum PlateColor {
  blue(0),
  yellow(1),
  white(2),
  black(3),
  green(4);

  const PlateColor(this.code);

  final int code;
}

/// 一位访客。
class VisitorEntry {
  const VisitorEntry({
    required this.name,
    required this.phone,
    required this.identityType,
    required this.identityNumber,
    this.plate = '',
    this.plateColor = PlateColor.blue,
    this.workUnit = '',
  });

  final String name;
  final String phone;
  final IdentityType identityType;
  final String identityNumber;

  /// 车牌号，没开车来为空。
  final String plate;
  final PlateColor plateColor;

  /// 来访单位，可空。
  final String workUnit;
}

/// 要提交的一张预约。
class VisitorRequest {
  const VisitorRequest({
    required this.campus,
    required this.days,
    required this.gates,
    required this.visitors,
    required this.purpose,
    this.purposeDetail = '',
    this.approvers = const [],
  });

  final VisitorCampus campus;

  /// 来访的那几天（零点）。每天一条，全天有效（00:00–23:55，与网页相同）。
  final List<DateTime> days;
  final List<VisitorGate> gates;
  final List<VisitorEntry> visitors;

  /// 事由：事由清单里的一项，或 [otherPurpose]。
  final String purpose;

  /// 选了「其他」时写明的事由。
  final String purposeDetail;
  final List<VisitorApprover> approvers;
}

/// 网页在事由清单后面自己补的那一项，选了要写明，提交时写成「其他;写明的内容」。
/// 与清单里的「其他事由」不是一回事：网页两样都列，这里照样两样都列。
const otherPurpose = '其他';

/// 自己发起的一条预约。
class VisitorBooking {
  const VisitorBooking({
    required this.orderId,
    required this.visitBatch,
    required this.name,
    required this.phone,
    required this.purpose,
    required this.start,
    required this.end,
    required this.status,
    required this.campus,
    required this.gates,
  });

  factory VisitorBooking.fromJson(Map<String, dynamic> json) {
    DateTime at(String key) =>
        DateTime.fromMillisecondsSinceEpoch(json['${key}UTC'] as int);
    return VisitorBooking(
      orderId: json['orderId'] as String,
      visitBatch: json['visitBatch'] as String,
      name: '${json['name']}'.trim(),
      phone: '${json['phoneNum'] ?? ''}',
      purpose: '${json['purpose'] ?? ''}'.trim(),
      start: at('startTime'),
      end: at('endTime'),
      status: VisitorStatus.ofCode(json['status'] as int),
      campus: '${json['parkName'] ?? ''}'.trim(),
      gates: switch (json['privilegeGroupNames']) {
        null => '',
        final String names => names.trim(),
        final List names => names.join('、'),
        final other => throw FormatException('人大通预约的 privilegeGroupNames 是 ${other.runtimeType}'),
      },
    );
  }

  final String orderId;

  /// 取消时用它，同一次提交的几天、几位共用一个。
  final String visitBatch;
  final String name;

  /// 学校打过码的手机号（「177****539」）。
  final String phone;
  final String purpose;
  final DateTime start;
  final DateTime end;
  final VisitorStatus status;

  /// 校区名，回包里没有时为空。
  final String campus;

  /// 校门名，回包里没有时为空。
  final String gates;
}

/// 预约的状态，编号与网页的译文表一致。
enum VisitorStatus {
  pending(0),
  valid(1),
  late(2),
  expired(3),
  returned(4),
  autoSignedOut(5),
  signedOut(6),
  overdue(7),
  arrived(8),
  reviewExpired(9),
  reviewReturned(10),
  inviting(11),
  inviteExpired(12);

  const VisitorStatus(this.code);

  final int code;

  /// 还会来、还能取消的：待审批、正常、迟到。
  bool get upcoming => this == pending || this == valid || this == late;

  static VisitorStatus ofCode(int code) => VisitorStatus.values.firstWhere(
        (s) => s.code == code,
        orElse: () => throw FormatException('人大通的预约状态 $code 没见过'),
      );
}

/// 以前约过的访客，填表时一点就填好。手机号、证件号已解密。
class PastVisitor {
  const PastVisitor({
    required this.name,
    required this.phone,
    required this.identityNumber,
    required this.identityType,
  });

  final String name;
  final String phone;
  final String identityNumber;

  /// 回包里没写证件类型时为 null，由人自己选。
  final IdentityType? identityType;
}

/// 取出信封里的 data；code 不是 "0" 就抛。
Object? visitorData(Object? body, String Function(String key) translate) {
  final json = asJsonObject(body);
  final code = '${json['code']}';
  if (code != '0') {
    final msg = '${json['msg'] ?? ''}';
    throw VisitorFailure(code, msg.isEmpty ? code : translate(msg));
  }
  return json['data'];
}
