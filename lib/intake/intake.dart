/// 识别层：从一段文字或几张截图里认出有哪几件事、各是什么。
///
/// 这一层不知道有待办、日程、作业：每种东西在 `ui/intake/kinds.dart` 登记一份
/// [IntakeSpec]，说明什么算这一种、要找哪些字段，识别时照着问模型。认出来的先给用户核对，
/// 由各自的模块保存。依赖只有一个方向：它们依赖这一层，这一层不依赖它们。
library;

/// 要从原文里找的一个字段。
class IntakeField {
  const IntakeField(this.name, this.describe);

  /// JSON 里的键。几种东西可以用同一个字段（如截止），名字和说明都要一样。
  final String name;

  /// 给模型看的说明：写什么、什么格式、没有时写什么。
  final String describe;
}

/// 一种东西怎么认。
class IntakeSpec {
  const IntakeSpec({required this.id, required this.describe, this.fields = const []});

  /// 编号，模型用它说是哪一种。
  final String id;

  /// 什么算这一种，给模型看。与别的种类容易混的地方要写清楚归谁。
  final String describe;

  /// 标题、课程、原文每种都有，不用列。
  final List<IntakeField> fields;
}

/// 认出来的一件。
class IntakeFound {
  const IntakeFound({
    required this.kind,
    required this.title,
    this.course,
    this.quote,
    this.values = const IntakeValues({}),
  });

  /// [IntakeSpec.id]，一定是给出的几种之一。
  final String kind;
  final String title;

  /// 课程名，一定在给出的名单里。
  final String? course;

  /// 原文里与它有关的话，逐字。
  final String? quote;
  final IntakeValues values;
}

/// 一天，或一天里的某一刻（[timed]）。
typedef IntakeMoment = ({DateTime at, bool timed});

/// 模型给的字段。内容不能全信，格式不对的一律当没有。
class IntakeValues {
  const IntakeValues(this.json);

  final Map<String, Object?> json;

  String? text(String name) => _text(json[name]);

  /// 去掉空的与重复的。
  List<String> texts(String name) => switch (json[name]) {
        final List<Object?> all => {for (final x in all) ?_text(x)}.toList(),
        _ => const [],
      };

  bool flag(String name) => json[name] == true;

  /// 一组对象，如要交的几个文件。
  List<IntakeValues> items(String name) => switch (json[name]) {
        final List<Object?> all => [
            for (final x in all)
              if (x is Map) IntakeValues(x.cast<String, Object?>()),
          ],
        _ => const [],
      };

  /// `YYYY-MM-DD` 或 `YYYY-MM-DD HH:MM`。
  IntakeMoment? moment(String name) {
    final m = RegExp(r'^(\d{4})-(\d{1,2})-(\d{1,2})(?:[ T](\d{1,2}):(\d{2}))?').firstMatch(text(name) ?? '');
    if (m == null) return null;
    final [y, mo, d] = [for (var i = 1; i <= 3; i++) int.parse(m[i]!)];
    final day = DateTime(y, mo, d);
    if (day.month != mo || day.day != d) return null;
    final h = int.parse(m[4] ?? '24'), min = int.parse(m[5] ?? '0');
    // 「24:00」是当天最后一刻，写成次日零点会显示成第二天，当成只说了哪一天。
    if (h > 23 || min > 59) return (at: day, timed: false);
    return (at: DateTime(y, mo, d, h, min), timed: true);
  }

  static String? _text(Object? v) => v is String && v.trim().isNotEmpty ? v.trim() : null;
}

/// 原文从哪里来，各模块保存时一并记下。
class IntakeOrigin {
  const IntakeOrigin({required this.kind, this.id, this.from});

  /// `text`、`image`、`mail`、`notice`。
  final String kind;

  /// 对方那里的编号，如「邮箱/邮件编号」。
  final String? id;
  final String? from;
}
