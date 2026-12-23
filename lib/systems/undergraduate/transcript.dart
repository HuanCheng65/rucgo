/// 本科教务（强智 Njw2017）的成绩，来自「成绩查询」页用的 `findKccjList`。
///
/// 返回是一张平铺的表，两种行交替出现：有 `kcname` 的是一门课；没有的是**学期汇
/// 总**，排在该学期最后一门课后面，带这学期已取得的学分与平均学分绩点。网页就是
/// 照这个次序一行行画出来的。
class UndergradCourse {
  const UndergradCourse({
    required this.name,
    required this.category,
    required this.nature,
    required this.credits,
    required this.score,
    required this.gradePoint,
    this.teacher = '',
    this.department = '',
    this.exam = '',
    this.flag = '',
    this.components = const [],
  });

  final String name;

  /// 「大学体育」「专业必修」这类，`kclbname`。
  final String category;

  /// 「必修」「选修」，`kcxzname`。
  final String nature;

  final num credits;

  /// 网页「最终成绩」一列（`zcjname1`）：分数，或「A」「P」这样的等级。
  final String score;

  /// 学分绩点，`jd`。
  final num? gradePoint;

  /// 任课教师（`jsname`）、开课单位（`kkdwname`）、考试性质（`ksxzname`，「正常
  /// 考试」「补考」）、成绩标志（`cjbzname`，如「缓考」）。没给就是空串。
  final String teacher;
  final String department;
  final String exam;
  final String flag;

  /// 分项成绩：平时、期中、期末……只列这门课有值的那几项。名字来自
  /// `findCjxmInfo`，见 [parseComponentNames]。
  final List<(String, String)> components;
}

/// 分项成绩的编号到名字，来自 `findCjxmInfo`：实测 1 平时成绩、2 期中成绩、
/// 3 期末成绩。课程行里的值在 `cjxm<编号>` 上。
Map<String, String> parseComponentNames(Map<String, dynamic> body) {
  if (body['errorCode'] != 'success' || body['data'] is! List) {
    throw FormatException('分项成绩名称返回 errorCode=${body['errorCode']}');
  }
  return {
    for (final row in (body['data'] as List).cast<Map<String, dynamic>>())
      '${row['cjxmbh']}': '${row['cjxm_name']}',
  };
}

class UndergradTerm {
  const UndergradTerm({
    required this.name,
    required this.earnedCredits,
    required this.gpa,
    required this.gradedCredits,
    required this.gradedPoints,
    required this.courses,
  });

  /// 形如「2022-2023学年秋季学期」。
  final String name;

  /// 已取得学分（`zxf`）。
  final num earnedCredits;

  /// 这学期的平均学分绩点，服务端算好给的（`pjxfjd`，字符串）。
  final String gpa;

  /// 给人看的平均学分绩点；这学期没有计绩点的课（全是通过制）时为 null。那时服务端
  /// 给的是 `0.00`，照写会让人以为绩点是零。
  String? get shownGpa {
    final text = gpa.trim();
    if (text.isEmpty || (gradedCredits <= 0 && num.tryParse(text) == 0)) return null;
    return text;
  }

  /// 计入绩点的学分与学分绩点和（`sumxf`、`sumxfjd`）。全部学期的平均绩点由它们
  /// 合起来算，见 [UndergradTranscript.gpa]。
  final num gradedCredits;
  final num gradedPoints;

  final List<UndergradCourse> courses;
}

class UndergradTranscript {
  const UndergradTranscript(this.terms, {this.withheld = 0});

  /// 新学期在前。
  final List<UndergradTerm> terms;

  /// 还没评教、学校暂不给成绩的课有几门（`pjxtCheck` 的 `kthList`）。这几门不在
  /// [terms] 里。
  final int withheld;

  /// 已取得的总学分：各学期 `zxf` 之和，与网页「各学期汇总」那一行一致。
  num get earnedCredits =>
      terms.fold<num>(0, (sum, t) => sum + t.earnedCredits);

  /// 全部学期的平均学分绩点。没有计绩点的课时为 null。
  ///
  /// **照抄网页的算法**，不自己定规则：Σ`sumxfjd` ÷ Σ`sumxf`，取三位有效数字。
  /// 网页是 `(x * 1000).toPrecision(3) / 1000`，对 1–10 之间的绩点就是保留两位
  /// 小数。服务端只给每学期的，这个总数是网页前端自己算的。
  double? get gpa {
    final credits = terms.fold<num>(0, (sum, t) => sum + t.gradedCredits);
    if (credits <= 0) return null;
    final points = terms.fold<num>(0, (sum, t) => sum + t.gradedPoints);
    return double.parse((points / credits * 1000).toStringAsPrecision(3)) / 1000;
  }
}

