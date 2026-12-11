import '../../systems/booking/booking.dart';
import '../../systems/booking/booking_site.dart';
import '../../systems/reserve/reserve.dart';
import '../places/nearby.dart';
import '../results.dart';
import '../tool.dart';
import '../views.dart';
import 'format.dart';

/// 找能预约的空间在一天或几天里的空闲时段：空间预约（图书馆、立德楼等的研讨间）与
/// 成长空间（学生社区宿舍楼里的）两套平台。只查，约由 space_book 做。
class SpaceSearchTool extends AgentTool {
  const SpaceSearchTool();

  /// 空间预约最多查几类空间。jyc 那份部署每个接口约 1.4 秒才放行一次，一类空间一天就是
  /// 一次请求，全部查一遍要一分多钟；先查约过的，其余报给模型，由它决定要不要缩小范围
  /// 再查。
  static const maxTypes = 6;

  /// 成长空间同时取几处的时段。办事大厅没有 jyc 那种限速。
  static const communityConcurrency = 4;

  /// 一次最多查几天（含首尾）。
  static const maxDays = 7;

  /// kind 里指成长空间的词。整词先匹配，免得「成长空间」去掉「成长」后剩下「空间」被当成
  /// 筛选词。
  static final _communityWord = RegExp('(成长|社区)(空间)?');

  /// 最多返回几个候选（一处空间的一天算一个）。
  static const maxCandidates = 12;

  /// 排在前面的几处研讨间等空间带上预约时要另填的栏目（extras），让 space_book 第一次
  /// 就能填上。一间房一次请求，jyc 那份部署同一接口约 1.4 秒放行一次，只能一个接一个
  /// 地取，所以只取前两处：用户多半约排在前面的。
  static const maxExtras = 2;

  static const _platforms = {'成长空间': SpacePlatform.community, '空间预约': SpacePlatform.rooms};

  @override
  String get name => 'space_search';

  @override
  String get description => '查能预约的空间在某一天或几天里的空闲时段，返回候选（编号 sp_1、sp_2……，一处空间的一天一个编号）。'
      '只查空闲，不预约。问「明天下午有没有空的研讨室」「周末晚上能约哪个成长空间」时用，要约之前也先用它。'
      '学校有两套空间平台，数据不相通：'
      '成长空间：学生社区宿舍楼里的 34 间，立德公寓 27 间、品园三楼和四楼 5 间、知行四楼 2 间。分三类：'
      '小型研讨室（名字以「研讨室」开头，8–12 人，备案制，只能提前 3 天约）；大型活动室（团体活动室、研学工坊、悦读工坊，20–30 人，审批制，可提前 14 天约）；'
      '党建活动室（10–40 人，审批制，可提前 14 天约）。一小时一格，一次最多约 2 小时，约下后都要交申请表。'
      '空间预约：图书馆、藏书馆和立德楼等教学楼里的研讨室、小组学习室、个人学习室、静音舱。30 分钟一格，只能约含今天在内的 3 天，多人间要填够同伴的学号。'
      '用户的说法可能指任一边，按上下文判断：'
      '「立德」：立德公寓属于成长空间，立德楼属于空间预约。提到社区、宿舍、社团活动、人多，多半是立德公寓；提到自习、静音舱、教学楼，多半是立德楼。'
      '「研讨室」：成长空间的研讨室在宿舍楼里，约下后要交备案表；图书馆、藏书馆的研讨室在馆内，要填够同伴学号。'
      '「成长空间」「学生社区」只指成长空间；「排练室」「镜子那间」多半是立德公寓 224、226（团体活动室，有镜墙）；「静音舱」只在空间预约。'
      '判断不了就两边都查（不给 platform），回答里写明每处属于哪个平台、在哪栋楼，不要拿一边的结果冒充另一边；也可以用 ask_user 问。'
      '每个候选写着 platform（平台）与 building（楼）；成长空间的候选还写着 category（类别）与 approval（审批制还是备案制、要交什么表）。'
      '审批制还是备案制如实告诉用户；约不约照用户的话和 <memory>，不要替用户定。'
      '参数：date 必填；until 是最后一天（含），查几天时给，与 date 最多跨 7 天；用户说「周末」时 date 给周六、until 给周日，一次查完。'
      'platform 是「成长空间」或「空间预约」，用户说清了是哪边才给，不给就两边都查。'
      'from、to 是想用的时间范围（HH:MM），用户没说就不给，查全天；'
      'minutes 是要连续用多久，用户没说就不给，按每处空间单次可约的最短时长查；'
      'people 是人数，用户没说就不给，不按人数筛，每个候选写着容纳人数；'
      'kind 是关键字，空间预约匹配场馆名与空间类别名（如「研讨」「静音」），成长空间匹配房间名、类别、校区、楼宇与地址（如「立德」「知行」「224」）。'
      '空闲时段已经避开了用户这几天的课（avoided_classes 列出避开的课）。'
      '关键字命中的与用户约过的空间排在前面，history 写着约过几次；空间预约的候选带 purposes（这处空间可选的用途）与 last_purpose（用户上次在这个站点选的用途）。'
      '排在前面的几处空间预约的候选还带 extras：预约时要另填的栏目，每栏写着名字、是否必填、类型；自由文本栏按 space_book 的说明从用户原话填，标着要在预约页填的栏目助手填不了。'
      '结果里 not_open 是还没开放预约的日子与开放日期，不是约满；note 写「都约满了」才是查过没空。'
      'not_checked 列出这次没查的空间，不代表没空，需要时用 kind 写楼名或房间号再查。'
      '用户要约时，把候选编号交给 space_book 约下；space_book 约不了的，在回答里用 <open refs="sp_…"/> 放它的预约页。';

