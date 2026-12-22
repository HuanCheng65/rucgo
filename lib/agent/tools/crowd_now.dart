import '../../systems/canteen/canteen.dart';
import '../../systems/sports/traffic.dart';
import '../places/nearby.dart';
import '../results.dart';
import '../tool.dart';
import 'format.dart';

/// 食堂与体育场馆此刻有多少人。两个都是学校的公开看板，不用登录。
class CrowdNowTool extends AgentTool {
  const CrowdNowTool();

  static const _parts = {'canteens', 'gyms'};

  static const _campuses = {'中关村': Campus.zhongguancun, '通州': Campus.tongzhou};

  @override
  String get name => 'crowd_now';

  @override
  String get returns => '{canteens?: {campus: string, window: string, updated: string, places: {name: string, people: number, peak: number, level: string}[]}, gyms?: {name: string, inside?: number, today?: number, this_hour_in?: number}[], missing?: object[]}（places 按人数从少到多排）';

  @override
  String get description =>
      '查食堂和体育场馆此刻的人数。问「现在食堂人多吗」「去哪个食堂人少」「健身房现在人多不多」「游泳馆现在去挤吗」时用。'
      'include 可选 canteens 食堂、gyms 体育场馆，不给就都要。campus 是食堂所在校区：中关村或通州，不给是中关村。'
      '食堂人数是最近半小时里刷卡消费的人，window 是统计的时段；level 按此刻人数占历史最多时的比例分：宽松、一般、拥挤、非常拥挤。'
      '场馆只有装了闸机的几处有数（都在中关村：世纪馆健身房、操房、瑜伽室、动感单车室，游泳馆泳池），inside 是此刻在馆人数，today 是今天进馆人次；'
      '没有 inside 的是今天还没有进出记录（闭馆或刚开馆）。';

  @override
  Map<String, Object?> get parameters => {
    'type': 'object',
    'properties': {
      'include': {
        'type': 'array',
        'items': {'type': 'string', 'enum': _parts.toList()},
        'description': '只要其中一项时给出',
      },
      'campus': {'type': 'string', 'enum': _campuses.keys.toList(), 'description': '食堂所在校区，不给是中关村'},
    },
  };

  @override
  Set<String> get sites => {Sites.crowd};

  @override
  StepTopic topic(ToolArgs args, ToolContext context) => const CrowdTopic();

  static String _level(Crowding c) => switch (c) {
    Crowding.relaxed => '宽松',
    Crowding.moderate => '一般',
    Crowding.crowded => '拥挤',
    Crowding.packed => '非常拥挤',
  };

  @override
  Future<ToolOutput> run(ToolArgs args, ToolContext context) async {
    final parts = args.choices('include', _parts) ?? _parts;
    final campusName = args.string('campus') ?? '中关村';
    final campus =
        _campuses[campusName] ?? (throw ToolArgumentError('campus 只能是 ${_campuses.keys.join('、')}，收到的是「$campusName」'));
    final data = context.data;
    final result = <String, Object?>{};
    final missing = <Map<String, Object?>>[];
    final missingKinds = <DataKind>{};
    var places = 0;
    // 中关村的食堂、场馆才按离用户多远排（用户在校内才排，见 Nearby）。
    final near = campus == Campus.zhongguancun ? await Nearby.of(context) : null;

    if (parts.contains('canteens')) {
      try {
        final board = await data.canteens(campus);
        result['canteens'] = {
          'campus': campus.query,
          'window': '${board.windowStart}-${board.windowEnd}',
          'updated': hm(board.updatedAt),
          'places': [
            for (final p in switch (near) {
              null => [...board.places]..sort((a, b) => a.current.compareTo(b.current)),
              final n => n.sort(board.places, (p) => n.metersTo([p.name])),
            })
              {
                'name': p.name,
                'people': p.current,
                'peak': p.peak,
                'level': _level(p.crowding),
                ...?near?.fields(near.metersTo([p.name])),
              },
          ],
        };
        places += board.places.length;
      } on Object catch (error) {
        missing.add(failureEntry('食堂人数', error));
        missingKinds.add(DataKind.crowdPlaces);
      }
    }

    if (parts.contains('gyms')) {
      try {
        final sites = await data.venueTraffic();
        final hour = context.now.hour;
        result['gyms'] = [
          for (final s in sites)
            {
              'name': '${s.site.venue}${s.site.name}',
              ...?near?.fields(near.metersTo([s.site.venue])),
              'inside': ?s.inside,
              'today': ?s.today,
              if (s.hours[hour] case final TrafficCount c) 'this_hour_in': c.inNum,
            },
        ];
        places += sites.length;
      } on Object catch (error) {
        missing.add(failureEntry('体育场馆人数', error));
        missingKinds.add(DataKind.crowdPlaces);
      }
    }

    if (missing.isNotEmpty) result['missing'] = missing;
    if (near != null) result['distance'] = near.basis;
    return ToolOutput(
      data: result,
      counts: {if (places > 0) DataKind.crowdPlaces: places},
      missing: missingKinds,
      location: near?.use,
    );
  }
}
