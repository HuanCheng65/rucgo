import '../../systems/booking/booking.dart';
import '../results.dart';
import '../tool.dart';
import 'format.dart';

/// 找能预约的研讨间与社区空间的空闲时段。只查，约由 space_book 做。
class SpaceSearchTool extends AgentTool {
  const SpaceSearchTool();

  /// 最多查几类空间。jyc 那份部署每个接口约 1.4 秒才放行一次，一类空间就是一次请求，
  /// 全部查一遍要一分多钟；先查约过的，其余报给模型，由它决定要不要缩小范围再查。
  static const maxTypes = 6;

  /// 社区空间最多查几处：每处的时段要单独取一次。
  static const maxCommunity = 4;

  /// 最多返回几个候选。
  static const maxCandidates = 8;

  @override
  String get name => 'space_search';

  @override
  String get description => '查能预约的研讨间、自习室等空间和学生社区空间在某天的空闲时段，返回候选（编号 sp_1、sp_2……）。'
      '只查空闲，不预约。问「明天下午有没有空的研讨室」「周五晚上能约哪个讨论间」时用。'
      'date 必填（空间预约通常只开放含当天在内的三天）；from、to 是想用的时间范围（HH:MM）；minutes 是要用多久，默认 60；'
      'people 是人数，默认 1，人数不符合房间要求的会排除；kind 是空间名称里的关键字，如「研讨」「讨论」「自习」「静音」「社区」。'
      '用户约过的空间排在前面（booked_before 是约过的次数）。'
      '用户要约时，把候选编号交给 space_book 约下；space_book 约不了的再交给 app_open 打开预约页。'
      '结果里 not_checked 列出这次没查的空间类别，需要时用更具体的 kind 再查。';

  @override
  Map<String, Object?> get parameters => {
        'type': 'object',
        'properties': {
          'date': {'type': 'string', 'description': '哪一天，YYYY-MM-DD'},
          'from': {'type': 'string', 'description': '最早从几点开始，HH:MM'},
          'to': {'type': 'string', 'description': '最晚到几点结束，HH:MM'},
          'minutes': {'type': 'integer', 'description': '要连续用多少分钟'},
          'people': {'type': 'integer', 'description': '几个人用'},
          'kind': {'type': 'string', 'description': '空间名称里的关键字'},
        },
        'required': ['date'],
      };

  @override
  Set<String> get sites => {Sites.booking, Sites.hall};

  @override
  StepTopic topic(ToolArgs args, ToolContext context) => SpacesTopic(args.date('date'));

