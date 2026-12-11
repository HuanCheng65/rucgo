import '../places/amap.dart';
import '../places/campus_places.dart';
import '../places/location.dart';
import '../places/nearby.dart';
import '../places/saved_places.dart';
import '../results.dart';
import '../tool.dart';
import '../views.dart';

/// 找地方：校内的楼、宿舍、食堂、校门先查本机的校内地点表；表里没有的、校外的、一类
/// 店铺（打印店、便利店）用户填了高德 Key 才去高德搜。
class PlaceSearchTool extends AgentTool {
  const PlaceSearchTool();

  @override
  String get name => 'place_search';

  @override
  String get description =>
      '找地方在哪：问「校医院在哪」「公二怎么走」「品园 3 楼在哪」「附近哪有打印店」时用。'
      'query 写地点名（照用户的叫法，如「公二」「学活」「西2门」）或一类地方（打印店、便利店、咖啡）。'
      '找一类店铺、设施时给 near：在哪附近找，写校内地点名或 pl_ 编号；用户说「附近」「离我最近」「我这儿」时写「我」，'
      '用的是用户此刻的位置（第一次会请用户允许）；用户没说在哪就写「人民大学」。'
      '校内的楼、宿舍、食堂、校门、场馆先查 App 里的校内地点表（中关村校区与北校区），结果带备注和最近的校门。'
      '表里没有的、校外的地点和店铺要用高德搜，用户在设置里填了高德 Key 才搜得了；没填时结果会写明，请用户到「设置 › Remi › 外部工具 › 高德地图」填。'
      '结果的编号 pl_ 用组件放进回答，卡片上有地图和「查看路线」（在高德里从当前位置走过去的路线）；高德来的店铺可能已搬走或关门，回答时说「高德上显示」。';

  @override
  Map<String, Object?> get parameters => {
        'type': 'object',
        'properties': {
          'query': {'type': 'string', 'description': '地点名或一类地方'},
          'near': {'type': 'string', 'description': '找一类店铺、设施时：在哪附近找（校内地点名、pl_ 编号，或「我」）'},
        },
        'required': ['query'],
      };

  @override
  Set<String> get sites => const {};

  @override
  StepTopic topic(ToolArgs args, ToolContext context) => PlaceSearchTopic(_query(args));

  static String? _query(ToolArgs args) {
    try {
      return args.string('query');
    } on ToolArgumentError {
      return null;
    }
  }

  /// 高德搜校内地点时，离校区中心多远以内算校内（北校区在一公里外）。
  static const _campusRadius = 2000.0;

  /// 找一类店铺时的范围。
  static const _aroundRadius = 1000;

