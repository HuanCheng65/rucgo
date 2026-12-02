import '../../systems/booking/booking.dart';
import '../../systems/hall/hall.dart';
import '../../systems/reserve/reserve.dart';
import '../actions.dart';
import '../authorization.dart';
import '../hall_filling.dart';
import '../results.dart';
import '../assistant_data.dart';
import '../tool.dart';
import '../views.dart';
import 'format.dart';
import 'hall_fill.dart';
import 'space_search.dart';

/// 约下一处空间的一段时间。约了能撤（结果卡上给「撤销」），授权关按可撤销的操作处理：
/// 放行就直接约，否则做成待确认卡片，用户按「预约」才约。
///
/// 参数不全（缺时段、人数不够要邀请别人、空间要另填的字段）时不下单，先把缺的告诉
/// 模型，由它问用户。
class SpaceBookTool extends WriteTool {
  const SpaceBookTool();

  @override
  Consequence get consequence => Consequence.reversible;

  @override
  String get name => 'space_book';

  @override
  String get description => '替用户预约 space_search 找到的一处空间（编号 sp_）。'
      '用户要约某处、某个时段时用；只是问有没有空，用 space_search。各参数的来源：'
      'space（可推断）：space_search 给的 sp_ 编号，用户没指定哪一处时取排在前面的（用户约过的排在前面）；'
      'date（用户给）：用户说的日子，「明天」等按 <context> 换算；'
      'from（用户给）：开始时刻 HH:MM，要落在这处空间的空闲时段里；用户没说任何时间时不填；'
      'to（可推断）：结束时刻 HH:MM；用户只说了开始、没说多久时，取这处空间单次可约的最短时长；'
      'participants（用户给，或 <memory> 里记着的常一起约的人）：除本人以外的参与人学号或工号，空间要求多人时必须给够，不能编；'
      'purpose（可推断）：用途，只能取 space_search 里这处空间的 purposes 之一，按用户的原话选（说「自习」就选自习），用户没说时取 last_purpose，没有 last_purpose 就不填；'
      'extras（可推断，按用户原话）：空间要另填的栏目，按栏目名给值，space_search 的候选里列着各栏。'
      '主题、事由、活动名称这类自由文本栏，用户说过要做什么就直接用那几个字（说「面试用」就填「面试」），可以与 purpose 相同，不要为了更具体而追问；'
      '用户从头到尾没说过要做什么时才不填。手机号这类用户没说过的信息不能编，没有就不填。'
      '缺了只能由用户给的内容时不会下单，结果里的 missing 写着缺什么，用 ask_user 问用户后再调用。'
      '是否要用户先确认由 App 决定，你照用户的要求调用即可，不必先问用户是否确认：结果里 booked 为 true 是已约下（回复下方的预约卡上有「撤销」和可改的用途），'
      '有 waiting_for_user 是放到了待确认卡片上、用户按「预约」才约，照结果如实说，不要说已经约好。'
      '有的成长空间（如学生社区的研讨室）约下时段后还要交一张申请表才算约成：这时结果里 booked 为 false，held 是已占下的时段，'
      'application 是那张表（同 hall_fill 第一次调用的结果），照 hall_fill 的规则接着填，参与人姓名学号这类用户没说过的问用户，不要让用户自己去网页填。'
      '成长空间的结果带 category（类别）与 approval（审批制还是备案制）：审批制的交表后还要等审批通过才算约成，回答里要说明。';

  @override
  Map<String, Object?> get parameters => {
        'type': 'object',
        'properties': {
          'space': {'type': 'string', 'description': 'space_search 给的 sp_ 编号'},
          'date': {'type': 'string', 'description': '哪一天，YYYY-MM-DD'},
          'from': {'type': 'string', 'description': '开始时刻，HH:MM'},
          'to': {'type': 'string', 'description': '结束时刻，HH:MM'},
          'participants': {
            'type': 'array',
            'items': {'type': 'string'},
            'description': '除本人以外的参与人学号或工号',
          },
          'purpose': {'type': 'string', 'description': '用途，取 space_search 里这处空间的 purposes 之一'},
          'extras': {
            'type': 'object',
            'additionalProperties': {'type': 'string'},
            'description': '空间要另填的字段，字段名 → 值',
          },
        },
        'required': ['space', 'date'],
      };

