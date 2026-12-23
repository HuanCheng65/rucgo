/// 学务中心（第二课堂）的活动、报名状态与积分。
///
/// 字段说明都来自 2026-11-29 对 `xwzx.ruc.edu.cn/campus` 的实测与前端源码。
library;

import 'dart:convert';

final _site = Uri.parse('https://xwzx.ruc.edu.cn/');

/// 学务中心的时间：`2026-12-02 19:00:00`，积分记录里也有不带秒的
/// `2025-09-16 12:00`。都是北京时间，按本地时间解析。
DateTime parseCampusTime(String text) {
  final match = RegExp(r'^(\d{4})-(\d{2})-(\d{2}) (\d{2}):(\d{2})(?::(\d{2}))?$').firstMatch(text.trim());
  if (match == null) throw FormatException('学务中心的时间格式不认识：「$text」');
  int part(int i) => int.parse(match.group(i) ?? '0');
  return DateTime(part(1), part(2), part(3), part(4), part(5), part(6));
}

/// 数字字段有时是数，有时是字符串（同一个字段在列表里是数、在「我参与的」里是
/// 字符串），两种都收；别的形状说明接口变了。
int _int(Object? value, String what) => switch (value) {
      final int n => n,
      final String s when int.tryParse(s) != null => int.parse(s),
      _ => throw FormatException('$what 是 ${value.runtimeType}「$value」，不是整数'),
    };

String _text(Object? value) => '${value ?? ''}'.trim();

Uri? _image(Object? value) {
  final path = _text(value);
  return path.isEmpty ? null : _site.resolve(path);
}

/// 报名起止没设时学校写的是 `0000-00-00 00:00:00`（2016 年前后的活动多是这样，
/// 也有要报名的）。只认这一个写法为「没设」，别的认不出照样抛出。
DateTime? _optionalTime(Object? value, String what) => switch (value) {
      '0000-00-00 00:00:00' => null,
      final String text => parseCampusTime(text),
      _ => throw FormatException('$what 是 ${value.runtimeType}「$value」'),
    };

/// 0 与空都是「没有」：子类、小类子类、参与分没填时服务端两种都给过。
int? _optionalInt(Object? value, String what) => switch (value) {
      null || '' => null,
      _ => switch (_int(value, what)) { 0 => null, final n => n },
    };

/// 活动列表里的一项（网页「活动列表」页的 `/campus/v2/search`）。
///
/// 不用首页那个 `getlist`：它的行里没有类别与校区，筛不了。
class ActivitySummary {
  const ActivitySummary({
    required this.id,
    required this.name,
    required this.begin,
    required this.end,
    required this.location,
    required this.poster,
    required this.type,
    required this.campus,
    required this.awardsPoints,
    required this.points,
    required this.progress,
    required this.registration,
    required this.seats,
    required this.capacity,
    required this.registered,
  });

  final int id;
  final String name;
  final DateTime begin;
  final DateTime end;
  final String location;
  final Uri? poster;

  final ActivityType type;

  /// 校区代码（`xq`），如 `zgc`。**不少活动没填**（2026-11-29 实测立德楼的讲座也
  /// 没填），为 null。
  final String? campus;

  /// 参加能不能拿积分（`applyscore`）。
  final bool awardsPoints;

  /// 参加一次得多少参与分（`partakescore`）；不给分的为 null。
  final int? points;

  /// 活动进度的说法（`progressname`），如「报名中」「已结束」，原样显示。
  final String progress;

  /// 报名情况的说法（`registname`），如「进行中」「已满员」，原样显示。
  final String registration;

  /// 名额还有没有；不用报名的、报名不在进行中的为 null。
  final Seats? seats;

  /// 名额（`allowednum`）与已报名人数（`registernum`）。
  ///
  /// **不能拿来判断本人能不能报。**2026-11-29 实测：一个活动列表里是名额 45、已报
  /// 0，详情页按钮却是「名额已满」——名额可能按人群分配。能不能报只看
  /// [RegistrationState]。
  final int capacity;
  final int registered;

