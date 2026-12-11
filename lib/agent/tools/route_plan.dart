import '../places/amap.dart';
import '../places/campus_places.dart';
import '../places/location.dart';
import '../places/nearby.dart';
import '../places/saved_places.dart';
import '../results.dart';
import '../tool.dart';
import '../views.dart';
import 'format.dart';

/// 怎么去某处：步行、骑行、公交地铁、驾车。用的是用户自己填的高德 Key。
class RoutePlanTool extends AgentTool {
  const RoutePlanTool();

  static const _modes = {
    'walk': TravelMode.walk,
    'bike': TravelMode.bike,
    'transit': TravelMode.transit,
    'drive': TravelMode.drive,
  };

  @override
  String get name => 'route_plan';

  @override
  String get description =>
      '规划路线，问「怎么去」「走过去多久」「下节课来得及吗」「去北京南站怎么坐车」「打车多少钱」时用。'
      'to 是终点：校内地点名、pl_ 编号，或校外的地名（「北京南站」「中关村地铁站」）。'
      'from 是起点，写法同 to；从用户此刻所在的地方出发写「我」（第一次会请用户允许使用位置）。'
      '不给 from 就是「我」；用户问的是以后某个时候（「周五」「明早」）又没说从哪出发，from 写「人民大学」。'
      'mode：walk 步行（不给时默认）、bike 骑行、transit 公交地铁、drive 驾车或打车。步行、骑行会一起给出两种的用时。'
      'transit 可给 at（YYYY-MM-DD HH:mm，出发时刻），首末班按它算。'
      '结果的编号 rt_ 用组件放进回答，卡片上有路线图和「开始导航」。要用高德 Key，没填时结果会写明。';

  @override
  Map<String, Object?> get parameters => {
        'type': 'object',
        'properties': {
          'to': {'type': 'string', 'description': '终点'},
          'from': {'type': 'string', 'description': '起点，不给就是「我」'},
          'mode': {'type': 'string', 'enum': _modes.keys.toList()},
          'at': {'type': 'string', 'description': '公交：出发时刻，YYYY-MM-DD HH:mm'},
        },
        'required': ['to'],
      };

  @override
  Set<String> get sites => const {};

  @override
  StepTopic topic(ToolArgs args, ToolContext context) {
    String? s(String key) {
      try {
        return args.string(key);
      } on ToolArgumentError {
        return null;
      }
    }

    return RouteTopic(s('to'), _modes[s('mode')] ?? TravelMode.walk);
  }

