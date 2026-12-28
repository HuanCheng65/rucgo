import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'tile_grid.dart';
import 'dependencies.dart';

/// 「今天」页网格里的一块：一块磁贴，或者叠在一起的几块。
///
/// 叠放与单块是同一种东西：[members] 只有一个就是单块。各层共用这一块的位置与
/// 大小，大小受各层上下限的交集约束（见 [TileSpec]）。
class TileSlot {
  const TileSlot({required this.key, required this.members, required this.rect});

  /// 认人用的键，存进本机，拖动、动画都按它对应。
  final String key;

  /// 叠着的磁贴，按层的顺序。至少一个。
  final List<String> members;

  /// 在网格里的位置与大小。[GridRect.key] 与 [key] 相同。
  final GridRect rect;

  TileSlot copyWith({List<String>? members, GridRect? rect}) =>
      TileSlot(key: key, members: members ?? this.members, rect: rect ?? this.rect);

  Map<String, Object> toJson() => {
        'key': key,
        'members': members,
        'x': rect.x,
        'y': rect.y,
        'w': rect.w,
        'h': rect.h,
      };

  factory TileSlot.fromJson(Map<String, dynamic> json) {
    final key = json['key'];
    final members = json['members'];
    if (key is! String || members is! List || members.isEmpty) {
      throw FormatException('存的磁贴格式不对：$json');
    }
    int cells(String k) => switch (json[k]) {
          final int v when v >= 0 => v,
          final v => throw FormatException('存的磁贴 $k 是「$v」'),
        };
    return TileSlot(
      key: key,
      members: members.cast<String>(),
      rect: GridRect(key, cells('x'), cells('y'), cells('w'), cells('h')),
    );
  }
}

/// 第一次打开时的布局：大体是改成磁贴之前「今天」页的样子，加一条智能叠放与课表
/// 下面的「建议」。
///
/// 预约只占一行：多数时候没有预约，那时它是去订的入口，不必占两行。智能叠放平时
/// 停在「周次」（离考试周、放假还有几天），出分时翻到「新成绩」。只影响新装、恢复
/// 默认时的布局，已经排过的人不动。
const defaultTodayTiles = [
  TileSlot(key: 'schedule', members: ['schedule'], rect: GridRect('schedule', 0, 0, 4, 3)),
  TileSlot(key: 'todos', members: ['todos'], rect: GridRect('todos', 0, 3, 4, 2)),
  TileSlot(key: 'suggestions', members: ['suggestions'], rect: GridRect('suggestions', 0, 5, 4, 2)),
  TileSlot(key: 'reservations', members: ['reservations'], rect: GridRect('reservations', 0, 7, 4, 1)),
  TileSlot(key: 'balance', members: ['balance'], rect: GridRect('balance', 0, 8, 2, 2)),
  TileSlot(key: 'power', members: ['power'], rect: GridRect('power', 2, 8, 2, 2)),
  TileSlot(key: 'smart', members: ['week', 'newGrades', 'evaluation'], rect: GridRect('smart', 0, 10, 4, 1)),
  TileSlot(key: 'notices', members: ['notices'], rect: GridRect('notices', 0, 11, 4, 3)),
];

/// 存布局的键，与设置项在同一个 [SharedPreferencesWithCache] 里。
const todayTilesKey = 'todayTiles';

/// 「今天」页的布局。改了就存，存的是每块是什么、在哪、多大。
///
/// 只记布局，不记叠放当前翻到第几层：那是看的时候的状态，下次打开从第一层看起。
class TodayTilesNotifier extends Notifier<List<TileSlot>> {
  SharedPreferencesWithCache get _prefs => ref.read(preferencesProvider);

  @override
  List<TileSlot> build() {
    final saved = ref.watch(preferencesProvider).getString(todayTilesKey);
    if (saved == null) return defaultTodayTiles;
    final list = jsonDecode(saved);
    if (list is! List) throw FormatException('存的磁贴布局不是数组：$saved');
    return [for (final item in list) TileSlot.fromJson(item as Map<String, dynamic>)];
  }

