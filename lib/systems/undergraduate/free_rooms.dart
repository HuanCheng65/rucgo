import '../json.dart';

/// 本科教务「自习教室查询」（资源码 XSMH1706）的数据：哪栋楼、哪间教室在某天某个
/// 大节是空的。研究生账号也能查。
///
/// 网页的做法是先按「学期 + 周次 + 星期 + 大节」取各楼的空闲数，点开一栋楼再取
/// 它的空闲教室清单。这里照着来。

/// 查空闲教室的底子：当前学期、它的校历、作息时间。
class RoomTerm {
  const RoomTerm({
    required this.code,
    required this.firstMonday,
    required this.weeks,
    required this.periods,
  });

  /// 学期代码，如「2026-2027-1」。
  final String code;

  /// 第一周的星期一。
  final DateTime firstMonday;

  /// 这学期有几周。
  final int weeks;

  final List<RoomPeriod> periods;

  /// 学期最后一天。
  DateTime get lastDay =>
      DateTime(firstMonday.year, firstMonday.month, firstMonday.day + weeks * 7 - 1);

  /// [day] 是第几周的星期几（都从 1 起）。不在这学期里返回 null。
  (int week, int weekday)? slotOf(DateTime day) {
    final date = DateTime(day.year, day.month, day.day);
    final offset = date.difference(firstMonday).inDays;
    if (offset < 0 || offset >= weeks * 7) return null;
    return (offset ~/ 7 + 1, offset % 7 + 1);
  }
}

/// 学期字典里标着「当前学期」（`sfdqxqcode` 为 1）的那一个。
String parseCurrentTerm(Map<String, dynamic> dictionary) {
  _check(dictionary, '学期字典');
  final rows = (dictionary['data'] as Map?)?['JwPublicXnxq'];
  if (rows is! List) throw const FormatException('学期字典里没有 JwPublicXnxq');
  final current = rows.cast<Map<String, dynamic>>().where((r) => r['sfdqxqcode'] == '1');
  if (current.length != 1) {
    throw FormatException('学期字典里标为当前学期的有 ${current.length} 个');
  }
  return _text(current.single, 'id');
}

/// 一个大节，如「第一大节 08:00–09:30」。查询时按大节查。
class RoomPeriod {
  const RoomPeriod({
    required this.name,
    required this.smallPeriods,
    required this.start,
    required this.end,
  });

  /// 「第一大节」。
  final String name;

  /// 它包含的小节，教务的写法「01,02」，查询时原样带上。
  final String smallPeriods;

  /// 起止，教务的写法是整数 800、930（时分连写）。
  final int start;
  final int end;

  Duration get from => _clock(start);
  Duration get to => _clock(end);

  static Duration _clock(int hhmm) =>
      Duration(hours: hhmm ~/ 100, minutes: hhmm % 100);
}

/// 作息时间：`findPksjInfoByOne` 回一套方案，里面每个大节一行。
List<RoomPeriod> parseRoomPeriods(Map<String, dynamic> body) {
  _check(body, '作息时间');
  final modes = body['data'];
  if (modes is! List || modes.length != 1) {
    throw FormatException('作息时间应当正好一套，实际是 ${describeJsonShape(body)}');
  }
  final bigs = (modes.single as Map)['pkgl00201list'];
  if (bigs is! List || bigs.isEmpty) {
    throw const FormatException('作息时间里没有大节（pkgl00201list）');
  }
  return [
    for (final big in bigs.cast<Map<String, dynamic>>())
      RoomPeriod(
        name: _text(big, 'djname1'),
        smallPeriods: _text(big, 'zyxjs'),
        start: _int(big, 'idjkssj'),
        end: _int(big, 'idjjssj'),
      ),
  ]..sort((a, b) => a.start.compareTo(b.start));
}

/// 一栋楼在某个时段的空闲情况。
class BuildingVacancy {
  const BuildingVacancy({
    required this.id,
    required this.name,
    required this.campus,
    required this.free,
    required this.total,
  });

  /// 取这栋楼的空闲教室清单时要带上。
  final String id;
  final String name;

  /// 「中关村校区」「苏州校区」。
  final String campus;
  final int free;
  final int total;

  // 按楼认人：同一栋楼重取一遍空闲数，它的教室清单不必跟着重取。
  @override
  bool operator ==(Object other) => other is BuildingVacancy && other.id == id;

  @override
  int get hashCode => id.hashCode;
}

/// `findJxlInfo` 回各楼的空闲数（`kxsl`）与教室总数（`jszl`），网页已按空闲数排好。
List<BuildingVacancy> parseBuildings(Map<String, dynamic> body) {
  _check(body, '各楼空闲数');
  final rows = body['data'];
  if (rows is! List) {
    throw FormatException('各楼空闲数的 data 不是数组：${describeJsonShape(body)}');
  }
  return [
    for (final row in rows.cast<Map<String, dynamic>>())
      BuildingVacancy(
        id: _text(row, 'id'),
        name: _text(row, 'jxl_name'),
        campus: _text(row, 'xq_name'),
        free: _int(row, 'kxsl'),
        total: _int(row, 'jszl'),
      ),
  ];
}

/// 一间空教室。
class FreeRoom {
  const FreeRoom({required this.name, required this.type});

  /// 「教二2101」。
  final String name;

  /// 「多媒体教室」这类。
  final String type;
}

/// `findKxjsList` 回一页教室。一次要全部（页大小给到 1000），条数对不上就是没取全，
/// 直接抛，不悄悄只显示一部分。
List<FreeRoom> parseFreeRooms(Map<String, dynamic> body) {
  _check(body, '空闲教室');
  final data = body['data'];
  if (data is! Map) {
    throw FormatException('空闲教室的 data 不是对象：${describeJsonShape(body)}');
  }
  final items = data['items'];
  final count = data['rowCount'];
  if (items is! List || count is! int || count != items.length) {
    throw FormatException('空闲教室共 $count 间，这一页拿到 ${items is List ? items.length : items}');
  }
  return [
    for (final row in items.cast<Map<String, dynamic>>())
      FreeRoom(name: _text(row, 'js_name'), type: _text(row, 'classroomtype_name')),
  ];
}

void _check(Map<String, dynamic> body, String what) {
  if (body['errorCode'] != 'success') {
    throw FormatException('$what返回「${body['errorMessage'] ?? body['errorCode']}」');
  }
}

String _text(Map<String, dynamic> row, String key) {
  final value = row[key];
  if (value is! String || value.trim().isEmpty) {
    throw FormatException('$key 是「$value」，不是非空文字');
  }
  return value.trim();
}

int _int(Map<String, dynamic> row, String key) {
  final value = row[key];
  if (value is int) return value;
  if (value is String) {
    final parsed = int.tryParse(value);
    if (parsed != null) return parsed;
  }
  throw FormatException('$key 是「$value」，不是整数');
}