  @override
  Set<String> get sites => {Sites.booking, Sites.hall};

  @override
  StepTopic topic(ToolArgs args, ToolContext context) {
    final ref = args.string('space');
    final link = ref == null ? null : context.refs.peek<AppLink>(ref);
    return SpaceBookTopic(switch (link) {
      RoomLink(:final room) => room.name,
      CommunityLink(:final name) => name,
      _ => null,
    });
  }

  @override
  Future<Prepared> prepare(ToolArgs args, ToolContext context) async {
    final ref = args.string('space') ?? (throw const ToolArgumentError('space 必填'));
    final date = args.date('date') ?? (throw const ToolArgumentError('date 必填'));
    final link = context.refs.get<AppLink>(ref, '空间');
    final from = args.clock('from');
    final to = args.clock('to');
    final missing = <String>[
      if (from == null) 'from：从几点开始',
      if (to == null) 'to：到几点结束',
    ];
    if (from != null && to != null && to <= from) throw const ToolArgumentError('to 要晚于 from');
    if (date.isBefore(context.today)) throw const ToolArgumentError('不能约已经过去的日子');
    return switch (link) {
      RoomLink() => _room(link, date, from, to, missing, args, context),
      CommunityLink() => _community(link, date, from, to, missing, context),
      _ => throw ToolArgumentError('$ref 不是 space_search 给的空间编号'),
    };
  }

  /// 约成以后再取一次记录，认出这一单。**此时已经约下了**：取不到记录只是认不出、
  /// 不给撤销，不能让整个调用报错，否则模型会告诉用户没约上。
  static Future<List<T>?> _afterWrite<T>(Future<List<T>> Function() read) async {
    try {
      return await read();
    } on Object {
      return null;
    }
  }

  /// 必填的自由文本栏没给时，missing 里的那一句：说清这栏填什么算数，免得模型以为
  /// 要另想一个比用途更具体的说法，回头追问用户。选项类的栏目助手填不了，整间房在
  /// 前面就挡住了，到不了这里。
  static String missingExtra(String label) =>
      'extras.$label：必填，自由文本。用户说过的话里有对应的内容就直接用原话（如事由类的栏目填用户说的用途「面试」，可以与 purpose 相同）；'
      '用户的话里没有才问用户，不能编。';

  static NoAction _missing(List<String> missing) => NoAction(ToolOutput(data: {
        'booked': false,
        'missing': missing,
        'note': '参数不全，没有下单。问清楚用户后带上这些再调用。',
      }));

  /// 这一段写成给核对模型看的一句话。
  static String _intent(String place, DateTime date, Duration from, Duration to, {int? people, List<String> participants = const [], String? purpose, Map<String, String> extras = const {}}) => [
        '预约 $place，${ymd(date)}（${weekdayName(date)}）${clockOf(from)}-${clockOf(to)}',
        if (people != null) '共 $people 人',
        participants.isEmpty ? (people == null ? null : '除本人外没有参与人') : '参与人 ${participants.join('、')}',
        if (purpose != null) '用途：$purpose',
        for (final MapEntry(:key, :value) in extras.entries) '$key：$value',
      ].whereType<String>().join('，');

  /// 待确认卡片：用户按「预约」才执行 [book]。
  static ToolOutput _pending(
    ToolContext context,
    PendingConfirm confirm, {
    required BookedSlot slot,
    required List<String> participants,
    required String? purpose,
    required Future<ToolOutput> Function() book,
  }) {
    final pending = PendingBooking(slot: slot, participants: participants, purpose: purpose, confirm: confirm, book: book);
    final card = PendingBookingCard(pending);
    final id = context.refs.name('bk', 'pending:${slot.describe}');
    return ToolOutput(
      items: {id: PendingBookingItem(card)},
      cards: [card],
      data: {
        'booked': false,
        'waiting_for_user': '已在回复下方放好待确认卡片，用户按「预约」后才会预约。不要说已经约好。',
        'place': slot.place,
        'time': '${ymd(slot.date)}（${weekdayName(slot.date)}）${clockOf(slot.from)}-${clockOf(slot.to)}',
        'view': viewLine(ViewLayout.group, [id]),
      },
    );
  }