  Future<void> _save(List<TileSlot> slots) async {
    state = slots;
    await _prefs.setString(
        todayTilesKey, jsonEncode([for (final s in slots) s.toJson()]));
  }

  /// 换成一份新的位置与大小（拖动、改大小松手时）。键与层都不变。
  Future<void> arrange(List<GridRect> rects) {
    final byKey = {for (final r in rects) r.key: r};
    return _save([for (final s in state) s.copyWith(rect: byKey[s.key]!)]);
  }

  /// 加一块磁贴，放在最下面，再整体往上补齐。返回新这一块的键。
  Future<String> add(String id, {required int w, required int h}) async {
    final key = '$id-${DateTime.now().microsecondsSinceEpoch}';
    final rects = compact([
      for (final s in state) s.rect,
      appendAt([for (final s in state) s.rect], key, w, h),
    ]);
    final slots = [
      ...state,
      TileSlot(key: key, members: [id], rect: rects.last),
    ];
    await _arranged(slots, rects);
    return key;
  }

  /// 把 [member] 放在 [at] 这个位置（从磁贴库直接拖过来），其余磁贴换成 [others]
  /// 里让开后的位置。返回新这一块的键。
  Future<String> insert(String member, GridRect at, List<GridRect> others) async {
    final key = '$member-${DateTime.now().microsecondsSinceEpoch}';
    final rect = GridRect(key, at.x, at.y, at.w, at.h);
    final slots = [...state, TileSlot(key: key, members: [member], rect: rect)];
    await _arranged(slots, compact([...others, rect]));
    return key;
  }

  /// 去掉一块；它是叠放时去掉其中一层。交回的函数把它连同自己的设置放回原处。
  Future<Future<void> Function()> remove(String key, String member) async {
    final before = state;
    final values = ref.read(tileConfigProvider.notifier).valuesOf(key, member);
    await _remove(key, member);
    final after = state;
    return () => _putBack(key, member, values, before: before, after: after);
  }

  /// 移除以后没再动过布局就整个退回；动过的只把这一块放回最近的空当，不冲掉后来的改动。
  Future<void> _putBack(
    String key,
    String member,
    Map<String, Object> values, {
    required List<TileSlot> before,
    required List<TileSlot> after,
  }) async {
    if (identical(state, after)) {
      await _save(before);
    } else {
      final was = before.firstWhere((s) => s.key == key);
      final at = state.indexWhere((s) => s.key == key);
      if (at >= 0) {
        await _save([
          for (final s in state)
            if (s.key == key)
              s.copyWith(members: [...s.members]..insert(was.members.indexOf(member).clamp(0, s.members.length), member))
            else
              s,
        ]);
      } else {
        final spot = firstFit([for (final s in state) s.rect], key, was.rect.w, was.rect.h, fromY: was.rect.y);
        final slots = [...state, TileSlot(key: key, members: [member], rect: spot)];
        await _arranged(slots, compact([for (final s in slots) s.rect]));
      }
    }
    await ref.read(tileConfigProvider.notifier).restore(key, member, values);
  }

  Future<void> _remove(String key, String member) async {
    await ref.read(tileConfigProvider.notifier).drop(key, member);
    final slot = state.firstWhere((s) => s.key == key);
    if (slot.members.length > 1) {
      return _save([
        for (final s in state)
          s.key == key
              ? s.copyWith(members: [...s.members]..remove(member))
              : s,
      ]);
    }
    final rest = [for (final s in state) if (s.key != key) s];
    return _arranged(rest, compact([for (final s in rest) s.rect]));
  }

  /// 布局里所有 [member] 都拿掉（删应用时，它的磁贴不能留着）。
  Future<void> removeEverywhere(String member) async {
    for (final slot in [...state]) {
      if (slot.members.contains(member)) await remove(slot.key, member);
    }
  }