  @override
  Future<ToolOutput> run(ToolArgs args, ToolContext context) async {
    final date = args.date('date') ?? (throw const ToolArgumentError('date 必填'));
    final minutes = args.integer('minutes') ?? 60;
    final people = args.integer('people') ?? 1;
    final kind = args.string('kind');
    if (minutes <= 0) throw const ToolArgumentError('minutes 应大于 0');
    if (people <= 0) throw const ToolArgumentError('people 应大于 0');
    if (date.isBefore(context.today)) throw const ToolArgumentError('不能查已经过去的日子');
    var from = args.clock('from') ?? Duration.zero;
    final to = args.clock('to') ?? const Duration(hours: 24);
    if (date == context.today) {
      final now = context.now.difference(context.today);
      if (now > from) from = now;
    }
    if (to <= from) throw const ToolArgumentError('时间范围不对：to 要晚于 from，而且今天已经过去的时间不算');
    final need = Duration(minutes: minutes);

    final data = context.data;
    final missing = <Map<String, Object?>>[];
    final missingKinds = <DataKind>{};
    final candidates = <_Candidate>[];
    final notChecked = <String>[];

    // 约过几次：空间预约按房间名记，社区空间按资源记。取不到历史不影响查空闲，只是不排序。
    var booked = <String, int>{};
    try {
      for (final r in await data.reservations()) {
        booked[r.roomName] = (booked[r.roomName] ?? 0) + 1;
      }
    } on Object catch (error) {
      missing.add(failureEntry('预约历史（候选未按常用排序）', error));
      booked = {};
    }

    // 「社区」指学生社区空间；去掉它剩下的才是对研讨间等空间的筛选词。
    final keyword = kind?.replaceAll('社区', '').trim() ?? '';
    final wantsCommunity = kind == null || kind.contains('社区');
    final wantsRooms = kind == null || keyword.isNotEmpty;

    if (wantsRooms) {
      try {
        final catalog = await data.spaceCatalog();
        for (final MapEntry(key: site, value: error) in catalog.failures.entries) {
          missing.add(failureEntry('${site.system.id.name} 的场馆', error));
        }
        // 约过的场馆先查：房间名里带着场馆名的，算这个场馆约过。
        int used(String name) =>
            booked.entries.where((e) => e.key.contains(name)).fold(0, (sum, e) => sum + e.value);
        final venues = [for (final g in catalog.campuses) ...g.venues]
          ..sort((a, b) => used(b.name).compareTo(used(a.name)));
        // 场馆一处一次请求，凑够 [maxTypes] 类就不再往下问。
        final matched = <RoomType>[];
        for (final venue in venues) {
          if (matched.length >= maxTypes) {
            notChecked.add(venue.name);
            continue;
          }
          try {
            for (final t in await data.roomTypes(venue)) {
              if (keyword.isNotEmpty && !t.name.contains(keyword) && !venue.name.contains(keyword)) continue;
              if (matched.length >= maxTypes) {
                notChecked.add('${venue.name} · ${t.name}');
              } else {
                matched.add(t);
              }
            }
          } on Object catch (error) {
            missing.add(failureEntry('${venue.name} 的空间类别', error));
          }
        }
        for (final type in matched) {
          try {
            for (final room in await data.rooms(type, date)) {
              final policy = room.policy;
              if (people < policy.minUsers || people > policy.maxUsers) continue;
              if (need < policy.minDuration || need > policy.maxDuration) continue;
              final free = _freeWindows(room.availability, from, to, need);
              if (free.isEmpty) continue;
              candidates.add(_Candidate(
                key: 'room:${type.site.system.id.name}:${room.id}',
                value: RoomLink(room, date),
                place: '${type.venue.name} · ${room.name}',
                detail: {
                  'type': type.name,
                  if (room.address.isNotEmpty) 'address': room.address,
                  'people': policy.minUsers == policy.maxUsers
                      ? '${policy.minUsers} 人'
                      : '${policy.minUsers}-${policy.maxUsers} 人',
                  'duration': '${policy.minDuration.inMinutes}-${policy.maxDuration.inMinutes} 分钟',
                },
                free: [for (final w in free) '${clockOf(w.$1)}-${clockOf(w.$2)}'],
                start: free.first.$1,
                bookedBefore: booked[room.name] ?? 0,
              ));
            }
          } on Object catch (error) {
            missing.add(failureEntry('${type.venue.name} · ${type.name}', error));
          }
        }
      } on Object catch (error) {
        missing.add(failureEntry('研讨间等空间', error));
        missingKinds.add(DataKind.spaces);
      }
    }

    if (wantsCommunity) {
      try {
        final resources = await data.communityResources();
        var used = <int, int>{};
        try {
          for (final o in await data.communityOrders()) {
            used[o.resourceId] = (used[o.resourceId] ?? 0) + 1;
          }
        } on Object catch (error) {
          missing.add(failureEntry('社区空间预约历史（候选未按常用排序）', error));
          used = {};
        }
        final ordered = [...resources]..sort((a, b) => (used[b.id] ?? 0).compareTo(used[a.id] ?? 0));
        for (final (i, resource) in ordered.indexed) {
          if (i >= maxCommunity) {
            notChecked.add(resource.name);
            continue;
          }
          try {
            final slots = await data.communitySlots(resource.id, date);
            // 一格一小时左右，连着的几格合成一段，够 [need] 长的才算。
            final windows = <(Duration, Duration)>[];
            for (final slot in slots) {
              if (!slot.bookable || slot.from < from || slot.to > to) continue;
              if (windows.isNotEmpty && windows.last.$2 == slot.from) {
                windows.last = (windows.last.$1, slot.to);
              } else {
                windows.add((slot.from, slot.to));
              }
            }
            final open = [for (final w in windows) if (w.$2 - w.$1 >= need) w];
            if (open.isEmpty) continue;
            candidates.add(_Candidate(
              key: 'community:${resource.id}',
              value: CommunityLink(resource.id, resource.name),
              place: resource.name,
              detail: {
                'type': '学生社区空间',
                if (resource.address.isNotEmpty) 'address': resource.address,
                if (resource.capacity > 0) 'capacity': '${resource.capacity} 人',
              },
              free: [for (final w in open) '${clockOf(w.$1)}-${clockOf(w.$2)}'],
              start: open.first.$1,
              bookedBefore: used[resource.id] ?? 0,
            ));
          } on Object catch (error) {
            missing.add(failureEntry(resource.name, error));
          }
        }
      } on Object catch (error) {
        missing.add(failureEntry('学生社区空间', error));
        missingKinds.add(DataKind.communitySpaces);
      }
    }

    candidates.sort((a, b) {
      final used = b.bookedBefore.compareTo(a.bookedBefore);
      return used != 0 ? used : a.start.compareTo(b.start);
    });
    final shown = candidates.take(maxCandidates).toList();
    return ToolOutput(
      data: {
        'date': '${ymd(date)}（${weekdayName(date)}）',
        'window': '${clockOf(from)}-${clockOf(to)}',
        'minutes': minutes,
        'people': people,
        'candidates': [
          for (final c in shown)
            {
              'id': context.refs.put('sp', c.key, c.value),
              'place': c.place,
              ...c.detail,
              'free': c.free,
              if (c.bookedBefore > 0) 'booked_before': c.bookedBefore,
            },
        ],
        if (candidates.length > shown.length) 'more': '另有 ${candidates.length - shown.length} 处有空，可缩小范围再查',
        if (candidates.isEmpty) 'note': '查过的空间在这个时间范围里都没有空',
        if (notChecked.isNotEmpty) 'not_checked': notChecked,
        if (missing.isNotEmpty) 'missing': missing,
      },
      counts: {DataKind.spaces: shown.length},
      missing: missingKinds,
    );
  }