  @override
  Map<String, Object?> get parameters => {
        'type': 'object',
        'properties': {
          'date': {'type': 'string', 'description': '哪一天（查几天时是第一天），YYYY-MM-DD'},
          'until': {'type': 'string', 'description': '查到哪一天（含），YYYY-MM-DD；只查一天不给'},
          'platform': {
            'type': 'string',
            'enum': _platforms.keys.toList(),
            'description': '只查哪个平台；不给就两边都查',
          },
          'from': {'type': 'string', 'description': '最早从几点开始，HH:MM'},
          'to': {'type': 'string', 'description': '最晚到几点结束，HH:MM'},
          'minutes': {'type': 'integer', 'description': '要连续用多少分钟；用户没说就不给'},
          'people': {'type': 'integer', 'description': '几个人用；用户没说就不给'},
          'kind': {'type': 'string', 'description': '关键字：场馆、空间类别、房间名、楼名或房间号'},
        },
        'required': ['date'],
      };

  /// 门户：避开课要取这几天的日程。
  @override
  Set<String> get sites => {Sites.booking, Sites.hall, Sites.portal};

  @override
  StepTopic topic(ToolArgs args, ToolContext context) => SpacesTopic(args.date('date'));

  /// 成长空间约下以后怎样才算数，写给模型的一句话。
  static String approvalText(ReserveApproval approval) => switch (approval) {
        ReserveApproval.approval => '审批制：约下时段后要交大型研讨室申请表，审批通过才算约成',
        ReserveApproval.filing => '备案制：约下后要交小型研讨室申请表备案，不用等审批',
        ReserveApproval.none => '约下即成',
      };

