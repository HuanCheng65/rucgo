import 'dart:math' as math;

/// 「今天」页磁贴网格的摆放规则。
///
/// 每块磁贴记着自己在哪一格（[x] 列、[y] 行）、占几格宽高。规则照
/// react-grid-layout 的垂直压实模式，三条：
///
/// 1. **重叠判断**：两块的矩形相交就是重叠。
/// 2. **推开**：一块挪到某处、或者变大，压到的那些往下推到它的下边，被推的再压到
///    别的，接着往下推。
/// 3. **往上补**：每块都尽量往上挪，直到碰到上面的磁贴或者顶边——像有重力，不留
///    空洞。
///
/// 全是纯函数：传进来的不改，返回新的一份。拖动时每一帧都从拖动开始那一刻的布局
/// 重新算，不在上一帧的结果上累加，否则推过去的磁贴不会自己回来。
class GridRect {
  const GridRect(this.key, this.x, this.y, this.w, this.h);

  /// 认人用的键。两块磁贴的键不同。
  final String key;
  final int x;
  final int y;
  final int w;
  final int h;

  GridRect copyWith({int? x, int? y, int? w, int? h}) =>
      GridRect(key, x ?? this.x, y ?? this.y, w ?? this.w, h ?? this.h);

  int get bottom => y + h;

  bool overlaps(GridRect o) =>
      key != o.key && x < o.x + o.w && x + w > o.x && y < o.y + o.h && y + h > o.y;

  @override
  bool operator ==(Object other) =>
      other is GridRect &&
      other.key == key &&
      other.x == x &&
      other.y == y &&
      other.w == w &&
      other.h == h;

  @override
  int get hashCode => Object.hash(key, x, y, w, h);

  @override
  String toString() => '$key($x,$y ${w}x$h)';
}

/// 网格有几列。
const gridColumns = 4;

/// 整个布局占到第几行（最下面那块的下边）。
int gridHeight(Iterable<GridRect> layout) =>
    layout.fold(0, (m, r) => math.max(m, r.bottom));

/// 往上补齐：按从上到下、从左到右的顺序，每块尽量往上挪。
List<GridRect> compact(List<GridRect> layout) {
  final sorted = [...layout]
    ..sort((a, b) => a.y != b.y ? a.y.compareTo(b.y) : a.x.compareTo(b.x));
  final placed = <GridRect>[];
  for (var r in sorted) {
    // 先别比已放好的最低处还低，再一格一格往上试。
    r = r.copyWith(y: math.min(r.y, gridHeight(placed)));
    while (r.y > 0 && !placed.any(r.copyWith(y: r.y - 1).overlaps)) {
      r = r.copyWith(y: r.y - 1);
    }
    // 还压着谁（排序后不该有，但宽度不同的块可能卡住），就落到它下面。
    for (GridRect? hit = _firstHit(placed, r);
        hit != null;
        hit = _firstHit(placed, r)) {
      r = r.copyWith(y: hit.bottom);
    }
    placed.add(r);
  }
  // 按原来的顺序交回去，调用方的次序不被打乱。
  final byKey = {for (final r in placed) r.key: r};
  return [for (final r in layout) byKey[r.key]!];
}

GridRect? _firstHit(List<GridRect> placed, GridRect r) {
  for (final o in placed) {
    if (r.overlaps(o)) return o;
  }
  return null;
}

/// 把 [key] 那块放到 [target]（位置与大小都按它），压到的往下推，然后往上补齐。
///
/// [target] 越出网格右边时，先收回网格里：宽度不超过列数，右边不出界。
List<GridRect> place(List<GridRect> layout, String key, GridRect target) {
  final w = math.min(target.w, gridColumns);
  final x = target.x.clamp(0, gridColumns - w);
  final moved = target.copyWith(x: x, y: math.max(0, target.y), w: w);
  final current = {for (final r in layout) r.key: r};
  current[key] = moved;
  _pushDown(current, moved);
  // 被拖的那块也一起往上补：松手后它落在补齐之后的位置，拖动时的落点框画的就是它。
  return compact([for (final r in layout) current[r.key]!]);
}

/// 压到 [mover] 的都推到它下面，被推的再推别的。
void _pushDown(Map<String, GridRect> layout, GridRect mover) {
  final hits = layout.values.where(mover.overlaps).toList()
    ..sort((a, b) => a.y.compareTo(b.y));
  for (final hit in hits) {
    final pushed = hit.copyWith(y: mover.bottom);
    layout[hit.key] = pushed;
    _pushDown(layout, pushed);
  }
}

/// 两块对调位置，然后往上补齐。拖一块落在同样大小的另一块上、没等叠放就松手时用。
///
/// 只推不换的话，把电量拖到并排的余额那里，余额会被推到下一行，右边空出一个洞，
/// 而人想要的是两块换一下。
List<GridRect> swap(List<GridRect> layout, String a, String b) {
  final ra = layout.firstWhere((r) => r.key == a);
  final rb = layout.firstWhere((r) => r.key == b);
  return compact([
    for (final r in layout)
      if (r.key == a)
        r.copyWith(x: rb.x, y: rb.y)
      else if (r.key == b)
        r.copyWith(x: ra.x, y: ra.y)
      else
        r,
  ]);
}

/// 从第 [fromY] 行起，第一个放得下 [w]×[h] 的空位（先上后下、先左后右）。
///
/// 从叠放里移出一层时用：放在叠放旁边或下面最近的空当，不扔到最底下、也不留洞。
GridRect firstFit(List<GridRect> layout, String key, int w, int h, {int fromY = 0}) {
  for (var y = fromY;; y++) {
    for (var x = 0; x + w <= gridColumns; x++) {
      final spot = GridRect(key, x, y, w, h);
      if (!layout.any(spot.overlaps)) return spot;
    }
  }
}

/// 新加一块放在哪：最下面那一行，最左边。往上补齐会把它挪到能放下的最高处。
GridRect appendAt(List<GridRect> layout, String key, int w, int h) =>
    GridRect(key, 0, gridHeight(layout), w, h);