  Future<Prepared> _room(
    RoomLink link,
    DateTime date,
    Duration? from,
    Duration? to,
    List<String> missing,
    ToolArgs args,
    ToolContext context,
  ) async {
    final data = context.data;
    if (date != link.date) {
      throw ToolArgumentError('${link.room.name} 的编号是按 ${ymd(link.date)} 查到的，要约别的日子请先用 space_search 查那一天');
    }
    // 重取这一天的占用：从查到现在，可能已经被别人约走了一段。
    final room = (await data.rooms(link.room.type, date)).where((r) => r.id == link.room.id).firstOrNull ??
        (throw ToolUnavailable('${link.room.name} 这一天已不开放预约'));
    final policy = room.policy;
    final numbers = args.strings('participants') ?? const [];
    final people = numbers.length + 1;
    if (people < policy.minUsers) {
      missing.add('participants：本空间需 ${policy.minUsers} 人及以上，还要 ${policy.minUsers - people} 位参与人的学号或工号');
    }
    if (people > policy.maxUsers) throw ToolArgumentError('本空间最多 ${policy.maxUsers} 人，给了 $people 人（含本人）');

    final form = await data.roomForm(room);
    final unsupported = [for (final f in form.extraFields) if (f.kind == ExtraFieldKind.unsupported) f.label];
    if (unsupported.isNotEmpty) {
      throw ToolUnavailable('本空间需填写附加信息（${unsupported.join('、')}），要在预约页里填。请在回答里用 <open refs="sp_…"/> 放它的预约页。');
    }
    final given = <String, String>{
      for (final e in (args.raw['extras'] as Map? ?? const {}).entries) '${e.key}'.trim(): '${e.value}'.trim(),
    };
    final extras = <String, String>{};
    for (final f in form.extraFields) {
      final value = given[f.label] ?? given[f.field];
      if (value != null && value.isNotEmpty) {
        extras[f.field] = value;
      } else if (f.required) {
        missing.add(missingExtra(f.label));
      }
    }
    if (form.useTypes.isEmpty) throw const ToolUnavailable('这个预约系统没有给出可选的用途，无法下单');
    final options = [for (final u in form.useTypes) u.name].join('、');
    final purposeName = args.string('purpose');
    final useType = purposeName == null
        ? null
        : form.useTypes.where((u) => u.name == purposeName).firstOrNull ??
            (throw ToolArgumentError('用途只能是：$options'));
    // 用途不替用户挑：学校系统要求必选，选哪个由用户的话或他上次的选择定。
    if (useType == null) missing.add('purpose：用途，可选 $options');
    if (missing.isNotEmpty) return _missing(missing);

    final length = to! - from!;
    final a = room.availability;
    if ((from - a.opensAt).inMinutes % a.slice.inMinutes != 0 || (to - a.opensAt).inMinutes % a.slice.inMinutes != 0) {
      throw ToolArgumentError('起止要对齐到 ${a.slice.inMinutes} 分钟一格，从 ${clockOf(a.opensAt)} 起算');
    }
    if (length < policy.minDuration || length > policy.maxDuration) {
      throw ToolArgumentError('本空间一次可约 ${policy.minDuration.inMinutes}-${policy.maxDuration.inMinutes} 分钟');
    }
    if (from < a.opensAt || to > a.closesAt || !a.isFree(from, to)) {
      throw ToolArgumentError('${clockOf(from)}-${clockOf(to)} 不是空着的，请先用 space_search 查空闲时段');
    }

    final participants = [for (final n in numbers) await data.bookingUser(room.site, n.trim())];
    final place = '${room.type.venue.name} · ${room.name}';
    final slot = BookedSlot(place: place, date: date, from: from, to: to, people: people);
    final given0 = [for (final f in form.extraFields) if (extras[f.field] case final String v) (f.label, v)];
    Future<ToolOutput> book() => _bookRoom(context, room, form, date, from, to, people, useType!, participants, extras);
    return WriteStep(
      intent: _intent(place, date, from, to,
          people: people,
          participants: [for (final n in numbers) n.trim()],
          purpose: useType!.name,
          extras: {for (final (label, v) in given0) label: v}),
      scope: AllowScope(
        tool: name,
        key: 'room:${room.type.venue.site.system.id.name}:${room.type.venue.id}:${room.type.id}',
        action: AllowAction.book,
        subject: room.type.name,
        place: room.type.venue.name,
      ),
      execute: book,
      card: (confirm) => _pending(
        context,
        confirm,
        slot: slot,
        participants: [for (final n in numbers) n.trim()],
        purpose: useType.name,
        book: book,
      ),
    );
  }

