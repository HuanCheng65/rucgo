import '../../systems/booking/booking.dart';
import '../../systems/booking/booking_site.dart';
import '../results.dart';
import '../tool.dart';
import '../views.dart';
import 'format.dart';

/// 找能预约的研讨间与成长空间的空闲时段。只查，约由 space_book 做。
class SpaceSearchTool extends AgentTool {
  const SpaceSearchTool();

  /// 最多查几类空间。jyc 那份部署每个接口约 1.4 秒才放行一次，一类空间就是一次请求，
  /// 全部查一遍要一分多钟；先查约过的，其余报给模型，由它决定要不要缩小范围再查。
  static const maxTypes = 6;

  /// 成长空间最多查几处：每处的时段要单独取一次。
  static const maxCommunity = 4;

  /// kind 里指成长空间的词。整词先匹配，免得「成长空间」去掉「成长」后剩下「空间」被当成
  /// 研讨间的筛选词。
  static final _communityWord = RegExp('(成长|社区)(空间)?');

  /// 最多返回几个候选。
  static const maxCandidates = 8;

  /// 排在前面的几处研讨间等空间带上预约时要另填的栏目（extras），让 space_book 第一次
  /// 就能填上。一间房一次请求，jyc 那份部署同一接口约 1.4 秒放行一次，只能一个接一个
  /// 地取，所以只取前两处：用户多半约排在前面的。
  static const maxExtras = 2;

  @override
  String get name => 'space_search';

  @override
  String get description => '查能预约的研讨间、自习室等空间和成长空间在某天的空闲时段，返回候选（编号 sp_1、sp_2……）。'
      '只查空闲，不预约。问「明天下午有没有空的研讨室」「周五晚上能约哪个讨论间」时用，要约之前也先用它。'
      'date 必填（空间预约通常只开放含当天在内的三天）；from、to 是想用的时间范围（HH:MM），用户没说就不给，查全天；'
      'minutes 是要连续用多久，用户没说就不给，按每处空间单次可约的最短时长查；'
      'people 是人数，用户没说就不给，不按人数筛，每个候选写着容纳人数；kind 是空间名称里的关键字，如「研讨」「讨论」「自习」「静音」「成长空间」。'
      '空闲时段已经避开了用户这一天的课（avoided_classes 列出避开的课）。'
      '用户约过的空间排在前面，history 写着约过几次；研讨间等空间的候选带 purposes（这处空间可选的用途）与 last_purpose（用户上次在这个站点选的用途）。'
      '排在前面的几处研讨间等空间还带 extras：预约时要另填的栏目，每栏写着名字、是否必填、类型；自由文本栏按 space_book 的说明从用户原话填，标着要在预约页填的栏目助手填不了。'
      '用户要约时，把候选编号交给 space_book 约下；space_book 约不了的，在回答里用 <open refs="sp_…"/> 放它的预约页。'
      '结果里 not_checked 列出这次没查的空间类别，需要时用更具体的 kind 再查。';

  @override
  Map<String, Object?> get parameters => {
        'type': 'object',
        'properties': {
          'date': {'type': 'string', 'description': '哪一天，YYYY-MM-DD'},
          'from': {'type': 'string', 'description': '最早从几点开始，HH:MM'},
          'to': {'type': 'string', 'description': '最晚到几点结束，HH:MM'},
          'minutes': {'type': 'integer', 'description': '要连续用多少分钟；用户没说就不给'},
          'people': {'type': 'integer', 'description': '几个人用；用户没说就不给'},
          'kind': {'type': 'string', 'description': '空间名称里的关键字'},
        },
        'required': ['date'],
      };

  /// 门户：避开课要取当天的日程。
  @override
  Set<String> get sites => {Sites.booking, Sites.hall, Sites.portal};

  @override
  StepTopic topic(ToolArgs args, ToolContext context) => SpacesTopic(args.date('date'));