  @override
  Future<ToolOutput> run(ToolArgs args, ToolContext context) async {
    final query = args.string('query') ?? (throw const ToolArgumentError('query 要写地点名或一类地方'));
    final nearText = args.string('near');
    final source = context.places ?? (throw const ToolUnavailable('这里查不了地点'));
    final table = await source.table();
    final key = await source.amapKey();
    final amap = key == null || key.isEmpty ? null : context.amap(key);

    final found = <(String, PlaceItem, Map<String, Object?>)>[];
    Origin? fromMe;

    void fromTable(CampusPlace p, {Nearby? near}) {
      final meters = near?.metersTo([p.name]);
      final gate = p.isGate ? null : table.nearestGate(p.location);
      final parent = p.parent == null ? null : table.byId(p.parent!);
      final gateText = gate == null || gate.$2 > 1500 ? null : '离${gate.$1.name}约 ${_meters(gate.$2)}';
      final item = PlaceItem(
        name: p.name,
        location: p.location,
        kind: p.category,
        detail: [p.note, gateText].whereType<String>().join('，'),
        tel: null,
        distance: meters == null ? null : distanceText(meters, rough: near!.origin.guessed),
      );
      final id = context.refs.put('pl', 'campus:${p.id}', item);
      found.add((id, item, {
        'id': id,
        'name': p.name,
        if (p.aliases.isNotEmpty) 'aliases': p.aliases,
        'category': p.category,
        'in': ?parent?.name,
        'note': ?p.note,
        if (gate != null) 'nearest_gate': '${gate.$1.name}，直线约 ${_meters(gate.$2)}',
        ...?near?.fields(meters),
      }));
    }

    void fromAmap(AmapPlace p, {LngLat? from, String? fromName}) {
      final distance = p.distance?.toDouble() ?? from?.distanceTo(p.location);
      final item = PlaceItem(
        name: p.name,
        location: p.location,
        kind: p.type,
        detail: [
          p.address,
          if (distance != null && fromName != null && fromMe == null) '离$fromName约 ${_meters(distance)}',
        ].whereType<String>().where((s) => s.isNotEmpty).join('，'),
        tel: p.tel,
        openToday: p.openToday,
        distance: fromMe == null || distance == null ? null : distanceText(distance, rough: fromMe.guessed),
      );
      final id = context.refs.put('pl', 'amap:${p.id.isEmpty ? p.name : p.id}', item);
      found.add((id, item, {
        'id': id,
        'name': p.name,
        'type': ?p.type,
        'address': ?p.address,
        if (distance != null) 'distance': '${fromName ?? '校区中心'}直线约 ${_meters(distance)}',
        'tel': ?p.tel,
        'open_today': ?p.openToday,
      }));
    }

    final result = <String, Object?>{};
    final cards = <AssistantCard>[];
    LocationUse? located;
    try {
      if (nearText != null) {
        // 一类店铺、设施：在某处附近找。
        LngLat center;
        String centerName;
        if (isMe(nearText)) {
          switch (await _me(context)) {
            case MeAt(:final origin):
              center = origin.at;
              centerName = origin.guessed ? '${origin.guessedFrom}（按课表推测的位置）' : '用户';
              fromMe = origin;
              located = origin.guessed ? LocationUse.guessed : LocationUse.from;
            case final Me other:
              final (note, card) = meProblem(other);
              result['note'] = note;
              if (card != null) cards.add(card);
              return ToolOutput(data: result, cards: cards);
          }
        } else {
          final resolved = await _resolveNear(nearText, table, context, amap);
          center = resolved.$1;
          centerName = resolved.$2;
        }
        if (amap == null) {
          // 没有 Key 也先看看表里有没有这一类（「食堂」「校门」）。
          table.match(query).forEach(fromTable);
          if (found.isEmpty) result['note'] = _noKey(query);
        } else {
          result['source'] = '高德周边搜索，$centerName周围 $_aroundRadius 米内，由近到远';
          for (final p in await amap.around(query, center: center, radius: _aroundRadius)) {
            fromAmap(p, from: center, fromName: centerName);
          }
        }
      } else {
        final near = await Nearby.of(context);
        final hits = table.match(query);
        for (final p in near == null ? hits : near.sort(hits, (p) => near.metersTo([p.name]))) {
          fromTable(p, near: near);
        }
        if (near != null && found.isNotEmpty) {
          result['distance'] = near.basis;
          located = near.use;
        }
        if (found.isNotEmpty) {
          result['source'] = '校内地点表';
        } else if (amap == null) {
          result['note'] = _noKey(query);
        } else {
          result['source'] = '校内地点表里没有，以下是高德搜到的';
          final tips = await amap.inputTips(query, near: table.center);
          final inside = [for (final p in tips) if (p.location.distanceTo(table.center) <= _campusRadius) p];
          for (final p in (inside.isEmpty ? tips : inside).take(6)) {
            fromAmap(p, from: table.center, fromName: '校区中心');
          }
          if (found.isEmpty) {
            for (final p in await amap.around(query, center: table.center, radius: _campusRadius.round())) {
              fromAmap(p, from: table.center, fromName: '校区中心');
            }
          }
        }
      }
    } on AmapError catch (error) {
      result['missing'] = [
        {'what': '高德地图', 'reason': '${error.reason}。请用户到「设置 › Remi › 外部工具 › 高德地图」检查 Key。'},
      ];
    }

    if (found.isEmpty && !result.containsKey('note') && !result.containsKey('missing')) {
      result['note'] = '没找到「$query」。可以换个叫法再找。';
    }
    result['places'] = [for (final (_, _, data) in found) data];
    if (found.isNotEmpty) {
      final refs = [for (final (id, _, _) in found) id].join(' ');
      result['view'] = found.length == 1 ? '<group refs="$refs"/>' : '<list refs="$refs"/>';
    }
    return ToolOutput(
      data: result,
      counts: {if (found.isNotEmpty) DataKind.places: found.length},
      missing: {if (result.containsKey('missing')) DataKind.places},
      items: {for (final (id, item, _) in found) id: item},
      cards: cards,
      location: located,
    );
  }

  /// [near] 换成坐标与一个名字：pl_ 编号、表里的地点，或「人民大学」这类说校区本身的。
  /// 都认不出又有 Key 时用高德输入提示取第一个。
  static Future<(LngLat, String)> _resolveNear(
    String near,
    CampusPlaces table,
    ToolContext context,
    AmapClient? amap,
  ) async {
    if (RegExp(r'^pl_\d+$').hasMatch(near)) {
      final item = context.refs.get<PlaceItem>(near, '地点');
      return (item.location, item.name);
    }
    if (findSaved(await context.places!.saved(), near) case SavedPlace(:final label, spot: final spot?)) {
      return (spot.location, '$label（${spot.name}）');
    }
    if (CampusPlaces.normalize(near).isEmpty || const {'学校', '校内', '人大', '校园', '中关村'}.contains(near)) {
      return (table.center, '校内');
    }
    if (table.match(near).firstOrNull case final p?) return (p.location, p.name);
    if (amap != null) {
      if ((await amap.inputTips(near, near: table.center)).firstOrNull case final p?) return (p.location, p.name);
    }
    throw ToolArgumentError('near 写的「$near」找不到。写校内地点名、pl_ 编号，或「人民大学」。');
  }

  static Future<Me> _me(ToolContext context) async =>
      await context.locator?.me() ?? const MeUnavailable();

  static String _noKey(String query) => '校内地点表里没有「$query」。表里只有校内的楼、宿舍、食堂、校门、场馆；店铺和校外的地点要用高德搜，'
      '用户还没填高德 Key。告诉用户可以到「设置 › Remi › 外部工具 › 高德地图」填一个高德开放平台的 Web 服务 Key，填了就能搜。';

  static String _meters(double m) => m < 1000 ? '${(m / 10).round() * 10} 米' : '${(m / 100).round() / 10} 公里';
}