  /// 把 [from] 整块叠到 [onto] 上。大小沿用 [onto] 的；能不能叠由调用方先判断。
  Future<void> stack(String from, String onto) async {
    final moving = state.firstWhere((s) => s.key == from);
    final configs = ref.read(tileConfigProvider.notifier);
    for (final m in moving.members) {
      await configs.move(from, onto, m);
    }
    final rest = [
      for (final s in state)
        if (s.key == onto)
          s.copyWith(members: [...s.members, ...moving.members])
        else if (s.key != from)
          s,
    ];
    await _arranged(rest, compact([for (final s in rest) s.rect]));
  }

  /// 把叠放里的一层拿出来，单独放在叠放旁边或下面最近的空当。
  Future<void> takeOut(String key, String member, {required int w, required int h}) async {
    final slot = state.firstWhere((s) => s.key == key);
    if (slot.members.length < 2) throw StateError('「$key」不是叠放，没有层可以移出');
    final rest = [
      for (final s in state)
        s.key == key ? s.copyWith(members: [...s.members]..remove(member)) : s,
    ];
    final out = '$member-${DateTime.now().microsecondsSinceEpoch}';
    await ref.read(tileConfigProvider.notifier).move(key, out, member);
    final spot = firstFit([for (final s in rest) s.rect], out, w, h, fromY: slot.rect.y);
    final slots = [...rest, TileSlot(key: out, members: [member], rect: spot)];
    await _arranged(slots, compact([for (final s in slots) s.rect]));
  }

  /// 叠放里第 [from] 层挪到第 [to] 层（[to] 是挪完以后它在第几层）。
  Future<void> reorder(String key, int from, int to) => _save([
        for (final s in state)
          if (s.key == key)
            s.copyWith(members: () {
              final m = [...s.members];
              final member = m.removeAt(from);
              m.insert(to, member);
              return m;
            }())
          else
            s,
      ]);

  Future<void> _arranged(List<TileSlot> slots, List<GridRect> rects) {
    final byKey = {for (final r in rects) r.key: r};
    return _save([for (final s in slots) s.copyWith(rect: byKey[s.key]!)]);
  }

  /// 恢复默认布局。交回的函数换回恢复之前的那一份：按「撤销」要的
  /// 就是原来那份，恢复默认之后又挪过几下也照样换回。
  Future<Future<void> Function()> reset() async {
    final before = state;
    await _prefs.remove(todayTilesKey);
    state = defaultTodayTiles;
    return () => _save(before);
  }
}

final todayTilesProvider = NotifierProvider<TodayTilesNotifier, List<TileSlot>>(
  TodayTilesNotifier.new,
  name: 'todayTiles',
);

/// 一块叠放的开关，见 [StackOptionsNotifier]。
class StackOptions {
  const StackOptions({this.rotate = true});

  /// 智能轮换：自动翻到最要紧的一层。关掉就一直停在手动翻到的那层（没翻过是第一层）。
  /// 只在自己放的几层之间翻，不往里插别的磁贴。
  final bool rotate;

  StackOptions copyWith({bool? rotate}) => StackOptions(rotate: rotate ?? this.rotate);
}

/// 存磁贴自己的设置的键，见 `tile_options.dart`。
const todayTileConfigKey = 'todayTileConfig';

/// 存叠放开关的键。
const todayStacksKey = 'todayStacks';

/// 各块叠放的开关，按叠放的键记；没记过的就是默认（开着）。
///
/// 与布局分开存：开关是叠放的设置，不是它在哪、多大，混进布局会让布局的格式
/// 跟着开关变。
class StackOptionsNotifier extends Notifier<Map<String, StackOptions>> {
  SharedPreferencesWithCache get _prefs => ref.read(preferencesProvider);