  /// 一间房在 [from]–[to] 里连续空着、至少 [need] 长的几段。
  ///
  /// 服务端把「已过去」与「已被约走」都放进同一张不可约的表，这里不分，只说现在能约的。
  static List<(Duration, Duration)> _freeWindows(DayAvailability a, Duration from, Duration to, Duration need) {
    final slice = a.slice.inMinutes > 0 ? a.slice : const Duration(minutes: 30);
    final start = from > a.opensAt ? from : a.opensAt;
    final end = to < a.closesAt ? to : a.closesAt;
    // 起点对齐到时段格上：只能从整格开始约。
    var t = a.opensAt;
    while (t < start) {
      t += slice;
    }
    final windows = <(Duration, Duration)>[];
    Duration? open;
    for (; t + slice <= end; t += slice) {
      if (a.isFree(t, t + slice)) {
        open ??= t;
      } else {
        if (open != null && t - open >= need) windows.add((open, t));
        open = null;
      }
    }
    if (open != null && t - open >= need) windows.add((open, t));
    return windows;
  }
}

class _Candidate {
  const _Candidate({
    required this.key,
    required this.value,
    required this.place,
    required this.detail,
    required this.free,
    required this.start,
    required this.bookedBefore,
  });

  final String key;
  final AppLink value;
  final String place;
  final Map<String, Object?> detail;
  final List<String> free;
  final Duration start;
  final int bookedBefore;
}