  factory ActivitySummary.fromJson(Map<String, dynamic> json) {
    final id = _int(json['aid'], '活动标识');
    String need(String key) {
      final value = json[key];
      if (value is! String) throw FormatException('活动 $id 的 $key 是 ${value.runtimeType}');
      return value;
    }

    return ActivitySummary(
      id: id,
      name: _text(json['aname']),
      begin: parseCampusTime(need('begintime')),
      end: parseCampusTime(need('endtime')),
      location: _text(json['location']),
      poster: _image(json['poster']),
      type: ActivityType.fromJson(json, id),
      campus: switch (_text(json['xq'])) { '' => null, final code => code },
      awardsPoints: _int(json['applyscore'], '活动 $id 的 applyscore') == 1,
      points: _optionalInt(json['partakescore'], '活动 $id 的参与分'),
      progress: need('progressname'),
      registration: need('registname'),
      seats: _seats(json, id),
      capacity: _int(json['allowednum'], '活动 $id 的名额'),
      registered: _int(json['registernum'], '活动 $id 的报名人数'),
    );
  }
}

/// 活动的名额状态。
enum Seats { left, full }

/// 名额状态，照网页列表的「报名名额未满」：看 `register_status` 是不是 1。
///
/// **不能看 `registname`**：2026-12-24 实测，写「进行中」的 6 个里有 4 个的
/// `register_status` 是 0，详情按钮也是「名额已满」；写「已满员」的 2 个反而都是不用报名的
/// （`needregist` 为 0）。
Seats? _seats(Map<String, dynamic> json, int id) {
  if (_optionalInt(json['register_status'], '活动 $id 的 register_status') == 1) return Seats.left;
  final open = _optionalInt(json['needregist'], '活动 $id 的 needregist') == 1 && json['registname'] == '进行中';
  return open ? Seats.full : null;
}

/// 活动详情（`/campus/v2/getActivity/<aid>`）。
class ActivityDetail {
  const ActivityDetail({
    required this.id,
    required this.name,
    required this.summary,
    required this.description,
    required this.begin,
    required this.end,
    required this.location,
    required this.contacts,
    required this.poster,
    required this.needsRegistration,
    required this.capacity,
    required this.registrationOpens,
    required this.registrationCloses,
    required this.teamOnly,
    required this.points,
    required this.extras,
    required this.type,
  });

  final int id;
  final String name;

  /// 一句话简介（`abstract`），可能为空。
  final String summary;

  /// 正文，HTML。
  final String description;
  final DateTime begin;
  final DateTime end;
  final String location;

  /// 联系方式，原样显示。
  final String contacts;
  final Uri? poster;
  final bool needsRegistration;
  final int capacity;

  /// 报名起止；学校没设时为 null（见 [_optionalTime]）。
  final DateTime? registrationOpens;
  final DateTime? registrationCloses;

  /// 只许团队报名（`yxbmxs` 为 `2`；网页此时不显示个人报名按钮）。
  final bool teamOnly;

  /// 参与分，同 [ActivitySummary.points]。
  final int? points;

  /// 发起人建活动时按活动类别填的附加信息（`field`），如「主讲人姓名」「现场指导
  /// 老师」，网页详情页逐条显示为「名称：值」。与报名无关。没填值的不列。
  final List<({String label, String value})> extras;

  final ActivityType type;

  factory ActivityDetail.fromJson(Map<String, dynamic> json) {
    final id = _int(json['aid'], '活动标识');
    return ActivityDetail(
      id: id,
      name: _text(json['aname']),
      summary: _text(json['abstract']),
      description: _text(json['description']),
      begin: parseCampusTime(json['begintime'] as String),
      end: parseCampusTime(json['endtime'] as String),
      location: _text(json['location']),
      contacts: _text(json['contacts']),
      poster: _image(json['poster']),
      needsRegistration: _int(json['needregist'], '活动 $id 的 needregist') == 1,
      capacity: _int(json['allowednum'], '活动 $id 的名额'),
      registrationOpens: _optionalTime(json['registbegintime'], '活动 $id 的报名开始时间'),
      registrationCloses: _optionalTime(json['registendtime'], '活动 $id 的报名截止时间'),
      teamOnly: _text(json['yxbmxs']) == '2',
      points: _optionalInt(json['partakescore'], '活动 $id 的参与分'),
      extras: _extras(json['field'], id),
      type: ActivityType.fromJson(json, id),
    );
  }
}