  @override
  Future<ToolOutput> run(ToolArgs args, ToolContext context) async {
    final date = args.date('date') ?? (throw const ToolArgumentError('date 必填'));
    final until = args.date('until') ?? date;
    final minutes = args.integer('minutes');
    final people = args.integer('people');
    final kind = args.string('kind');
    final platformName = args.string('platform');
    if (minutes != null && minutes <= 0) throw const ToolArgumentError('minutes 应大于 0');
    if (people != null && people <= 0) throw const ToolArgumentError('people 应大于 0');
    if (date.isBefore(context.today)) throw const ToolArgumentError('不能查已经过去的日子');
    if (until.isBefore(date)) throw const ToolArgumentError('until 不能早于 date');
    if (until.difference(date).inDays >= maxDays) throw const ToolArgumentError('一次最多查 $maxDays 天');
    final platform = platformName == null
        ? null
        : _platforms[platformName] ?? (throw ToolArgumentError('platform 只能是：${_platforms.keys.join('、')}'));

    // 「成长空间」「成长」「社区」指成长空间（它从前叫学生社区空间）：等同 platform=成长空间，
    // 去掉这些剩下的仍作关键字。
    final saysCommunity = kind != null && kind.contains(_communityWord);
    if (saysCommunity && platform == SpacePlatform.rooms) {
      throw const ToolArgumentError('kind 说的是成长空间，platform 却是空间预约，二者只能取一个');
    }
    final keyword = kind?.replaceAll(_communityWord, '').trim() ?? '';
    final wantsCommunity = platform != SpacePlatform.rooms;
    final wantsRooms = platform != SpacePlatform.community && !saysCommunity;

    final from0 = args.clock('from') ?? Duration.zero;
    final to = args.clock('to') ?? const Duration(hours: 24);
    if (to <= from0) throw const ToolArgumentError('时间范围不对：to 要晚于 from');
    // 每天要查的时间范围：今天从现在起算，已经过去的今天不查。
    final windows = <DateTime, Duration>{};
    for (final day in daysBetween(date, until)) {
      var from = from0;
      if (day == context.today) {
        final now = context.now.difference(context.today);
        if (now > from) from = now;
      }
      if (from < to) windows[day] = from;
    }
    if (windows.isEmpty) throw const ToolArgumentError('时间范围不对：今天这段时间已经过去');
    final days = windows.keys.toList();
    final multi = days.length > 1;

    final data = context.data;
    final missing = <Map<String, Object?>>[];
    final missingKinds = <DataKind>{};
    final candidates = <_Candidate>[];
    final notChecked = <String>[];
    // 还没开放的日子：日期 → 哪些空间、哪天起可约。
    final notOpen = <DateTime, Set<String>>{};
    // 查过至少一处开放着的（空间, 日子）：全没空时才能说「都约满了」。
    var checked = false;

    // 约过几次：空间预约按房间名记，成长空间按资源记。取不到历史不影响查空闲，只是不排序。
    var booked = <String, int>{};
    var history = <Reservation>[];
    if (wantsRooms) {
      try {
        history = await data.reservations();
        for (final r in history) {
          booked[r.roomName] = (booked[r.roomName] ?? 0) + 1;
        }
      } on Object catch (error) {
        missing.add(failureEntry('预约历史（候选未按常用排序，也没有上次的用途）', error));
        booked = {};
      }
    }

    // 这几天的课：空闲时段避开它们。取不到课表照样查，只是没避开，在 missing 里说明。
    final classes = <DateTime, List<(Duration, Duration, String)>>{};
    try {
      for (final day in await data.schedule(days.first, days.last)) {
        final at = dayOf(day.day);
        for (final e in day.events) {
          if (e.categoryId != _courseCategory || e.allDay) continue;
          (classes[at] ??= []).add((e.from.difference(at), e.to.difference(at), e.title));
        }
      }
    } on Object catch (error) {
      missing.add(failureEntry('课表（空闲时段没有避开课）', error));
    }
    List<(Duration, Duration, String)> classesOn(DateTime day) => classes[day] ?? const [];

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
        for (final (order, type) in matched.indexed) {
          // 只查今天不必问开放日期（今天总是开放的那几天之一）；查到以后的日子先问这类空间
          // 开放哪几天，没开放的日子不去逐天请求，写进 not_open。
          Set<DateTime>? open;
          if (days.any((d) => d != context.today)) {
            try {
              open = {for (final d in await data.openDates(type)) dayOf(d)};
            } on Object catch (error) {
              missing.add(failureEntry('${type.venue.name} · ${type.name} 的开放日期', error));
              continue;
            }
          }
          for (final day in days) {
            if (open != null && !open.contains(day)) {
              (notOpen[day] ??= {}).add(_roomsNotOpen(day, open));
              continue;
            }
            final List<Room> rooms;
            try {
              rooms = await data.rooms(type, day);
            } on Object catch (error) {
              missing.add(failureEntry('${type.venue.name} · ${type.name}${multi ? '（${_md(day)}）' : ''}', error));
              continue;
            }
            checked = true;
            final rank = keyword.isEmpty ? 0 : (type.name.contains(keyword) ? 2 : 1);
            for (final room in rooms) {
              final policy = room.policy;
              if (people != null && (people < policy.minUsers || people > policy.maxUsers)) continue;
              final need = minutes == null ? policy.minDuration : Duration(minutes: minutes);
              if (need < policy.minDuration || need > policy.maxDuration) continue;
              final a = room.availability;
              final free = _avoid(_freeWindows(a, windows[day]!, to, need), classesOn(day), need, a.opensAt, _slice(a));
              if (free.isEmpty) continue;
              final options = await purposesOf(type.site) ?? const <UseType>[];
              final last = _lastPurpose(history, type.site, room.name, options);
              final peopleText =
                  policy.minUsers == policy.maxUsers ? '${policy.minUsers} 人' : '${policy.minUsers}-${policy.maxUsers} 人';
              candidates.add(_Candidate(
                key: 'room:${type.site.system.id.name}:${room.id}:${ymd(day)}',
                space: 'room:${type.site.system.id.name}:${room.id}',
                value: RoomLink(room, day),
                place: '${type.venue.name} · ${room.name}',
                platform: SpacePlatform.rooms,
                date: day,
                detail: {
                  'platform': '空间预约',
                  'building': type.venue.name,
                  'type': type.name,
                  if (room.address.isNotEmpty) 'address': room.address,
                  'people': peopleText,
                  'duration': '${policy.minDuration.inMinutes}-${policy.maxDuration.inMinutes} 分钟',
                  if (options.isNotEmpty) 'purposes': [for (final u in options) u.name],
                  'last_purpose': ?last,
                },
                windows: free,
                people: peopleText,
                address: room.address,
                rank: rank,
                order: order,
                bookedBefore: booked[room.name] ?? 0,
              ));
            }
          }
        }
      } on Object catch (error) {
        missing.add(failureEntry('研讨间等空间', error));
        missingKinds.add(DataKind.spaces);
      }
    }

    final resources = <int, ReserveResource>{};
    if (wantsCommunity) {
      try {
        final all = await data.communityResources();
        var used = <int, int>{};
        try {
          for (final o in await data.communityOrders()) {
            used[o.resourceId] = (used[o.resourceId] ?? 0) + 1;
          }
        } on Object catch (error) {
          missing.add(failureEntry('成长空间预约历史（候选未按常用排序）', error));
          used = {};
        }
        // 关键字：命中房间名或类别的排最前，只命中校区、楼宇、地址的其次；不命中的不查。
        int rankOf(ReserveResource r) {
          if (keyword.isEmpty) return 0;
          if (r.name.contains(keyword) || (r.category?.contains(keyword) ?? false)) return 2;
          if ([r.campus, r.building, r.address].any((s) => s.contains(keyword))) return 1;
          return -1;
        }

        final matched = [
          for (final (i, r) in all.indexed)
            if (rankOf(r) >= 0) (index: i, resource: r, rank: rankOf(r)),
        ]..sort((a, b) {
            final rank = b.rank.compareTo(a.rank);
            if (rank != 0) return rank;
            final u = (used[b.resource.id] ?? 0).compareTo(used[a.resource.id] ?? 0);
            return u != 0 ? u : a.index.compareTo(b.index);
          });
        for (final m in matched) {
          resources[m.resource.id] = m.resource;
        }

        // 一处一次请求，取它可约范围里的这几天；同时取 [communityConcurrency] 处，结果按
        // 排好的先后放回，不按谁先回来。
        final fetched = List<Map<DateTime, List<ReserveSlot>>?>.filled(matched.length, null);
        final asked = <int, List<DateTime>>{};
        for (final (i, m) in matched.indexed) {
          final range = m.resource.daysAhead;
          final open = <DateTime>[];
          for (final day in days) {
            final ahead = day.difference(context.today).inDays;
            if (range != null && ahead > range.$2) {
              final opens = DateTime(day.year, day.month, day.day - range.$2);
              (notOpen[day] ??= {}).add('成长空间${m.resource.category ?? ''}：${_md(opens)}起可约');
            } else {
              open.add(day);
            }
          }
          asked[i] = open;
        }
        var next = 0;
        Future<void> worker() async {
          while (next < matched.length) {
            final i = next++;
            final open = asked[i]!;
            if (open.isEmpty) continue;
            final r = matched[i].resource;
            try {
              fetched[i] = await data.communitySlotsRange(r.id, open.first, open.last);
            } on Object catch (error) {
              missing.add(failureEntry(r.name, error));
            }
          }
        }

        await Future.wait([for (var w = 0; w < communityConcurrency; w++) worker()]);

        for (final (i, m) in matched.indexed) {
          final byDay = fetched[i];
          if (byDay == null) continue;
          final r = m.resource;
          for (final day in asked[i]!) {
            final from = windows[day]!;
            final slots = [for (final s in byDay[day] ?? const <ReserveSlot>[]) if (s.from >= from && s.to <= to) s];
            // 状态 5 是还没开放：写进 not_open，不当成没空。
            final opens = [for (final s in slots) if (s.status == 5 && s.opensOn != null) s.opensOn!];
            if (opens.isNotEmpty && !slots.any((s) => s.bookable)) {
              final first = opens.reduce((a, b) => a.isBefore(b) ? a : b);
              (notOpen[day] ??= {}).add('成长空间${r.category ?? ''}：${_md(first)}起可约');
              continue;
            }
            checked = true;
            // 一格一小时左右，连着的几格合成一段，够 [need] 长的才算。
            final spans = <(Duration, Duration)>[];
            for (final slot in slots) {
              if (!slot.bookable) continue;
              // 成长空间按整格约：和课撞上的那一格整格不要。
              if (classesOn(day).any((c) => c.$1 < slot.to && c.$2 > slot.from)) continue;
              if (spans.isNotEmpty && spans.last.$2 == slot.from) {
                spans.last = (spans.last.$1, slot.to);
              } else {
                spans.add((slot.from, slot.to));
              }
            }
            final need = Duration(minutes: minutes ?? 0);
            final free = [for (final w in spans) if (w.$2 - w.$1 >= need) w];
            if (free.isEmpty) continue;
            candidates.add(_Candidate(
              key: 'community:${r.id}:${ymd(day)}',
              space: 'community:${r.id}',
              value: CommunityLink(r.id, r.name, category: r.category),
              place: r.name,
              platform: SpacePlatform.community,
              date: day,
              detail: {
                'platform': '成长空间',
                'building': [r.campus, r.building].where((s) => s.isNotEmpty).join(' · '),
                'category': ?r.category,
                if (r.address.isNotEmpty) 'address': r.address,
                if (r.capacity > 0) 'people': '${r.capacity} 人',
              },
              windows: free,
              people: r.capacity > 0 ? '${r.capacity} 人' : null,
              address: r.address,
              rank: m.rank,
              order: i,
              bookedBefore: used[r.id] ?? 0,
              resourceId: r.id,
            ));
          }
        }
      } on Object catch (error) {
        missing.add(failureEntry('成长空间', error));
        missingKinds.add(DataKind.communitySpaces);
      }
    }

    // 每天各自排好（关键字命中 > 约过的 > 其余，再按开始时刻），再轮流从每天取，免得
    // 名额全被第一天占满；显示时按日子分组。
    // 今天的按离用户多远排在关键字之后（用户在校内才排，见 Nearby）。
    final near = days.contains(context.today) ? await Nearby.of(context) : null;
    final distance = <_Candidate, double?>{
      if (near != null)
        for (final c in candidates)
          if (c.date == context.today)
            c: near.metersTo([c.detail['building'] as String?, c.address, c.place]),
    };
    final byDay = <DateTime, List<_Candidate>>{};
    for (final c in candidates) {
      (byDay[c.date] ??= []).add(c);
    }
    for (final list in byDay.values) {
      list.sort((a, b) {
        final rank = b.rank.compareTo(a.rank);
        if (rank != 0) return rank;
        if ((distance[a], distance[b]) case (final double x, final double y) when (x - y).abs() > 30) {
          return x.compareTo(y);
        }
        final used = b.bookedBefore.compareTo(a.bookedBefore);
        if (used != 0) return used;
        final start = a.windows.first.$1.compareTo(b.windows.first.$1);
        return start != 0 ? start : a.order.compareTo(b.order);
      });
    }
    final picked = <DateTime, List<_Candidate>>{};
    for (var round = 0, taken = 0; taken < maxCandidates; round++) {
      var any = false;
      for (final day in days) {
        final list = byDay[day];
        if (list == null || round >= list.length) continue;
        any = true;
        if (taken >= maxCandidates) break;
        (picked[day] ??= []).add(list[round]);
        taken++;
      }
      if (!any) break;
    }
    final shown = [for (final day in days) ...?picked[day]];

    // 空间预约前几处要另填的栏目：一间房取一次，不按日子重复取。
    final extras = <String, Object>{};
    for (final c in shown.where((c) => c.value is RoomLink).map((c) => c.space).toSet().take(maxExtras)) {
      final link = shown.firstWhere((s) => s.space == c).value as RoomLink;
      try {
        extras[c] = _extras(await data.extraFields(link.room));
      } on Object catch (error) {
        missing.add(failureEntry('${link.room.name} 要另填的栏目', error));
      }
    }

    // 显示出来的成长空间取详情（有缓存），认出审批制还是备案制。取不到就不写，不猜。
    final approvals = <int, ReserveApproval>{};
    final details = {for (final c in shown) ?c.resourceId}.toList();
    var nextDetail = 0;
    Future<void> detailWorker() async {
      while (nextDetail < details.length) {
        final id = details[nextDetail++];
        try {
          approvals[id] = approvalOf(await data.communityDetail(id), resources[id]?.category);
        } on Object catch (error) {
          missing.add(failureEntry('${resources[id]?.name ?? id} 的预约规则（不知道是审批制还是备案制）', error));
        }
      }
    }

    await Future.wait([for (var w = 0; w < communityConcurrency; w++) detailWorker()]);

    final ids = [for (final c in shown) context.refs.put('sp', c.key, c.value)];
    final more = <DateTime, int>{
      for (final day in days)
        if ((byDay[day]?.length ?? 0) - (picked[day]?.length ?? 0) case final n when n > 0) day: n,
    };
    return ToolOutput(
      items: {
        for (final (i, c) in shown.indexed)
          ids[i]: SpaceItem(
            place: c.place,
            date: c.date,
            free: c.windows,
            platform: c.platform,
            approval: approvals[c.resourceId],
            category: switch (c.value) {
              CommunityLink(:final category) => category,
              _ => null,
            },
            people: c.people,
            address: c.address,
            page: c.value,
          ),
      },
      data: {
        if (ids.isNotEmpty)
          'view': [
            for (final day in days)
              if (picked[day] case final list?)
                viewLine(ViewLayout.list, [for (final c in list) ids[shown.indexOf(c)]], title: '${dayTitle(day)} 可约'),
          ].join('\n'),
        'date': multi ? '${_day(days.first)} 至 ${_day(days.last)}' : _day(date),
        if (platform != null || saysCommunity) 'platform': platform == SpacePlatform.rooms ? '空间预约' : '成长空间',
        'window': '${clockOf(from0)}-${clockOf(to)}',
        if (windows.length < daysBetween(date, until).length) 'skipped': '今天的这段时间已经过去，没查今天',
        'minutes': ?minutes,
        'people': ?people,
        if (classes.isNotEmpty)
          'avoided_classes': [
            for (final day in days)
              for (final (a, b, title) in classesOn(day)) '${multi ? '${_md(day)} ' : ''}${clockOf(a)}-${clockOf(b)} $title',
          ],
        if (shown.isNotEmpty)
          'candidates': [
            for (final (i, c) in shown.indexed)
              {
                'id': ids[i],
                'place': c.place,
                'date': _day(c.date),
                ...c.detail,
                if (c.resourceId case final int id)
                  if (approvals[id] case final a?) 'approval': approvalText(a),
                'free': [for (final w in c.windows) '${clockOf(w.$1)}-${clockOf(w.$2)}'],
                'extras': ?extras[c.space],
                if (c.bookedBefore > 0) 'history': '你约过 ${c.bookedBefore} 次',
                ...?near?.fields(distance[c]),
              },
          ],
        if (more.isNotEmpty)
          'more': '另有 ${more.values.fold(0, (a, b) => a + b)} 个有空的没列出'
              '（${[for (final MapEntry(:key, :value) in more.entries) '${_md(key)} $value 个'].join('、')}），可缩小范围再查',
        if (candidates.isEmpty && checked) 'note': '查过的空间这段时间都约满了',
        if (notOpen.isNotEmpty)
          'not_open': {
            for (final day in days)
              if (notOpen[day] case final reasons?) ymd(day): reasons.join('；'),
          },
        if (notChecked.isNotEmpty)
          'not_checked': {'spaces': notChecked, 'note': '这些这次没查，不代表没空。用 kind 写楼名或房间号再查。'},
        if (missing.isNotEmpty) 'missing': missing,
        if (distance.values.any((m) => m != null)) 'distance': near!.basis,
      },
      counts: {DataKind.spaces: shown.length},
      missing: missingKinds,
      location: distance.values.any((m) => m != null) ? near!.use : null,
    );
  }

  static String _day(DateTime d) => '${ymd(d)}（${weekdayName(d)}）';

  static String _md(DateTime d) => '${d.month}月${d.day}日';

  /// [day] 不在开放的日子 [open] 里时写进 not_open 的话。开放的日子是从今天起连着的
  /// 几天，晚于它们的日子往前推同样天数就是开始能约的那天。
  static String _roomsNotOpen(DateTime day, Set<DateTime> open) {
    if (open.isEmpty) return '空间预约这类空间现在没有开放预约的日子';
    final last = open.reduce((a, b) => a.isAfter(b) ? a : b);
    if (!day.isAfter(last)) return '空间预约这一天不开放预约';
    final n = open.length;
    return '空间预约只开放含今天在内的 $n 天，${_md(DateTime(day.year, day.month, day.day - n + 1))}起可约';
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
    required this.space,
    required this.value,
    required this.place,
    required this.platform,
    required this.date,
    required this.detail,
    required this.windows,
    required this.people,
    required this.address,
    required this.rank,
    required this.order,
    required this.bookedBefore,
    this.resourceId,
  });

  /// 编号表里的键：一处空间的一天。
  final String key;

  /// 这处空间，不分日子。
  final String space;
  final AppLink value;
  final String place;
  final SpacePlatform platform;
  final DateTime date;
  final Map<String, Object?> detail;
  final List<(Duration, Duration)> windows;
  final String? people;
  final String address;

  /// 关键字命中的程度：2 命中名称或类别，1 只命中场馆、楼宇或地址，0 没给关键字。
  final int rank;

  /// 同平台里排好的先后。
  final int order;
  final int bookedBefore;

  /// 成长空间的资源标识；空间预约的为空。
  final int? resourceId;
}