  /// 约下这一段（授权关放行以后，或用户在待确认卡片上按了「预约」）。
  static Future<ToolOutput> _bookRoom(
    ToolContext context,
    Room room,
    ({List<UseType> useTypes, List<ExtraField> extraFields}) form,
    DateTime date,
    Duration from,
    Duration to,
    int people,
    UseType useType,
    List<BookingUser> participants,
    Map<String, String> extras,
  ) async {
    final data = context.data;
    final before = {for (final r in await data.reservations()) r.id};
    await data.bookRoom(
      room: room,
      date: date,
      from: from,
      to: to,
      useTypeId: useType.id,
      participants: participants,
      extras: extras,
    );
    // 下单接口不回记录标识：约完再取一次记录，多出来的、时段对得上的那条就是这一单，
    // 撤销用它。不比房间名：记录里的名字与房间清单里的未必一字不差。
    final added = await _afterWrite(() async => [
          for (final r in await data.reservations())
            if (!before.contains(r.id) && r.date == date && r.from == from && r.to == to) r,
        ]);
    final slot = BookedSlot(place: '${room.type.venue.name} · ${room.name}', date: date, from: from, to: to, people: people);
    final record = added?.length == 1 ? RoomRecord(added!.single) : null;
    final booking = SpaceBooking(
      slot: slot,
      record: record,
      data: data,
      purpose: record == null
          ? null
          : PurposeChoice(
              options: form.useTypes,
              current: useType,
              rebook: (purpose) => _rebook(data, room, date, from, to, purpose, participants, extras),
            ),
    );
    final id = record == null
        ? context.refs.name('bk', 'booked:${slot.describe}')
        : context.refs.put('bk', 'room:${record.reservation.site.system.id.name}:${record.reservation.id}', record);
    // 同一时段还能换去的几处：只在认出了这一单（能撤）时算。
    final swaps = record == null
        ? const <(String, SpaceItem)>[]
        : await _swapTargets(context, room, date, from, to, people, useType, participants, booking);
    return ToolOutput(
      items: {id: BookedItem(booking), for (final (sp, item) in swaps) sp: item},
      data: {
        'booked': true,
        'id': id,
        'place': slot.place,
        'time': '${ymd(date)}（${weekdayName(date)}）${clockOf(from)}-${clockOf(to)}',
        'people': '$people 人',
        'purpose': useType.name,
        if (swaps.isNotEmpty)
          'same_time_elsewhere': {
            'note': '这些地方同一时段也空着、能直接换过去，卡片上给「换成这间」',
            'items': [for (final (sp, item) in swaps) {'id': sp, 'place': item.place}],
          },
        'view': [
          viewLine(ViewLayout.group, [id]),
          if (swaps.isNotEmpty) viewLine(ViewLayout.list, [for (final (sp, _) in swaps) sp], title: '同一时段还能约'),
        ].join('\n'),
        'follow_up': '换一个',
        if (booking.record == null) 'note': '已约成，但没在预约记录里认出这一条，卡片上不给撤销。用户要撤销请到「我的预约」里取消。',
      },
      cards: [SpaceBookedCard(booking)],
    );
  }

  /// 最多给几处能换去的：每处要先取一次它的预约表单（用途与另填栏目），jyc 那份部署
  /// 同一接口约 1.4 秒放行一次。
  static const maxSwaps = 3;

