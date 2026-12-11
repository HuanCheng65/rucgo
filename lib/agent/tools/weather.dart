import '../places/amap.dart';
import '../places/nearby.dart';
import '../places/saved_places.dart';
import '../results.dart';
import '../tool.dart';
import '../views.dart';

/// 天气：实况与几天的预报。用的是用户自己填的高德 Key。
class WeatherTool extends AgentTool {
  const WeatherTool();

  /// 学校所在的海淀区。
  static const campusArea = ('110108', '海淀区');

  @override
  String get name => 'weather';

  @override
  String get description =>
      '查天气，问「明天要带伞吗」「今天冷不冷」「周末天气」时用。'
      'where 不给就查学校所在的海淀区；用户说「我这儿」时写「我」（用用户此刻所在的区县，第一次会请用户允许使用位置）；'
      '问别的城市、区县写地名（「上海」「通州区」）。'
      '高德只给此刻的实况和今天起四天的预报（白天、夜间各一个天气与温度），没有逐小时，回答不要说到几点。'
      '结果的编号 wx_ 用组件放进回答。要用高德 Key，没填时结果会写明。';

  @override
  Map<String, Object?> get parameters => {
        'type': 'object',
        'properties': {
          'where': {'type': 'string', 'description': '哪里：不给是海淀区，「我」是用户所在的区县，或地名'},
        },
      };

  @override
  Set<String> get sites => const {};

  @override
  StepTopic topic(ToolArgs args, ToolContext context) {
    try {
      final where = args.string('where');
      return WeatherTopic(where == null || isMe(where) ? null : where);
    } on ToolArgumentError {
      return const WeatherTopic(null);
    }
  }

  @override
  Future<ToolOutput> run(ToolArgs args, ToolContext context) async {
    final where = args.string('where');
    final source = context.places ?? (throw const ToolUnavailable('这里查不了天气'));
    final key = await source.amapKey();
    if (key == null || key.isEmpty) {
      return ToolOutput(data: {
        'note': '用户还没填高德 Key，查不了天气。告诉用户可以到「设置 › Remi › 外部工具 › 高德地图」填一个高德开放平台的 Web 服务 Key。',
      });
    }
    final amap = context.amap(key);
    LocationUse? located;
    try {
      final (String, String) area;
      if (where == null || const {'学校', '人大', '人民大学', '中国人民大学', '海淀', '海淀区'}.contains(where.trim())) {
        area = campusArea;
      } else if (isMe(where)) {
        // 天气只要知道在哪个区县：大致位置也够。
        final locator = context.locator;
        final fix = locator == null ? null : await locator.here();
        if (fix == null) {
          area = campusArea;
          located = null;
        } else if (await locator!.onCampus(fix)) {
          area = campusArea;
          located = LocationUse.from;
        } else {
          area = await amap.district(fix) ?? campusArea;
          located = LocationUse.from;
        }
      } else if (findSaved(await source.saved(), where) case SavedPlace(spot: final spot?)) {
        // 常用地点：校内的就是海淀区，校外的按坐标查区县。
        area = spot.campusId != null ? campusArea : await amap.district(spot.location) ?? campusArea;
      } else {
        area = await amap.districtOf(where) ?? (throw ToolArgumentError('找不到「$where」这个地方，写城市或区县名。'));
      }
      final weather = await amap.weather(area.$1);
      final item = WeatherItem(weather);
      final id = context.refs.put('wx', 'weather:${area.$1}:${weather.reportedAt}', item);
      String days(DateTime d) {
        final diff = DateTime(d.year, d.month, d.day).difference(context.today).inDays;
        return switch (diff) { 0 => '今天', 1 => '明天', 2 => '后天', _ => '${d.month}月${d.day}日' };
      }

      return ToolOutput(
        data: {
          'area': weather.area.isEmpty ? area.$2 : weather.area,
          if (isMe(where ?? '') && located == null) 'note': '没有拿到用户的位置，查的是学校所在的海淀区',
          if (weather.now case final now?)
            'now': {
              'weather': now.weather,
              'temperature': '${now.temperature}°',
              'humidity': ?(now.humidity == null ? null : '${now.humidity}%'),
              'wind': ?(now.windDirection == null ? null : '${now.windDirection}风 ${now.windPower ?? ''}级'.trim()),
            },
          'days': [
            for (final d in weather.days)
              {
                'day': days(d.date),
                'daytime': d.dayWeather,
                'night': d.nightWeather,
                'temperature': '${d.low}° 至 ${d.high}°',
                'wind': ?(d.dayWind == null ? null : '${d.dayWind}风 ${d.dayPower ?? ''}级'.trim()),
              },
          ],
          'updated': ?weather.reportedAt,
          'view': '<group refs="$id"/>',
        },
        items: {id: item},
        location: located,
      );
    } on AmapError catch (error) {
      return ToolOutput(data: {
        'missing': [
          {'what': '高德天气', 'reason': '${error.reason}。请用户到「设置 › Remi › 外部工具 › 高德地图」检查 Key。'},
        ],
      });
    }
  }
}