/// 评教检查（`pjxtCheck`）的结果：能看全部成绩时是 null，否则是没评教的课堂号
/// （`kthList`），原样转交给成绩查询。
///
/// 网页并不因为没评教就整张不给看：它把 `kthList` 放进 `findKccjList` 的请求体再
/// 查，服务端只藏起这几门。
List<Object?>? withheldClasses(Map<String, dynamic> body) {
  if (body['errorCode'] != 'success') {
    throw FormatException('评教检查返回 errorCode=${body['errorCode']}');
  }
  final data = body['data'];
  if (data is! Map) throw FormatException('评教检查的 data 不是对象：${data.runtimeType}');
  if (data['sfckcjcode'] == '1') return null;
  final list = data['kthList'];
  if (list is! List) {
    throw FormatException('评教检查说不能全看（sfckcjcode=${data['sfckcjcode']}），却没给 kthList');
  }
  return list;
}

/// `findKccjList` 的请求体。[withheld] 见 [withheldClasses]，网页把它展平到顶层。
Map<String, Object?> transcriptQuery(String conditions, {List<Object?>? withheld}) => {
      'pyfa007id': '1',
      'jczy013id': <String>[],
      'fxjczy005id': '',
      'cjckflag': 'xsdcjck',
      'kthList': ?withheld,
      'page': {
        'pageIndex': 1,
        'pageSize': 30,
        'orderBy': '[{"field":"jczy013id","sortType":"asc"}]',
        'conditions': conditions,
      },
    };

/// 解析 `findKccjList` 的返回。[componentNames] 见 [parseComponentNames]。
UndergradTranscript parseTranscript(Map<String, dynamic> body,
    {Map<String, String> componentNames = const {}, int withheld = 0}) {
  if (body['errorCode'] != 'success') {
    throw FormatException('成绩查询返回 errorCode=${body['errorCode']}');
  }
  final rows = body['data'];
  if (rows is! List) {
    throw FormatException('成绩查询的 data 是 ${rows.runtimeType}，不是数组');
  }

  num number(Object? value, String field) {
    if (value is num) return value;
    final parsed = num.tryParse('$value');
    if (parsed == null) throw FormatException('$field 的「$value」不是数');
    return parsed;
  }

  String text(Object? value) => value == null ? '' : '$value'.trim();

  final terms = <UndergradTerm>[];
  var pending = <UndergradCourse>[];
  String? pendingTerm;
  for (final row in rows.cast<Map<String, dynamic>>()) {
    final term = '${row['xnxq'] ?? ''}';
    if (pendingTerm != null && term != pendingTerm) {
      throw FormatException('学期「$pendingTerm」的课后面没有汇总行就到了「$term」');
    }
    final name = row['kcname'];
    if (name != null && '$name'.isNotEmpty) {
      pendingTerm = term;
      pending.add(UndergradCourse(
        name: '$name',
        category: '${row['kclbname'] ?? ''}',
        nature: '${row['kcxzname'] ?? ''}',
        credits: number(row['xf'], '学分 xf'),
        score: '${row['zcjname1'] ?? ''}',
        gradePoint: row['jd'] == null ? null : number(row['jd'], '绩点 jd'),
        teacher: text(row['jsname']),
        department: text(row['kkdwname']),
        exam: text(row['ksxzname']),
        flag: text(row['cjbzname']),
        components: [
          for (final MapEntry(key: number, value: label) in componentNames.entries)
            if (text(row['cjxm$number']).isNotEmpty)
              (label, text(row['cjxm$number'])),
        ],
      ));
      continue;
    }
    terms.add(UndergradTerm(
      name: term,
      earnedCredits: number(row['zxf'], '已取得学分 zxf'),
      gpa: '${row['pjxfjd'] ?? ''}',
      gradedCredits: number(row['sumxf'] ?? 0, 'sumxf'),
      gradedPoints: number(row['sumxfjd'] ?? 0, 'sumxfjd'),
      courses: pending,
    ));
    pending = [];
    pendingTerm = null;
  }
  if (pending.isNotEmpty) {
    throw FormatException('最后一个学期「$pendingTerm」没有汇总行');
  }
  return UndergradTranscript(terms.reversed.toList(), withheld: withheld);
}