  /// 本次对话里 space_search 查到的、同一天的其他房间里，这一段也能约下的几处：按查到
  /// 时的占用这一段空着、对得上时段格、人数与时长合规定、有同名的用途、不用另填栏目。
  /// 取表单失败的那处跳过（不给换），不影响已约成的这一单。
  static Future<List<(String, SpaceItem)>> _swapTargets(
    ToolContext context,
    Room booked,
    DateTime date,
    Duration from,
    Duration to,
    int people,
    UseType useType,
    List<BookingUser> participants,
    SpaceBooking booking,
  ) async {
    final data = context.data;
    final out = <(String, SpaceItem)>[];
    for (final (sp, link) in context.refs.all<RoomLink>()) {
      if (out.length >= maxSwaps) break;
      final room = link.room;
      // 参与人是按原来那处的站点认的，只在同一站点里换。
      if (link.date != date || room.type.site != booked.type.site || room.id == booked.id) continue;
      final a = room.availability;
      final p = room.policy;
      final slice = a.slice.inMinutes > 0 ? a.slice.inMinutes : 30;
      if (from < a.opensAt || to > a.closesAt || !a.isFree(from, to)) continue;
      if ((from - a.opensAt).inMinutes % slice != 0 || (to - a.opensAt).inMinutes % slice != 0) continue;
      if (people < p.minUsers || people > p.maxUsers || to - from < p.minDuration || to - from > p.maxDuration) continue;
      final ({List<UseType> useTypes, List<ExtraField> extraFields}) form;
      try {
        form = await data.roomForm(room);
      } on Object {
        continue;
      }
      if (form.extraFields.any((f) => f.required || f.kind == ExtraFieldKind.unsupported)) continue;
      final use = form.useTypes.where((u) => u.name == useType.name).firstOrNull;
      if (use == null) continue;
      final place = '${room.type.venue.name} · ${room.name}';
      out.add((
        sp,
        SpaceItem(
          place: place,
          date: date,
          free: [(from, to)],
          platform: SpacePlatform.rooms,
          people: p.minUsers == p.maxUsers ? '${p.minUsers} 人' : '${p.minUsers}-${p.maxUsers} 人',
          address: room.address,
          page: RoomLink(room, date),
          swapFrom: booking,
          swap: SwapTarget(
            place: place,
            book: () => _rebook(data, room, date, from, to, use, participants, const {}),
            stillFree: () async => (await data.rooms(room.type, date))
                .any((r) => r.id == room.id && r.availability.isFree(from, to)),
            purpose: PurposeChoice(
              options: form.useTypes,
              current: use,
              rebook: (u) => _rebook(data, room, date, from, to, u, participants, const {}),
            ),
          ),
        ),
      ));
    }
    return out;
  }

  /// 按新的用途重约同一段：学校系统改不了已有预约的用途，只能撤销后重约（撤销由
  /// [SpaceBooking.changePurpose] 先做）。返回新的那条记录；约成了却认不出时为空。
  static Future<BookingRecord?> _rebook(
    AssistantData data,
    Room room,
    DateTime date,
    Duration from,
    Duration to,
    UseType useType,
    List<BookingUser> participants,
    Map<String, String> extras,
  ) async {
    final before = {for (final r in await data.reservations()) r.id};
    await data.bookRoom(
      room: room,
      date: date,
      from: from,
      to: to,
      useTypeId: useType.id,
      participants: participants,
      extras: extras,
    );
    final added = await _afterWrite(() async => [
          for (final r in await data.reservations())
            if (!before.contains(r.id) && r.date == date && r.from == from && r.to == to) r,
        ]);
    return added?.length == 1 ? RoomRecord(added!.single) : null;
  }

