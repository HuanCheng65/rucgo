import '../opening.dart';
import '../places/campus_places.dart';
import '../places/saved_places.dart';
import '../results.dart';
import '../tool.dart';
import '../views.dart';

/// 存一项常用地点：用户说「我实验室在立德楼 7 层」时。只改本机，不过授权关；用户在
/// 设置 › 位置里能看、能改、能删。
class PlaceSaveTool extends AgentTool {
  const PlaceSaveTool();

  @override
  bool get writes => true;

  @override
  String get name => 'place_save';

  @override
  String get returns => '{saved: string, place: string, note?: string, replaced?: string}';

  @override
  String get description => '''
保存用户的常用地点，之后可以在路线、附近和天气中直接使用名称。同名地点会被改写。宿舍已按绑定的电费房间自动保存。
- label：用户的称呼，如「实验室」。place：楼名、地址或 pl_ 编号。note：楼层或房间号。''';

  @override
  Map<String, Object?> get parameters => {
        'type': 'object',
        'properties': {
          'label': {'type': 'string', 'description': '用户怎么称呼这个地方（实验室、住处、常去的球场）'},
          'place': {'type': 'string', 'description': '在哪：楼名、小区名、地址，或 pl_ 编号'},
          'note': {'type': 'string', 'description': '楼层、房间号这类补充，没有时不传'},
        },
        'required': ['label', 'place'],
      };

  @override
  Set<String> get sites => const {};

  @override
  StepTopic topic(ToolArgs args, ToolContext context) => PlaceSaveTopic(args.string('label'));

  @override
  Future<ToolOutput> run(ToolArgs args, ToolContext context) async {
    final label = args.string('label')?.trim() ?? (throw const ToolArgumentError('label 必填'));
    final placeText = args.string('place')?.trim() ?? (throw const ToolArgumentError('place 必填'));
    final note = args.string('note')?.trim();
    if (label.isEmpty || label.length > 12) throw const ToolArgumentError('label 写一个简短的称呼（12 字以内）');
    final source = context.places ?? (throw const ToolUnavailable('这里存不了常用地点'));
    final remember = source.remember ?? (throw const ToolUnavailable('这里存不了常用地点'));
    final saved = await source.saved();
    if (label == SavedPlace.dormLabel && saved.any((p) => p.isDorm)) {
      return ToolOutput(data: {
        'note': '宿舍按校园卡里绑定的电费房间，已经有了。用户换了宿舍的话，请他在「校园卡 › 电费」里改绑定的房间。',
      });
    }
    final spot = await _spot(placeText, context, source);
    final old = saved.where((p) => !p.isDorm && p.label == label).firstOrNull;
    final (icon, hue) = defaultLook(label);
    final place = await remember(SavedPlace(
      id: old?.id ?? '',
      label: label,
      icon: old?.icon ?? icon,
      hue: old?.hue ?? hue,
      spot: spot,
      note: note == null || note.isEmpty ? null : note,
    ));
    return ToolOutput(data: {
      'saved': place.label,
      'place': spot.name,
      'note': ?place.note,
      if (old != null) 'replaced': '原来是${old.spot?.name ?? ''}',
    }, told: {
      ('context', 'place:${place.label}'):
          OpeningFact('常用地点「${place.label}」', placeFact(spot.name, place.note)),
    });
  }

  /// place 指的是哪：pl_ 编号、校内地点表、高德输入提示的第一个。
  static Future<SavedSpot> _spot(String text, ToolContext context, PlaceSource source) async {
    if (RegExp(r'^pl_\d+$').hasMatch(text)) {
      final item = context.refs.get<PlaceItem>(text, '地点');
      return SavedSpot(name: item.name, location: item.location);
    }
    final table = await source.table();
    if (table.match(text, limit: 1).firstOrNull case final p?) {
      return SavedSpot(name: p.name, location: p.location, campusId: p.id);
    }
    final key = await source.amapKey();
    if (key != null && key.isNotEmpty) {
      final tips = await context.amap(key).inputTips(text, near: table.center);
      if (tips.firstOrNull case final p?) return SavedSpot(name: p.name, location: p.location, poiId: p.id.isEmpty ? null : p.id);
      throw ToolArgumentError('找不到「$text」。写具体一点的地名，或先用 place_search 找到再给 pl_ 编号。');
    }
    throw ToolArgumentError('校内地点表里没有「$text」，校外的地方要用高德搜，用户还没填高德 Key。'
        '告诉用户可以到「设置 › 位置与地图 › 高德地图」填 Key，或到「设置 › 位置与地图 › 常用地点」自己添加。');
  }
}