/// `field` 有三种样子：null、空串、JSON 数组串（偶尔已是数组）。
List<({String label, String value})> _extras(Object? raw, int id) {
  final items = switch (raw) {
    null || '' => const <Object?>[],
    final String text => jsonDecode(text) as List,
    final List list => list,
    _ => throw FormatException('活动 $id 的 field 是 ${raw.runtimeType}'),
  };
  return [
    for (final item in items.cast<Map<String, dynamic>>())
      if (_text(item['value']).isNotEmpty) (label: _text(item['field']), value: _text(item['value'])),
  ];
}

/// 详情页按钮该是什么样（`/campus/Regist/Info`）。
///
/// **按钮上的字与下面那句说明都由服务端给**（「名额已满」「活动已结束」「本次活动
/// 报名名额已满」），这里不自己推断状态，只按 [action] 决定点了做什么。
class RegistrationState {
  const RegistrationState({required this.action, required this.label, required this.note, required this.registrationId});

  final RegistrationAction action;

  /// 按钮上的字（`data`）。
  final String label;

  /// 按钮下的说明（`msg`），HTML，可能为空。
  final String note;

  /// 已报名时的报名记录标识，取消报名要用。
  final int? registrationId;

  factory RegistrationState.fromJson(Map<String, dynamic> json) {
    final code = json['code'];
    final action = switch (code) {
      1 => RegistrationAction.none,
      2 => RegistrationAction.register,
      3 => RegistrationAction.cancel,
      4 => RegistrationAction.upload,
      5 => RegistrationAction.evaluate,
      6 => RegistrationAction.team,
      _ => throw FormatException('报名状态的 code 是「$code」，不认识'),
    };
    final regist = json['regist'];
    return RegistrationState(
      action: action,
      label: _text(json['data']),
      note: _text(json['msg']),
      registrationId: regist is Map ? _int(regist['id'], '报名记录标识') : null,
    );
  }
}

/// 网页详情页按钮的几种行为（前端 `detailButton` 的 `buttonclick`）。
enum RegistrationAction {
  /// 不可点（已满、已结束等）。
  none,

  /// 个人报名：先确认联系方式，再 `Regist/regist`。
  register,

  /// 取消报名：`Regist/cancel`。
  cancel,

  /// 上传参与材料。
  upload,

  /// 去评价。
  evaluate,

  /// 团队报名相关。
  team,
}

/// 「我参与的」里的一项（`/campus/Join/getMyJoinList`）。
class JoinedActivity {
  const JoinedActivity({
    required this.id,
    required this.name,
    required this.begin,
    required this.end,
    required this.location,
    required this.poster,
    required this.type,
  });

  final int id;
  final String name;
  final DateTime begin;
  final DateTime end;
  final String location;
  final Uri? poster;
  final ActivityType type;

  factory JoinedActivity.fromJson(Map<String, dynamic> json) {
    final id = _int(json['aid'], '活动标识');
    return JoinedActivity(
      id: id,
      name: _text(json['aname']),
      begin: parseCampusTime(json['begintime'] as String),
      end: parseCampusTime(json['endtime'] as String),
      location: _text(json['location']),
      poster: _image(json['poster']),
      type: ActivityType.fromJson(json, id),
    );
  }
}

/// 活动的类别：大类、小类、小类子类三级（`typelevel1/2/3`），值是类别标识，
/// 名字另由 `getActivityTypes` 给。
///
/// 列表、「我参与的」、详情三处的行都带这三个字段，形状不一：大类是字符串，
/// 另两级是数或字符串，没有时是 0 或 null。
class ActivityType {
  const ActivityType(this.level1, [this.level2, this.level3]);

  final int level1;
  final int? level2;
  final int? level3;

  factory ActivityType.fromJson(Map<String, dynamic> json, int id) => ActivityType(
        _int(json['typelevel1'], '活动 $id 的大类'),
        _optionalInt(json['typelevel2'], '活动 $id 的小类'),
        _optionalInt(json['typelevel3'], '活动 $id 的小类子类'),
      );