  Future<Prepared> _community(
    CommunityLink link,
    DateTime date,
    Duration? from,
    Duration? to,
    List<String> missing,
    ToolContext context,
  ) async {
    final data = context.data;
    final detail = await data.communityDetail(link.resourceId);
    if (detail.webOnlyReasons.isNotEmpty) {
      throw ToolUnavailable('${link.name} 预约时要另填${detail.webOnlyReasons.join('、')}，'
          '助手约不了。请在回答里用 <open refs="sp_…"/> 放它的预约页。');
    }
    if (missing.isNotEmpty) return _missing(missing);
    // 约好后还要填申请表的（研讨室那几张「一站式学生社区空间预约申请表」）：先看表助手
    // 填不填得了，填不了就不去占时段；填得了的，约下以后接着代填，见 [_application]。
    final application = switch (detail.relatedMatterId) {
      final int id => HallFormMatter(
        id: id,
        name: detail.relatedMatterName ?? '${link.name}预约申请表',
        departments: const [],
        views: 0,
        guide: '',
        pcOnly: false,
      ),
      null => null,
    };
    if (application != null) {
      try {
        await HallFilling.precheck(application, data);
      } on ToolUnavailable catch (e) {
        throw ToolUnavailable(
          '${link.name} 约好后要填「${application.name}」，${e.message.replaceAll(RegExp(r'请在回答里用 <open[^。]*。'), '')}'
          '请在回答里用 <open refs="sp_…"/> 放它的预约页，由用户去约。',
        );
      }
    }
    final slots = await data.communitySlots(link.resourceId, date);
    final picked = [for (final s in slots) if (s.from >= from! && s.to <= to!) s]..sort((a, b) => a.from.compareTo(b.from));
    final covered = picked.isNotEmpty &&
        picked.first.from == from &&
        picked.last.to == to &&
        [for (var i = 1; i < picked.length; i++) picked[i - 1].to == picked[i].from].every((ok) => ok);
    if (!covered) {
      throw ToolArgumentError('${link.name} 按整段时段约，${clockOf(from!)}-${clockOf(to!)} 对不上这一天的时段：'
          '${[for (final s in slots) s.label].join('、')}');
    }
    final closed = [for (final s in picked) if (!s.bookable) s.label];
    if (closed.isNotEmpty) throw ToolArgumentError('${closed.join('、')} 不能约，请先用 space_search 查空闲时段');
    if (detail.slotLimit case final int limit when picked.length > limit) {
      throw ToolArgumentError('${link.name} 一次最多约 $limit 个时段');
    }

    final slot = BookedSlot(place: link.name, date: date, from: from!, to: to!);
    final rule = {'category': ?link.category, 'approval': SpaceSearchTool.approvalText(approvalOf(detail, link.category))};
    Future<ToolOutput> book() => _bookCommunity(context, link, date, from, to, picked, application, rule);
    return WriteStep(
      intent: [
        _intent(link.name, date, from, to),
        if (application != null) '约下后还要填写并提交「${application.name}」才算约成（填写与提交另行核对）',
      ].join('；'),
      scope: AllowScope(tool: name, key: 'community:${link.resourceId}', action: AllowAction.book, subject: link.name),
      execute: book,
      card: (confirm) => _pending(context, confirm, slot: slot, participants: const [], purpose: null, book: book),
    );
  }

  /// 约下成长空间的这几个时段（授权关放行以后，或用户在待确认卡片上按了「预约」）。
  Future<ToolOutput> _bookCommunity(
    ToolContext context,
    CommunityLink link,
    DateTime date,
    Duration from,
    Duration to,
    List<ReserveSlot> picked,
    HallFormMatter? application,
    Map<String, Object?> rule,
  ) async {
    final data = context.data;
    final before = {for (final o in await data.communityOrders()) o.id};
    final booked = await data.bookCommunity(link.resourceId, picked);
    switch (booked) {
      case ReservePendingApplication():
        throw const ToolUnavailable('学校系统里有一条约了还没交申请表的成长空间预约，要先交上或取消才能再约。'
            '可以用 booking_cancel（不给 booking）列出能取消的预约，问用户要不要取消那条；用户想自己去填就用 <open refs="sp_…"/> 放预约页。');
      case ReserveNeedsApplication(:final appointmentId):
        return _application(link, date, from, to, before, appointmentId, application, rule, context);
      case ReserveDone():
        break;
    }
    final added = await _afterWrite(() async => [
          for (final o in await data.communityOrders())
            if (!before.contains(o.id) && o.resourceId == link.resourceId) o,
        ]);
    final slot = BookedSlot(place: link.name, date: date, from: from, to: to);
    final booking = SpaceBooking(
      slot: slot,
      record: added?.length == 1 ? CommunityRecord(added!.single) : null,
      data: data,
    );
    final record = booking.record;
    final id = record is CommunityRecord
        ? context.refs.put('bk', 'community:${record.order.id}', record)
        : context.refs.name('bk', 'booked:${slot.describe}');
    return ToolOutput(
      items: {id: BookedItem(booking)},
      data: {
        'booked': true,
        'id': id,
        'view': viewLine(ViewLayout.group, [id]),
        'place': link.name,
        'time': '${ymd(date)}（${weekdayName(date)}）${clockOf(from)}-${clockOf(to)}',
        ...rule,
        if (booking.record == null) 'note': '已约成，但没在预约记录里认出这一条，卡片上不给撤销。用户要撤销请到成长空间的预约记录里取消。',
      },
      cards: [SpaceBookedCard(booking)],
    );
  }