  @override
  Map<String, StackOptions> build() {
    final saved = ref.watch(preferencesProvider).getString(todayStacksKey);
    if (saved == null) return const {};
    final map = jsonDecode(saved);
    if (map is! Map<String, dynamic>) throw FormatException('存的叠放开关不是对象：$saved');
    return {
      for (final MapEntry(:key, :value) in map.entries)
        // 早先还存过「显示建议」（`suggest`），那套机制已经去掉，读到就不管它。
        key: switch (value) {
          {'rotate': final bool rotate} => StackOptions(rotate: rotate),
          _ => throw FormatException('存的叠放开关「$key」格式不对：$value'),
        },
    };
  }

  StackOptions of(String key) => state[key] ?? const StackOptions();

  Future<void> set(String key, StackOptions options) async {
    state = {...state, key: options};
    await _prefs.setString(todayStacksKey, jsonEncode({
      for (final MapEntry(:key, :value) in state.entries)
        key: {'rotate': value.rotate},
    }));
  }
}

final stackOptionsProvider =
    NotifierProvider<StackOptionsNotifier, Map<String, StackOptions>>(
  StackOptionsNotifier.new,
  name: 'stackOptions',
);

/// 一块磁贴在设置里的名字：哪一块、哪一层。
String tileInstance(String slotKey, String member) => '$slotKey|$member';

/// 所有磁贴自己的设置：「哪一块|哪一层」→ 选项 → 值。没设过的不在里面。
///
/// 选项有哪些、默认是什么由磁贴声明（见 `tile_options.dart`），这里只管存。层在
/// 叠放之间搬动时，设置跟着搬，见 [TodayTilesNotifier.stack]、[TodayTilesNotifier.takeOut]。
class TileConfigNotifier extends Notifier<Map<String, Map<String, Object>>> {
  SharedPreferencesWithCache get _prefs => ref.read(preferencesProvider);

  @override
  Map<String, Map<String, Object>> build() {
    final saved = ref.watch(preferencesProvider).getString(todayTileConfigKey);
    if (saved == null) return const {};
    final map = jsonDecode(saved);
    if (map is! Map<String, dynamic>) throw FormatException('存的磁贴设置不是对象：$saved');
    return {
      for (final MapEntry(:key, :value) in map.entries)
        key: switch (value) {
          final Map<String, dynamic> m => m.map((k, v) => MapEntry(k, v as Object)),
          _ => throw FormatException('存的磁贴设置「$key」不是对象：$value'),
        },
    };
  }

  Map<String, Object> valuesOf(String slotKey, String member) =>
      state[tileInstance(slotKey, member)] ?? const {};

  Future<void> set(String slotKey, String member, String option, Object value) {
    final key = tileInstance(slotKey, member);
    return _save({
      ...state,
      key: {...?state[key], option: value},
    });
  }

  /// 一层搬到别的块（叠上去、移出来）：设置跟过去。
  Future<void> move(String fromSlot, String toSlot, String member) {
    final values = state[tileInstance(fromSlot, member)];
    if (values == null) return Future.value();
    return _save({
      for (final MapEntry(:key, :value) in state.entries)
        if (key != tileInstance(fromSlot, member)) key: value,
      tileInstance(toSlot, member): values,
    });
  }

  /// 一层移除了：它的设置不再留着。
  Future<void> drop(String slotKey, String member) {
    if (!state.containsKey(tileInstance(slotKey, member))) return Future.value();
    return _save({
      for (final MapEntry(:key, :value) in state.entries)
        if (key != tileInstance(slotKey, member)) key: value,
    });
  }

  /// 撤销移除：设置放回来。
  Future<void> restore(String slotKey, String member, Map<String, Object> values) =>
      values.isEmpty ? Future.value() : _save({...state, tileInstance(slotKey, member): values});

  Future<void> _save(Map<String, Map<String, Object>> next) async {
    state = next;
    await _prefs.setString(todayTileConfigKey, jsonEncode(next));
  }
}

final tileConfigProvider =
    NotifierProvider<TileConfigNotifier, Map<String, Map<String, Object>>>(
  TileConfigNotifier.new,
  name: 'tileConfig',
);
