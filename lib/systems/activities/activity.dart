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

/// 活动列表里的一项（`/campus/v2/getlist`）。
///
/// **每页少于 10 条时服务端只回十几个字段**（没有报名起止、名额、进度），10 条
/// 以上才是完整的一行，所以列表总按整页取。
class ActivitySummary {
  const ActivitySummary({
    required this.id,
    required this.name,
    required this.begin,
    required this.end,
    required this.location,
    required this.poster,
    required this.sponsors,
    required this.progress,
    required this.registration,
    required this.registrationOpens,
    required this.registrationCloses,
    required this.capacity,
    required this.registered,
  });

  final int id;
  final String name;
  final DateTime begin;
  final DateTime end;
  final String location;
  final Uri? poster;

  /// 主办方名称，如「团委」「物理学院」。
  final List<String> sponsors;

  /// 活动进度的说法（`progressname`），如「报名中」「已结束」，原样显示。
  final String progress;

  /// 报名情况的说法（`registname`），如「进行中」「已满员」，原样显示。
  final String registration;

  final DateTime registrationOpens;
  final DateTime registrationCloses;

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
      if (value is! String) throw FormatException('活动 $id 的 $key 是 ${value.runtimeType}（列表是否少于 10 条一页？）');
      return value;
    }

    return ActivitySummary(
      id: id,
      name: _text(json['aname']),
      begin: parseCampusTime(need('begintime')),
      end: parseCampusTime(need('endtime')),
      location: _text(json['location']),
      poster: _image(json['poster']),
      sponsors: [
        for (final s in (json['sponsors'] as List? ?? const []))
          if (_text((s as Map)['gname']).isNotEmpty) _text(s['gname']),
      ],
      progress: need('progressname'),
      registration: need('registname'),
      registrationOpens: parseCampusTime(need('registbegintime')),
      registrationCloses: parseCampusTime(need('registendtime')),
      capacity: _int(json['allowednum'], '活动 $id 的名额'),
      registered: _int(json['registernum'], '活动 $id 的报名人数'),
    );
  }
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
    required this.extras,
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
  final DateTime registrationOpens;
  final DateTime registrationCloses;

  /// 只许团队报名（`yxbmxs` 为 `2`；网页此时不显示个人报名按钮）。
  final bool teamOnly;

  /// 发起人建活动时按活动类别填的附加信息（`field`），如「主讲人姓名」「现场指导
  /// 老师」，网页详情页逐条显示为「名称：值」。与报名无关。没填值的不列。
  final List<({String label, String value})> extras;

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
      registrationOpens: parseCampusTime(json['registbegintime'] as String),
      registrationCloses: parseCampusTime(json['registendtime'] as String),
      teamOnly: _text(json['yxbmxs']) == '2',
      extras: _extras(json['field'], id),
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
  });

  final int id;
  final String name;
  final DateTime begin;
  final DateTime end;
  final String location;
  final Uri? poster;

  factory JoinedActivity.fromJson(Map<String, dynamic> json) => JoinedActivity(
        id: _int(json['aid'], '活动标识'),
        name: _text(json['aname']),
        begin: parseCampusTime(json['begintime'] as String),
        end: parseCampusTime(json['endtime'] as String),
        location: _text(json['location']),
        poster: _image(json['poster']),
      );
}

/// 一类活动的积分（`/campus/Score/stats`）。
class ScoreCategory {
  const ScoreCategory({required this.name, required this.activities, required this.score});

  final String name;

  /// 参与的活动数。
  final int activities;
  final int score;

  factory ScoreCategory.fromJson(Map<String, dynamic> json) => ScoreCategory(
        name: _text(json['atypename']),
        activities: _int(json['join_count'], '参与数'),
        score: _int(json['join_score'], '积分'),
      );
}

/// 一条积分记录（`/campus/Score/getUserScore`）。
class ScoreRecord {
  const ScoreRecord({required this.activity, required this.category, required this.kind, required this.score, required this.time});

  final String activity;
  final String category;

  /// 积分的名目（`scoretypename`），如「参与分」。
  final String kind;
  final int score;

  /// 活动结束时间（`endtime`）。
  final DateTime time;

  factory ScoreRecord.fromJson(Map<String, dynamic> json) => ScoreRecord(
        activity: _text(json['aname']),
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