  @override
  Future<ToolOutput> run(ToolArgs args, ToolContext context) async {
    final date = args.date('date') ?? (throw const ToolArgumentError('date 必填'));
    final minutes = args.integer('minutes');
    final people = args.integer('people');
    final kind = args.string('kind');
    if (minutes != null && minutes <= 0) throw const ToolArgumentError('minutes 应大于 0');
    if (people != null && people <= 0) throw const ToolArgumentError('people 应大于 0');
    if (date.isBefore(context.today)) throw const ToolArgumentError('不能查已经过去的日子');
    var from = args.clock('from') ?? Duration.zero;
    final to = args.clock('to') ?? const Duration(hours: 24);
    if (date == context.today) {
      final now = context.now.difference(context.today);
      if (now > from) from = now;
    }
    if (to <= from) throw const ToolArgumentError('时间范围不对：to 要晚于 from，而且今天已经过去的时间不算');

    final data = context.data;
    final missing = <Map<String, Object?>>[];
    final missingKinds = <DataKind>{};
    final candidates = <_Candidate>[];
    final notChecked = <String>[];

    // 约过几次：空间预约按房间名记，成长空间按资源记。取不到历史不影响查空闲，只是不排序。
    var booked = <String, int>{};
    var history = <Reservation>[];
    try {
      history = await data.reservations();
      for (final r in history) {
        booked[r.roomName] = (booked[r.roomName] ?? 0) + 1;
      }
    } on Object catch (error) {
      missing.add(failureEntry('预约历史（候选未按常用排序，也没有上次的用途）', error));
      booked = {};
    }

    // 这一天的课：空闲时段避开它们。取不到课表照样查，只是没避开，在 missing 里说明。
    final classes = <(Duration, Duration, String)>[];
    try {
      for (final day in await data.schedule(date, date)) {
        for (final e in day.events) {
          if (e.categoryId != _courseCategory || e.allDay) continue;
          classes.add((e.from.difference(date), e.to.difference(date), e.title));
        }
      }
    } on Object catch (error) {
      missing.add(failureEntry('课表（空闲时段没有避开课）', error));
    }

    // 各站点的用途清单，一站取一次。
    final purposes = <BookingSite, List<UseType>>{};
    Future<List<UseType>?> purposesOf(BookingSite site) async {
      if (purposes[site] case final list?) return list;
      try {
        return purposes[site] = await data.useTypes(site);
      } on Object catch (error) {
        missing.add(failureEntry('${site.system.id.name} 的可选用途', error));
        return purposes[site] = const [];
      }
    }

    // 「成长空间」「成长」指成长空间；它从前叫学生社区空间，「社区」也照样认。去掉
    // 这些剩下的才是对研讨间等空间的筛选词。
    final keyword = kind?.replaceAll(_communityWord, '').trim() ?? '';
    final wantsCommunity = kind == null || kind.contains(_communityWord);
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
              if (people != null && (people < policy.minUsers || people > policy.maxUsers)) continue;
              final need = minutes == null ? policy.minDuration : Duration(minutes: minutes);
              if (need < policy.minDuration || need > policy.maxDuration) continue;
              final a = room.availability;
              final free = _avoid(_freeWindows(a, from, to, need), classes, need, a.opensAt, _slice(a));
              if (free.isEmpty) continue;
              final options = await purposesOf(type.site) ?? const <UseType>[];
              final last = _lastPurpose(history, type.site, room.name, options);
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
                  if (options.isNotEmpty) 'purposes': [for (final u in options) u.name],
                  'last_purpose': ?last,
                },
                free: [for (final w in free) '${clockOf(w.$1)}-${clockOf(w.$2)}'],
                windows: free,
                people: policy.minUsers == policy.maxUsers ? '${policy.minUsers} 人' : '${policy.minUsers}-${policy.maxUsers} 人',
                address: room.address,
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
          missing.add(failureEntry('成长空间预约历史（候选未按常用排序）', error));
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
              // 成长空间按整格约：和课撞上的那一格整格不要。
              if (classes.any((c) => c.$1 < slot.to && c.$2 > slot.from)) continue;
              if (windows.isNotEmpty && windows.last.$2 == slot.from) {
                windows.last = (windows.last.$1, slot.to);
              } else {
                windows.add((slot.from, slot.to));
              }
            }
            final need = Duration(minutes: minutes ?? 0);
            final open = [for (final w in windows) if (w.$2 - w.$1 >= need) w];
            if (open.isEmpty) continue;
            candidates.add(_Candidate(
              key: 'community:${resource.id}',
              value: CommunityLink(resource.id, resource.name),
              place: resource.name,
              detail: {
                'type': '成长空间',
                if (resource.address.isNotEmpty) 'address': resource.address,
                if (resource.capacity > 0) 'capacity': '${resource.capacity} 人',
              },
              free: [for (final w in open) '${clockOf(w.$1)}-${clockOf(w.$2)}'],
              windows: open,
              people: resource.capacity > 0 ? '${resource.capacity} 人' : null,
              address: resource.address,
              start: open.first.$1,
              bookedBefore: used[resource.id] ?? 0,
            ));
          } on Object catch (error) {
            missing.add(failureEntry(resource.name, error));
          }
        }
      } on Object catch (error) {
        missing.add(failureEntry('成长空间', error));
        missingKinds.add(DataKind.communitySpaces);
      }
    }

    candidates.sort((a, b) {
      final used = b.bookedBefore.compareTo(a.bookedBefore);
      return used != 0 ? used : a.start.compareTo(b.start);
    });
    final shown = candidates.take(maxCandidates).toList();
    final extras = <String, Object>{};
    for (final c in shown.where((c) => c.value is RoomLink).take(maxExtras)) {
      try {
        extras[c.key] = _extras(await data.extraFields((c.value as RoomLink).room));
      } on Object catch (error) {
        missing.add(failureEntry('${c.place} 要另填的栏目', error));
      }
    }
    final ids = [for (final c in shown) context.refs.put('sp', c.key, c.value)];
    return ToolOutput(
      items: {
        for (final (i, c) in shown.indexed)
          ids[i]: SpaceItem(
            place: c.place,
            date: date,
            free: c.windows,
            people: c.people,
            address: c.address,
            page: c.value,
          ),
      },
      data: {
        if (ids.isNotEmpty) 'view': viewLine(ViewLayout.list, ids, title: '${dayTitle(date)} 可约'),
        'date': '${ymd(date)}（${weekdayName(date)}）',
        'window': '${clockOf(from)}-${clockOf(to)}',
        'minutes': ?minutes,
        'people': ?people,
        if (classes.isNotEmpty)
          'avoided_classes': [for (final (a, b, title) in classes) '${clockOf(a)}-${clockOf(b)} $title'],
        'candidates': [
          for (final (i, c) in shown.indexed)
            {
              'id': ids[i],
              'place': c.place,
              ...c.detail,
              'free': c.free,
              'extras': ?extras[c.key],
              if (c.bookedBefore > 0) 'history': '你约过 ${c.bookedBefore} 次',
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

  /// 候选里的 extras：没有要另填的写「无」，与没取（不带这一项）分开。
  static Object _extras(List<ExtraField> fields) => fields.isEmpty
      ? '无'
      : [
          for (final f in fields)
            {
              'name': f.label,
              'required': f.required,
              'type': switch (f.kind) {
                ExtraFieldKind.line || ExtraFieldKind.paragraph => '自由文本',
                ExtraFieldKind.unsupported => '选项类，助手填不了，要在预约页填',
              },
            },
        ];

  /// 门户日程里课表那一类的标识。
  static const _courseCategory = -2;

  static Duration _slice(DayAvailability a) => a.slice.inMinutes > 0 ? a.slice : const Duration(minutes: 30);

  /// 从几段空闲里扣掉上课的时间，留下仍有 [need] 长的。切开的地方对齐到时段格上（从
  /// [origin] 起每 [slice] 一格）：只能从整格开始、到整格结束地约。
  static List<(Duration, Duration)> _avoid(
    List<(Duration, Duration)> windows,
    List<(Duration, Duration, String)> classes,
    Duration need,
    Duration origin,
    Duration slice,
  ) {
    Duration up(Duration t) {
      final k = ((t - origin).inMinutes / slice.inMinutes).ceil();
      return origin + slice * k;
    }

    Duration down(Duration t) {
      final k = ((t - origin).inMinutes / slice.inMinutes).floor();
      return origin + slice * k;
    }

    var left = windows;
    for (final (a, b, _) in classes) {
      left = [
        for (final (s, e) in left) ...[
          if (b <= s || a >= e) (s, e) else ...[
            if (a > s) (s, down(a)),
            if (b < e) (up(b), e),
          ],
        ],
      ];
    }
    return [for (final w in left) if (w.$2 > w.$1 && w.$2 - w.$1 >= need) w];
  }

  /// 用户上次在这个站点选的用途：同一间房的最近一次优先，否则这个站点最近一次。
  /// 记录新的在前。认不出（记录里没有用途、或者用途已不在清单里）为空。
  static String? _lastPurpose(List<Reservation> history, BookingSite site, String room, List<UseType> options) {
    String? nameOf(Reservation r) => options.where((u) => u.id == r.useTypeId).firstOrNull?.name;
    final same = [for (final r in history) if (r.site == site) r];
    return same.where((r) => r.roomName == room).map(nameOf).nonNulls.firstOrNull ?? same.map(nameOf).nonNulls.firstOrNull;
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
    required this.windows,
    required this.people,
    required this.address,
    required this.start,
    required this.bookedBefore,
  });

  final String key;
  final AppLink value;
  final String place;
  final Map<String, Object?> detail;
  final List<String> free;
  final List<(Duration, Duration)> windows;
  final String? people;
  final String address;
  final Duration start;
  final int bookedBefore;
}
