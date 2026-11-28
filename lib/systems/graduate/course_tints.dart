import '../cache.dart';
import 'timetable.dart';

/// 每门课分到色板上的哪一档。
///
/// **这份对应关系是存在磁盘上的，不是每次算出来的。**算的办法都有各自的毛病：
///
/// - 按课程代码哈希：撞色。二十档放十五门课，一次都不撞的概率不到六分之一，而同一
///   张表上两门课同色，扫一眼会当成同一门。
/// - 按排序后的位次依次分配：不撞，但**一退课，排在它后面的课全部换色**。开学头两周
///   增删课是常事，整张表跟着变一遍色，比撞色更让人无所适从。
///
/// 存下来就两头都不占：已经分过的课一直用原来那一档；新选的课挑一个当前没人用的空
/// 档补上；退掉的课把它那一档让出来。**因此重启、刷新、增课、退课，留下来的课颜色
/// 都不动。**
class CourseTints {
  const CourseTints(this._slots);

  const CourseTints.empty() : _slots = const {};

  /// 班级代码 → 档位。
  final Map<String, int> _slots;

  Map<String, int> get slots => Map.unmodifiable(_slots);

  /// 这门课分到第几档。没分过的返回 0——取色发生在画的过程中，那里抛异常只会得到
  /// 一块灰方格；真正该拦住的是「课表没装配好」，那在 [Timetable] 里已经拦了。
  int of(String classCode) => _slots[classCode] ?? 0;

  /// 按当前这批课重算一份：留下的不动，新的补空档，退掉的移除。
  ///
  /// [slotCount] 是色板长度。课比色板还多的时候只能重复，此时优先把重复的两门排远
  /// 一点——挨着的两块同色最容易看错。
  CourseTints reconcile(Iterable<String> classCodes, {required int slotCount}) {
    // 排序只为了让「谁先挑空档」有个确定的答案，与最终颜色无关：已经分过的课
    // 不受影响，新课之间谁先谁后不影响各自拿到的是不是空档。
    final codes = classCodes.toSet().toList()..sort();

    final kept = <String, int>{};
    final taken = <int>{};
    for (final code in codes) {
      final slot = _slots[code];
      if (slot != null && taken.add(slot)) kept[code] = slot;
    }

    for (final code in codes) {
      if (kept.containsKey(code)) continue;
      // 档位全占满了才谈得上重复，此时开新的一轮。
      if (taken.length >= slotCount) taken.clear();
      final slot = _farthestFree(taken, slotCount);
      kept[code] = slot;
      taken.add(slot);
    }

    return CourseTints(kept);
  }

  /// 挑一个离已用档位最远的空档。
  ///
  /// **不能挨着号往下发。**色板是按色相等距排开的，相邻两档正是最接近的一对；七门
  /// 课依次拿到 0 到 6 号，屏幕上就是七个挨在一起的色相，明明有二十档可用却像只有
  /// 三四种颜色。这里改成每次都挑离已有颜色最远的那一档，同屏的几门课因而铺满整个
  /// 色环。并列时取号小的那个，保证结果是确定的。
  static int _farthestFree(Set<int> taken, int slotCount) {
    if (taken.isEmpty) return 0;

    var best = 0;
    var bestGap = -1;
    for (var slot = 0; slot < slotCount; slot++) {
      if (taken.contains(slot)) continue;
      var gap = slotCount;
      for (final used in taken) {
        final straight = (slot - used).abs();
        final round = straight < slotCount - straight
            ? straight
            : slotCount - straight;
        if (round < gap) gap = round;
      }
      if (gap > bestGap) {
        bestGap = gap;
        best = slot;
      }
    }
    return best;
  }

  /// 与 [other] 分得一模一样。用来判断要不要回写磁盘。
  bool sameAs(CourseTints other) {
    if (_slots.length != other._slots.length) return false;
    for (final entry in _slots.entries) {
      if (other._slots[entry.key] != entry.value) return false;
    }
    return true;
  }

  Map<String, Object?> toJson() => {..._slots};

  /// 从存下来的那份读回来。读不出来的条目直接跳过——分色是装饰，为它整页报错不值得，
  /// 而丢掉的条目下一次 [reconcile] 会当成新课重新补上。
  factory CourseTints.fromJson(Object? body) {
    if (body is! Map) return const CourseTints.empty();
    return CourseTints({
      for (final entry in body.entries)
        if (entry.key is String && entry.value is int)
          entry.key as String: entry.value as int,
    });
  }
}

/// 读出 [key] 下存着的配色，按 [timetable] 的课补齐，变了才写回。
///
/// **存下来是为了增退课时其余的课不换色**，理由见 [CourseTints]。研究生与本科两个
/// 课表来源共用这一步。
Future<CourseTints> storedTints(
  JsonCache cache,
  String key,
  Timetable timetable, {
  required int slots,
}) async {
  final stored = CourseTints.fromJson((await cache.read(key))?.value);
  final tints = stored.reconcile(
    [for (final course in timetable.courses) course.classCode],
    slotCount: slots,
  );
  if (!tints.sameAs(stored)) await cache.write(key, tints.toJson());
  return tints;
}
