import '../../systems/visitor/visitor.dart';
import '../actions.dart';
import '../authorization.dart';
import '../results.dart';
import '../tool.dart';
import '../views.dart';
import 'format.dart';

/// 短编号 `pv_` 指的一位往期访客。手机号、证件号只在这里，不交给模型。
class PastVisitorRef {
  const PastVisitorRef(this.visitor);

  final PastVisitor visitor;
}

/// 末尾几位，前面打码：给模型与卡片看的写法。
String _tail(String value, [int n = 4]) => value.length <= n ? value : '尾号 ${value.substring(value.length - n)}';

/// 替用户预约访客入校（人大通的「日常访客预约」）。约下的能取消，授权关按可撤销的
/// 操作处理；遇上要审批的日子，交出去就到了审批人那里，按撤不回的处理。
///
/// 访客的姓名、手机号、证件号只能来自往期访客或用户的原话：用户的原话里找不到的不收，
/// 免得替别人编出一个证件号去登记。
class VisitorBookTool extends WriteTool {
  const VisitorBookTool();

  @override
  Consequence get consequence => Consequence.reversible;

  @override
  String get name => 'visitor_book';

  @override
  String get returns =>
      '只查选项时：{campuses: string[], gates?, days?, needs_approver?, approvers?, purposes: string[], past_visitors: {id: string /* pv_ */, name, phone?, id_number?}[], booked: false, note}；预约时：{booked: boolean, booked_entries?: string[], missing?, problems?, waiting_for_user?: string, not_authorized?: string, how_to_pass?: string}';

  @override
  String get description => '替用户预约访客入校（人大通）。用户说「帮我朋友约明天进校」「给我爸妈预约周六入校」时用。'
      '不给 visitors 时只列出往期访客（编号 pv_）、可选的校区、校门、事由与是否要审批，不预约。各参数的来源：'
      'visitors（用户给）：往期访客给 {"past": "pv_…"}；新访客给 {"name", "phone", "id_number"}，可加 "id_type"（身份证、护照、其他，默认身份证）与 "plate"（车牌）。'
      '姓名、手机号、证件号只能来自用户的原话或往期访客，不能编；用户说「上次那位」时先不给 visitors 列出往期访客，再用 ask_user 让用户选。'
      'campus（可推断）：校区名，只有一个可选时不用给；'
      'dates（用户给）：来访的日子 YYYY-MM-DD，可以几天，「明天」按 <context> 换算，只能约规则里 days 天以内的；'
      'gates（可推断）：入校的校门名，只有一个时不用给，几个时用 ask_user 问；'
      'purpose（用户给）：事由，取 purposes 之一，选「其他」时 purpose_detail 写明；'
      'approvers（用户给）：结果里 needs_approver 为 true 时要给审批人姓名，用 ask_user 从 approvers 里问。'
      '缺了的会写在 missing 里。是否要用户先确认由 App 决定：booked 为 true 是已预约（卡上有「取消预约」）；有 waiting_for_user 是放到了待确认卡片上，照结果如实说。';

  @override
  Map<String, Object?> get parameters => {
        'type': 'object',
        'properties': {
          'visitors': {
            'type': 'array',
            'items': {
              'type': 'object',
              'properties': {
                'past': {'type': 'string', 'description': '往期访客的 pv_ 编号'},
                'name': {'type': 'string'},
                'phone': {'type': 'string'},
                'id_number': {'type': 'string'},
                'id_type': {'type': 'string', 'enum': ['身份证', '护照', '其他']},
                'plate': {'type': 'string', 'description': '车牌号，开车来时给'},
              },
            },
          },
          'campus': {'type': 'string', 'description': '校区名'},
          'dates': {'type': 'array', 'items': {'type': 'string'}, 'description': '来访的日子，YYYY-MM-DD'},
          'gates': {'type': 'array', 'items': {'type': 'string'}, 'description': '入校的校门名'},
          'purpose': {'type': 'string', 'description': '事由，取 purposes 之一'},
          'purpose_detail': {'type': 'string', 'description': '事由选「其他」时写明'},
          'approvers': {'type': 'array', 'items': {'type': 'string'}, 'description': '审批人姓名'},
        },
      };