  /// 时段已占下、还要交一张申请表才算约成：带上预约号起一份申请，结果照 hall_fill
  /// 第一次调用那样给出整张表，由模型按用户的话接着填（参与人这类用户没说过的问用户），
  /// 用户在申请卡上按「提交申请」才交。
  ///
  /// 起不来（表上有填不了的必填栏等）就把刚占下的时段取消掉：这一段是这次调用自己
  /// 占的，用户还没见过，留着只会挡住他在预约页重新约。
  Future<ToolOutput> _application(
    CommunityLink link,
    DateTime date,
    Duration from,
    Duration to,
    Set<int> before,
    int appointmentId,
    HallFormMatter? matter,
    Map<String, Object?> rule,
    ToolContext context,
  ) async {
    final data = context.data;
    final added = await _afterWrite(
      () async => [
        for (final o in await data.communityOrders())
          if (!before.contains(o.id) && o.resourceId == link.resourceId) o,
      ],
    );
    final order = added?.where((o) => o.id == appointmentId).firstOrNull ?? (added?.length == 1 ? added!.single : null);
    final time = '${ymd(date)}（${weekdayName(date)}）${clockOf(from)}-${clockOf(to)}';
    Future<Never> giveUp(String why) async {
      var released = false;
      if (order != null) {
        try {
          await data.cancelCommunity(order);
          released = true;
        } on Object {
          released = false;
        }
      }
      throw ToolUnavailable(
        '${link.name} 约好后要填的申请表助手填不了（$why）。'
        '${released ? '刚才占下的时段已经取消。' : '刚才已占下 $time，但没能自动取消，请用户在预约记录里交上申请表或取消。'}'
        '请在回答里用 <open refs="sp_…"/> 放它的预约页，由用户去约。',
      );
    }

    if (matter == null) return giveUp('学校系统要求填表，却没说是哪张表');
    final HallFilling filling;
    try {
      filling = await HallFilling.start(matter, data, reserveId: appointmentId, auth: context.auth, history: context.history);
    } on ToolUnavailable catch (e) {
      return giveUp(e.message.replaceAll(RegExp(r'请在回答里用 <open[^。]*。'), '').trim());
    }
    // 同一个表此前没交的那份（上一次占的时段）不再接着填：申请要跟这一次的预约号走。
    context.fillings.open(matter.id)?.stale = true;
    context.fillings.add(filling);
    final matterRef = context.refs.put('m', 'false:${matter.id}', matter);
    final bookingRef = order == null ? null : context.refs.put('bk', 'community:${order.id}', CommunityRecord(order));
    final form = await const HallFillTool().run(ToolArgs({'matter': matterRef}), context);
    return ToolOutput(
      data: {
        'booked': false,
        'held': {
          'place': link.name,
          'time': time,
          ...rule,
          'booking': ?bookingRef,
          'note': '时段已占下，但「${matter.name}」交上之后才算约成。',
        },
        'application': {
          ...(form.data as Map<String, Object?>),
          // hall_fill 的结果里 matter 是表名；这里换成编号，之后 hall_fill 按它接着填。
          'matter': matterRef,
          'name': matter.name,
        },
        'next':
            '申请表已带着这次预约打开，就是下面的 application（事项 $matterRef）。'
            '照 hall_fill 的规则接着填：用户说过的直接填，参与人姓名学号、电话这类用户没说过的问用户，不能编；'
            '问到后用 hall_fill（matter 为 $matterRef）填上。都填好后，用户在申请卡上按「提交申请」才算约成，不要说已经约好。'
            '${bookingRef == null ? '' : '用户不约了，用 booking_cancel 取消 $bookingRef 放出时段。'}',
      },
      cards: form.cards,
      items: form.items,
    );
  }
}