  @override
  Future<ToolOutput> run(ToolArgs args, ToolContext context) async {
    final toText = args.string('to') ?? (throw const ToolArgumentError('to 要写终点'));
    final fromText = args.string('from') ?? '我';
    final modeText = args.string('mode') ?? 'walk';
    final mode = _modes[modeText] ?? (throw ToolArgumentError('mode 只能是 ${_modes.keys.join('、')}'));
    final atText = args.string('at');
    final at = atText == null ? context.now : DateTime.tryParse(atText.replaceFirst(' ', 'T'));
    if (at == null) throw ToolArgumentError('at 写成 YYYY-MM-DD HH:mm，收到的是「$atText」');

    final source = context.places ?? (throw const ToolUnavailable('这里规划不了路线'));
    final key = await source.amapKey();
    if (key == null || key.isEmpty) {
      return ToolOutput(data: {
        'note': '用户还没填高德 Key，规划不了路线。告诉用户可以到「设置 › Remi › 外部工具 › 高德地图」填一个高德开放平台的 Web 服务 Key。',
      });
    }
    final amap = context.amap(key);
    final table = await source.table();

    try {
      final to = await _resolve(toText, table, context, amap);
      final from = await _resolve(fromText, table, context, amap);
      for (final end in [to, from]) {
        if (end case _Problem(:final note, :final card)) {
          return ToolOutput(data: {'note': note}, cards: [?card]);
        }
      }
      final (toAt, toName) = (to as _Point).place;
      final origin = (from as _Point).origin;
      final (fromAt, fromName) = from.place;

      final result = <String, Object?>{
        'to': toName,
        'from': switch (origin) {
          null => fromName,
          Origin(guessed: true, :final guessedFrom) => '用户的位置（没有位置权限，按今天上一节课的教室 $guessedFrom 推测）',
          _ => '用户此刻的位置',
        },
      };
      final RouteItem item;
      switch (mode) {
        case TravelMode.walk || TravelMode.bike || TravelMode.drive:
          final modes = mode == TravelMode.drive ? [mode] : [mode, mode == TravelMode.walk ? TravelMode.bike : TravelMode.walk];
          final paths = <AmapPath>[];
          String? taxi;
          for (final m in modes) {
            final (path, fee) = await amap.path(m, fromAt, toAt);
            if (path != null) paths.add(path);
            taxi ??= fee;
          }
          if (paths.isEmpty) return ToolOutput(data: {...result, 'note': '高德没有给出这段路线。'});
          final main = paths.first;
          result
            ..['mode'] = _modeName(main.mode)
            ..['distance'] = distanceText(main.meters.toDouble())
            ..['duration'] = _minutes(main.seconds);
          for (final other in paths.skip(1)) {
            result['${_modeName(other.mode)}_duration'] = _minutes(other.seconds);
          }
          if (main.mode != TravelMode.drive) result['steps'] = main.steps.take(8).toList();
          if (taxi != null) result['taxi_fee'] = '约 $taxi 元';
          item = RouteItem(to: toAt, toName: toName, from: fromAt, fromName: origin == null ? fromName : null, paths: paths);
        case TravelMode.transit:
          final route = await amap.transit(fromAt, toAt, at: at);
          if (route.plans.isEmpty) return ToolOutput(data: {...result, 'note': '高德没有找到公交地铁方案（距离太近或太远）。'});
          result
            ..['mode'] = '公交地铁'
            ..['depart_at'] = '${ymd(at)} ${hm(at)}'
            ..['plans'] = [
              for (final p in route.plans.take(3))
                {
                  'duration': _minutes(p.seconds),
                  'fee': ?(p.fee == null ? null : '${p.fee} 元'),
                  'walk': distanceText(p.walkMeters.toDouble()),
                  'rides': [
                    for (final r in p.rides)
                      [
                        '${r.line}${r.toward == null ? '' : '（往${r.toward}）'}',
                        '${r.from}上车，${r.to}下车，${r.stops} 站',
                        if (r.entrance != null) '${r.entrance}进站',
                        if (r.exit != null) '${r.exit}出站',
                      ].join('，'),
                  ],
                  'last_departure': ?p.lastDeparture,
                  if (p.night) 'night': '夜班车',
                },
            ];
          if (route.taxiFee != null) result['taxi_fee'] = '约 ${route.taxiFee} 元';
          item = RouteItem(to: toAt, toName: toName, from: fromAt, fromName: origin == null ? fromName : null, transit: route);
      }
      final id = context.refs.put('rt', 'route:${fromAt.text}:${toAt.text}:${mode.name}:${at.millisecondsSinceEpoch}', item);
      result['view'] = '<group refs="$id"/>';
      return ToolOutput(
        data: result,
        items: {id: item},
        location: switch (origin) {
          null => null,
          Origin(guessed: true) => LocationUse.guessed,
          _ => LocationUse.from,
        },
      );
    } on AmapError catch (error) {
      return ToolOutput(data: {
        'missing': [
          {'what': '高德地图', 'reason': '${error.reason}。请用户到「设置 › Remi › 外部工具 › 高德地图」检查 Key。'},
        ],
      }, missing: const {DataKind.places});
    }
  }

  /// 起点、终点：「我」、pl_ 编号、校内地点、高德输入提示的第一个。
  static Future<_End> _resolve(String text, CampusPlaces table, ToolContext context, AmapClient amap) async {
    if (isMe(text)) {
      final me = await context.locator?.me() ?? const MeUnavailable();
      if (me case MeAt(:final origin)) return _Point((origin.at, '我的位置'), origin: origin);
      final (note, card) = meProblem(me);
      return _Problem(note, card);
    }
    if (RegExp(r'^pl_\d+$').hasMatch(text)) {
      final item = context.refs.get<PlaceItem>(text, '地点');
      return _Point((item.location, item.name));
    }
    // 常用地点（「宿舍」「实验室」）：卡片上写用户起的名字。
    if (findSaved(await context.places!.saved(), text) case SavedPlace(:final label, spot: final spot?)) {
      return _Point((spot.location, label));
    }
    if (const {'学校', '人大', '人民大学', '中国人民大学', '校内', '学校里'}.contains(text.trim())) {
      // 说的是学校本身：从东门（地铁、公交都在这边）。
      final gate = table.byId('gate_e');
      if (gate != null) return _Point((gate.location, '中国人民大学东门'));
    }
    if (table.match(text, limit: 1).firstOrNull case final p?) return _Point((p.location, p.name));
    final tips = await amap.inputTips(text, near: table.center);
    if (tips.firstOrNull case final p?) return _Point((p.location, p.name));
    throw ToolArgumentError('找不到「$text」。写具体一点的地名，或先用 place_search 找到再给 pl_ 编号。');
  }

  static String _modeName(TravelMode m) => switch (m) {
        TravelMode.walk => 'walk',
        TravelMode.bike => 'bike',
        TravelMode.transit => 'transit',
        TravelMode.drive => 'drive',
      };

  static String _minutes(int seconds) {
    final m = (seconds / 60).ceil();
    return m < 60 ? '$m 分钟' : '${m ~/ 60} 小时${m % 60 == 0 ? '' : ' ${m % 60} 分钟'}';
  }
}

sealed class _End {
  const _End();
}

class _Point extends _End {
  const _Point(this.place, {this.origin});

  final (LngLat, String) place;

  /// 从用户的位置出发时有。
  final Origin? origin;
}

class _Problem extends _End {
  const _Problem(this.note, this.card);

  final String note;
  final AssistantCard? card;
}
