/// 结果按离用户多远排：空教室、研讨间、食堂、校内地点共用。什么时候排见 `location.dart`。
library;

import '../results.dart';
import '../tool.dart';
import 'campus_places.dart';
import 'location.dart';

class Nearby {
  Nearby(this.origin, this.table);

  final Origin origin;
  final CampusPlaces table;

  /// 用户在校内、可以排时才有。
  static Future<Nearby?> of(ToolContext context) async {
    final locator = context.locator;
    if (locator == null) return null;
    final origin = await locator.forRanking();
    if (origin == null) return null;
    return Nearby(origin, await locator.places());
  }

  final _cache = <String, double?>{};

  /// 到某处（楼名、食堂名、地址里含着的地名）的直线距离，认不出为空。
  double? metersTo(Iterable<String?> names) {
    for (final name in names) {
      if (name == null || name.isEmpty) continue;
      final m = _cache.putIfAbsent(name, () {
        final p = table.match(name, limit: 1).firstOrNull;
        return p == null ? null : origin.at.distanceTo(p.location);
      });
      if (m != null) return m;
    }
    return null;
  }

  /// 写进结果的两项：距离与估的步行时间。
  Map<String, Object?> fields(double? meters) => meters == null
      ? const {}
      : {'distance': distanceText(meters, rough: origin.guessed), 'walk': '约 ${walkMinutes(meters)} 分钟'};

  /// 结果里交代距离怎么来的。
  String get basis => origin.guessed
      ? '已按距离由近到远排。用户没有给位置权限，距离按今天上一节课的教室（${origin.guessedFrom}）推测，回答里说明是推测的'
      : '已按离用户当前位置的距离由近到远排';

  /// 按距离排，认不出地点的放在后面、保持原来的先后。
  List<T> sort<T>(List<T> items, double? Function(T) meters) {
    final indexed = [for (final (i, item) in items.indexed) (i, item, meters(item))];
    indexed.sort((a, b) {
      final (ai, _, am) = a;
      final (bi, _, bm) = b;
      if (am == null && bm == null) return ai.compareTo(bi);
      if (am == null) return 1;
      if (bm == null) return -1;
      final c = am.compareTo(bm);
      return c != 0 ? c : ai.compareTo(bi);
    });
    return [for (final (_, item, _) in indexed) item];
  }

  /// 过程行上写哪一种。
  LocationUse get use => origin.guessed ? LocationUse.guessed : LocationUse.here;
}

/// 用户说的是不是自己这儿。
bool isMe(String text) => const {
      '我', '我这', '我这儿', '我这里', '这', '这儿', '这里', '附近', '当前位置', '我的位置', '我在的地方', '当前', 'me', 'here',
    }.contains(text.trim().toLowerCase());

/// 「我」取不到时告诉模型什么，拒绝过权限时另给一张「前往设置」的卡。
(String, AssistantCard?) meProblem(Me me) => switch (me) {
      MeDenied() => (
          '没有位置权限，取不到用户的位置。界面上已给出「前往设置」。请用户说在哪个地点附近，或到系统设置里允许 RUCGo 使用位置。',
          const LocationOffCard(),
        ),
      MeCoarse(onCampus: true) => ('用户只允许了大致位置，只知道在学校里，算不准远近。请用户说在哪栋楼附近。', null),
      MeCoarse() => ('用户只允许了大致位置，算不准远近。请用户说在哪个地点附近。', null),
      MeUnavailable() => ('这次没取到用户的位置（定位关着或信号弱）。请用户说在哪个地点附近。', null),
      MeAt() => throw StateError('取到了位置不是问题'),
    };