  @override
  Set<String> get sites => {Sites.visitor};

  @override
  StepTopic topic(ToolArgs args, ToolContext context) => VisitorBookTopic(listing: args.raw['visitors'] == null);

  static const _idTypes = {'身份证': IdentityType.idCard, '护照': IdentityType.passport, '其他': IdentityType.other};

  @override
  Future<Prepared> prepare(ToolArgs args, ToolContext context) async {
    final data = context.data;
    final campuses = await data.visitorCampuses();
    if (campuses.isEmpty) throw const ToolUnavailable('人大通没有给出可预约的校区');
    final campusName = args.string('campus');
    final VisitorCampus? campus = campusName == null
        ? (campuses.length == 1 ? campuses.single : null)
        : campuses.where((c) => c.name.contains(campusName) || campusName.contains(c.name)).firstOrNull ??
            (throw ToolArgumentError('校区只能是：${[for (final c in campuses) c.name].join('、')}'));
    final purposes = [...await data.visitorPurposes(), otherPurpose];
    final rules = campus == null ? null : await data.visitorRules(campus);
    final approvers = rules?.needsApprover ?? false ? await data.visitorApprovers() : const <VisitorApprover>[];
    final past = await data.pastVisitors();

    // 往期访客：只给名字与末尾几位，原值留在编号表里。
    final pastList = [
      for (final v in past)
        {
          'id': context.refs.put('pv', '${v.name}|${v.phone}|${v.identityNumber}', PastVisitorRef(v)),
          'name': v.name,
          if (v.phone.isNotEmpty) 'phone': _tail(v.phone),
          if (v.identityNumber.isNotEmpty) 'id_number': _tail(v.identityNumber),
        },
    ];
    final info = <String, Object?>{
      'campuses': [for (final c in campuses) c.name],
      if (rules != null) ...{
        'gates': [for (final g in rules.gates) g.name],
        'days': '从今天起 ${rules.days} 天以内',
        'needs_approver': rules.needsApprover,
        if (rules.needsApprover) 'approvers': [for (final a in approvers) a.name],
      },
      'purposes': purposes,
      'past_visitors': pastList,
    };

    final rawVisitors = args.raw['visitors'];
    if (rawVisitors == null) {
      return NoAction(ToolOutput(data: {
        'booked': false,
        ...info,
        'note': '只列出了可选的内容，没有预约。问清访客、日子、事由后再调用。',
      }));
    }
    if (rawVisitors is! List) throw const ToolArgumentError('visitors 应是数组');

    // 用户说过的话，连起来、去掉空白：手机号、证件号要能在里面原样找到。
    final said = context.said.join('\n');
    final compact = said.replaceAll(RegExp(r'\s'), '');
    final visitors = <VisitorEntry>[];
    final described = <String>[];
    final problems = <String>[];
    for (final (i, raw) in rawVisitors.indexed) {
      if (raw is! Map) throw ToolArgumentError('visitors 第 ${i + 1} 项应是对象');
      final v = ToolArgs(Map<String, dynamic>.from(raw));
      final plate = v.string('plate') ?? '';
      if (plate.isNotEmpty && !compact.contains(plate.replaceAll(RegExp(r'\s'), ''))) {
        problems.add('第 ${i + 1} 位访客的车牌「$plate」不在用户说过的话里，不能编：请问用户。');
      }
      if (v.string('past') case final String ref) {
        final p = context.refs.get<PastVisitorRef>(ref, '往期访客').visitor;
        final type = p.identityType;
        if (type == null) {
          problems.add('往期访客 ${p.name} 的证件类型没有记录，要用户在访客页里选。');
          continue;
        }
        visitors.add(VisitorEntry(name: p.name, phone: p.phone, identityType: type, identityNumber: p.identityNumber, plate: plate));
        described.add('${p.name}（往期访客，手机${_tail(p.phone)}，证件${_tail(p.identityNumber)}${plate.isEmpty ? '' : '，车牌 $plate'}）');
        continue;
      }
      final name = v.string('name');
      final phone = v.string('phone')?.replaceAll(RegExp(r'\s|-'), '');
      final number = v.string('id_number')?.replaceAll(RegExp(r'\s'), '').toUpperCase();
      final typeName = v.string('id_type') ?? '身份证';
      final type = _idTypes[typeName] ?? (throw ToolArgumentError('id_type 只能是 ${_idTypes.keys.join('、')}'));
      final lacking = [
        if (name == null) '姓名',
        if (phone == null) '手机号',
        if (number == null) '证件号',
      ];
      if (lacking.isNotEmpty) {
        problems.add('第 ${i + 1} 位访客缺${lacking.join('、')}：只能问用户，或从往期访客里选。');
        continue;
      }
      final notSaid = [
        if (!said.contains(name!)) '姓名「$name」',
        if (!compact.contains(phone!)) '手机号',
        if (!compact.toUpperCase().contains(number!)) '证件号',
      ];
      if (notSaid.isNotEmpty) {
        problems.add('第 ${i + 1} 位访客的${notSaid.join('、')}不在用户说过的话里，不能编：请问用户，或从往期访客里选。');
        continue;
      }
      visitors.add(VisitorEntry(name: name, phone: phone, identityType: type, identityNumber: number, plate: plate));
      described.add('$name（用户给出，手机${_tail(phone)}，证件${_tail(number)}${plate.isEmpty ? '' : '，车牌 $plate'}）');
    }

    final days = [for (final d in args.strings('dates') ?? const <String>[]) ToolArgs({'d': d}).date('d')!]..sort();
    final gateNames = args.strings('gates');
    final purpose = args.string('purpose');
    final detail = args.string('purpose_detail') ?? '';
    final approverNames = args.strings('approvers') ?? const [];
    final missing = <String>[
      if (campus == null) 'campus：校区，可选 ${[for (final c in campuses) c.name].join('、')}',
      if (visitors.isEmpty && problems.isEmpty) 'visitors：访客',
      if (days.isEmpty) 'dates：来访的日子',
      if (purpose == null) 'purpose：事由，可选 ${purposes.join('、')}',
      if (purpose == otherPurpose && detail.isEmpty) 'purpose_detail：选了「其他」要写明事由',
    ];
    final List<VisitorGate> gates;
    if (rules == null) {
      gates = const [];
    } else if (gateNames == null) {
      gates = rules.gates.length == 1 ? rules.gates : const [];
      if (gates.isEmpty) missing.add('gates：入校的校门，可选 ${[for (final g in rules.gates) g.name].join('、')}');
    } else {
      gates = [
        for (final n in gateNames)
          rules.gates.where((g) => g.name == n).firstOrNull ??
              (throw ToolArgumentError('没有叫「$n」的校门，可选 ${[for (final g in rules.gates) g.name].join('、')}')),
      ];
    }
    final chosenApprovers = [
      for (final n in approverNames)
        approvers.where((a) => a.name == n).firstOrNull ??
            (throw ToolArgumentError('没有叫「$n」的审批人，可选 ${[for (final a in approvers) a.name].join('、')}')),
    ];
    if ((rules?.needsApprover ?? false) && chosenApprovers.isEmpty) {
      missing.add('approvers：这一天要审批，审批人可选 ${[for (final a in approvers) a.name].join('、')}');
    }
    if (purpose != null && !purposes.contains(purpose)) throw ToolArgumentError('事由只能是：${purposes.join('、')}');
    if (rules != null) {
      final last = context.today.add(Duration(days: rules.days - 1));
      final out = [for (final d in days) if (d.isBefore(context.today) || d.isAfter(last)) ymd(d)];
      if (out.isNotEmpty) throw ToolArgumentError('${out.join('、')} 不能约：只能约今天起 ${rules.days} 天以内');
    }
    if (missing.isNotEmpty || problems.isNotEmpty) {
      return NoAction(ToolOutput(data: {
        'booked': false,
        if (missing.isNotEmpty) 'missing': missing,
        if (problems.isNotEmpty) 'problems': problems,
        ...info,
        'note': '没有预约。补齐后再调用。',
      }));
    }

    final request = VisitorRequest(
      campus: campus!,
      days: days,
      gates: gates,
      visitors: visitors,
      purpose: purpose!,
      purposeDetail: detail,
      approvers: chosenApprovers,
    );
    final dayText = [for (final d in days) '${ymd(d)}（${weekdayName(d)}）'].join('、');
    final purposeText = purpose == otherPurpose ? '其他：$detail' : purpose;
    final lines = [
      [for (final d in days) cardDay(d)].join('、'),
      '${campus.name}${gates.isEmpty ? '' : ' · ${[for (final g in gates) g.name].join('、')}'}',
      '事由：$purposeText',
      if (chosenApprovers.isNotEmpty) '审批人：${[for (final a in chosenApprovers) a.name].join('、')}',
    ];
    final title = [for (final v in visitors) v.name].join('、');
    final describe = '为 $title 预约 $dayText 入校';
    final id = context.refs.name('vb', '$title|$dayText');

    Future<ToolOutput> book() async {
      final before = {for (final b in await data.visitorBookings()) b.orderId};
      VisitorFailure? failure;
      try {
        await data.submitVisitor(request);
      } on VisitorFailure catch (error) {
        // 有几条没约上时学校照样回成功、另附原因：约上的那部分照实报，没约上的原因一并说。
        if (error.code != 'partial') rethrow;
        failure = error;
      }
      final added = [for (final b in await data.visitorBookings()) if (!before.contains(b.orderId)) b];
      final batches = <String, VisitorBooking>{for (final b in added) b.visitBatch: b};
      final result = ActionResult(
        kind: ActionKind.visitorBook,
        title: title,
        lines: lines,
        describe: describe,
        undo: batches.isEmpty
            ? null
            : () async {
                for (final b in batches.values) {
                  await data.cancelVisitor(b);
                }
              },
      );
      final card = ActionResultCard(result);
      return ToolOutput(
        items: {id: ActionResultItem(card)},
        cards: [card],
        counts: {DataKind.visitorBookings: added.length},
        data: {
          'booked': added.isNotEmpty,
          'booked_entries': [for (final b in added) '${b.name} ${ymd(b.start)}'],
          if (failure != null) 'not_booked': failure.message,
          if (added.isEmpty) 'note': '学校说提交成功，但预约记录里没有找到新的这几条，卡上不给取消。请用户到访客页核对。',
          if (rules!.needsApprover) 'approval': '这一天要审批，审批通过后才生效。',
          'view': viewLine(ViewLayout.group, [id]),
        },
      );
    }

    return WriteStep(
      intent: '预约访客入校：${described.join('、')}；$dayText；${lines[1]}；事由：$purposeText'
          '${chosenApprovers.isEmpty ? '；约下后可以取消' : '；交给审批人 ${[for (final a in chosenApprovers) a.name].join('、')} 审批'}',
      consequence: rules!.needsApprover ? Consequence.irreversible : null,
      execute: book,
      card: (confirm) {
        final pending = PendingAction(
          kind: ActionKind.visitorBook,
          title: title,
          lines: lines,
          confirm: confirm,
          describe: describe,
          run: book,
        );
        final card = PendingActionCard(pending);
        return ToolOutput(
          items: {id: PendingActionItem(card)},
          cards: [card],
          data: {
            'booked': false,
            'waiting_for_user': '已在回复下方放好待确认卡片，用户按「预约」后才会提交。不要说已经约好。',
            'view': viewLine(ViewLayout.group, [id]),
          },
        );
      },
    );
  }
}