  /// 「素质拓展认证」大类。学校的素质拓展学分按它下面的小类分别认定。
  static const qualityCredits = 95;

  /// 「形势与政策」小类（在素质拓展认证下）。毕业要求讲座、研讨两个子类各自
  /// 够数，所以它要再往下分一级。
  static const currentAffairs = 22;

  /// 形势与政策下的两个子类。
  static const currentAffairsSeminar = 24;
  static const currentAffairsLecture = 108;

  /// 这个活动在筛选与积分里归哪一类，见 [ActivityKind]。
  ActivityKind get kind => switch (this) {
        ActivityType(level2: currentAffairs, level3: final int sub) => ActivityKind(3, sub),
        ActivityType(level1: qualityCredits, level2: final int small) => ActivityKind(2, small),
        _ => ActivityKind(1, level1),
      };
}

/// 筛选胶囊与积分分项用的一类：取类别树上**学生按它来凑分**的那一级。
///
/// - 素质拓展认证是一把伞，按它筛等于没筛，往下取小类（学业辅导类、文化艺术类…）。
/// - 形势与政策再往下取子类，讲座与研讨分开（毕业要求分别计）。
/// - 其余大类（「通识讲座」活动、「进学蓄德」读书活动）就是一类，它们的小类
///   单独拿出来看不懂（「人文社会科学类」「阅读计划」）。
///
/// 形势与政策没填子类的，归到形势与政策这个小类本身。
class ActivityKind {
  const ActivityKind(this.level, this.id);

  /// 取的是第几级（1 大类、2 小类、3 小类子类）。
  final int level;
  final int id;

  @override
  bool operator ==(Object other) => other is ActivityKind && other.level == level && other.id == id;

  @override
  int get hashCode => Object.hash(level, id);

  @override
  String toString() => 'ActivityKind($level, $id)';
}

/// 类别树上的一项（`/campus/Activity/getActivityTypes`）。停用了的也在里面：
/// 老活动、老积分还挂在上面，名字照样要。
class ActivityTypeName {
  const ActivityTypeName({required this.id, required this.name});

  final int id;
  final String name;

  factory ActivityTypeName.fromJson(Map<String, dynamic> json) =>
      ActivityTypeName(id: _int(json['tid'], '类别标识'), name: _text(json['typename']));
}

/// 校区（`/campus/v2/code/xq`），如 `zgc`「中关村校区」。
class Campus {
  const Campus({required this.code, required this.name});

  final String code;
  final String name;

  factory Campus.fromJson(Map<String, dynamic> json) => Campus(code: _text(json['value']), name: _text(json['label']));
}

/// 一条积分记录（`/campus/Score/getUserScore`）。
class ScoreRecord {
  const ScoreRecord({
    required this.activityId,
    required this.activity,
    required this.smallType,
    required this.category,
    required this.kind,
    required this.score,
    required this.time,
  });

  final int activityId;
  final String activity;

  /// 活动的小类标识（`atype`）。只到小类，讲座还是研讨要回到活动本身去看。
  final int smallType;
  final String category;

  /// 积分的名目（`scoretypename`），如「参与分」。
  final String kind;
  final int score;

  /// 活动结束时间（`endtime`）。
  final DateTime time;

  factory ScoreRecord.fromJson(Map<String, dynamic> json) => ScoreRecord(
        activityId: _int(json['aid'], '积分记录的活动标识'),
        activity: _text(json['aname']),
        smallType: _int(json['atype'], '积分记录的小类'),
        category: _text(json['atypename']),
        kind: _text(json['scoretypename']),
        score: _int(json['score'], '积分'),
        time: parseCampusTime(json['endtime'] as String),
      );
}

/// 学务中心明确拒绝了这次操作（`code` 非 0），[message] 是它给的原话，直接给
/// 用户看。没给原话时 [message] 为空，界面层用 [code] 查表说明。
class CampusRefusal implements Exception {
  const CampusRefusal({required this.message, required this.code});

  final String message;

  /// 服务端的 `code`，原样转成字符串。
  final String code;

  @override
  String toString() => message.isEmpty ? 'CampusRefusal(code=$code)' : message;
}
