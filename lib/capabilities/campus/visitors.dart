/// 替访客预约入校（人大通）：可选的校区与校门、往期访客、预约、取消。
///
/// 往期访客的手机号、证件号不交给应用：只给姓名和末四位，预约时用编号指代，由这里填上。
library;

import '../../state/campus_actions.dart';
import '../../state/visitor.dart';
import '../../systems/visitor/visitor.dart';
import '../capability.dart';
import 'common.dart';

const _identityTypes = {
  'idCard': IdentityType.idCard,
  'passport': IdentityType.passport,
  'other': IdentityType.other,
};

String _last4(String v) => v.length <= 4 ? v : v.substring(v.length - 4);

/// 往期访客的编号：由姓名和两个末四位拼成，不含完整号码。
String _pastId(PastVisitor v) => '${v.name}/${_last4(v.phone)}/${_last4(v.identityNumber)}';

List<Capability> visitorCapabilities(CampusData data) {
  Future<VisitorCampus> campus(String? id) async {
    final all = await data.get(visitorCampusesProvider.future);
    if (id == null) {
      if (all.length == 1) return all.single;
      throw invalid('缺少参数 campus');
    }
    return all.where((c) => c.id == id).firstOrNull ?? (throw invalid('没有校区 $id'));
  }

  VisitorEntry entry(Map<String, Object?> v, List<PastVisitor> past) {
    final plate = (v.maybe<String>('plate') ?? '').trim();
    final colorName = v.maybe<String>('plateColor') ?? 'blue';
    final color = PlateColor.values.where((c) => c.name == colorName).firstOrNull ??
        (throw invalid('plateColor 只能是 ${[for (final c in PlateColor.values) c.name].join('、')}'));
    final unit = (v.maybe<String>('workUnit') ?? '').trim();
    if (v.maybe<String>('past') case final id?) {
      final found = [for (final p in past) if (_pastId(p) == id) p];
      if (found.length != 1) throw invalid('往期访客里没有 $id，编号来自 visitor.past.list');
      final p = found.single;
      return VisitorEntry(
        name: p.name,
        phone: p.phone,
        identityType: p.identityType ??
            (throw CapabilityError(CapabilityError.notAvailable, '${p.name} 没有证件类型的记录，要在 RUCGo 的访客预约里选')),
        identityNumber: p.identityNumber,
        plate: plate,
        plateColor: color,
        workUnit: unit,
      );
    }
    String need(String key) {
      final t = v.need<String>(key).replaceAll(RegExp(r'\s'), '');
      return t.isEmpty ? throw invalid('访客的 $key 不能为空') : t;
    }

    final typeName = v.maybe<String>('idType') ?? 'idCard';
    return VisitorEntry(
      name: v.need<String>('name').trim().isEmpty ? throw invalid('访客的 name 不能为空') : v.need<String>('name').trim(),
      phone: need('phone'),
      identityType: _identityTypes[typeName] ?? (throw invalid('idType 只能是 ${_identityTypes.keys.join('、')}')),
      identityNumber: need('idNumber').toUpperCase(),
      plate: plate,
      plateColor: color,
      workUnit: unit,
    );
  }

  Future<VisitorRequest> request(Map<String, Object?> a) async {
    final where = await campus(a.maybe<String>('campus'));
    final rules = await data.get(campusRulesProvider(where).future);

    final days = {for (final d in textsArg(a, 'dates')) dateArg({'dates': d}, 'dates', today)}.toList()..sort();
    if (days.isEmpty) throw invalid('dates 至少给一天');
    final first = today(), last = DateTime(first.year, first.month, first.day + rules.days - 1);
    if (days.any((d) => d.isBefore(first) || d.isAfter(last))) throw invalid('只能预约今天起 ${rules.days} 天以内的日子');

    final gateIds = textsArg(a, 'gates');
    final gates = gateIds.isEmpty && rules.gates.length == 1
        ? rules.gates
        : [
            for (final id in gateIds)
              rules.gates.where((g) => g.id == id).firstOrNull ?? (throw invalid('没有校门 $id')),
          ];
    if (gates.isEmpty) throw invalid('gates 至少选一个校门');

    final purposes = [...await data.get(visitorPurposesProvider.future), otherPurpose];
    final purpose = a.need<String>('purpose');
    if (!purposes.contains(purpose)) throw invalid('purpose 只能是 ${purposes.join('、')}');
    final detail = (a.maybe<String>('purposeDetail') ?? '').trim();
    if (purpose == otherPurpose && detail.isEmpty) throw invalid('事由选「其他」时要给 purposeDetail');

    final approvers = <VisitorApprover>[];
    if (rules.needsApprover) {
      final all = await data.get(visitorApproversProvider.future);
      for (final id in textsArg(a, 'approvers')) {
        approvers.add(all.where((p) => p.id == id).firstOrNull ?? (throw invalid('没有审批人 $id')));
      }
      if (approvers.isEmpty) throw invalid('现在预约要审批，approvers 至少选一位');
    }

    final people = objectsArg(a, 'visitors');
    final past = people.any((v) => v['past'] != null) ? await data.get(pastVisitorsProvider.future) : const <PastVisitor>[];
    return VisitorRequest(
      campus: where,
      days: days,
      gates: gates,
      visitors: [for (final v in people) entry(v, past)],
      purpose: purpose,
      purposeDetail: detail,
      approvers: approvers,
    );
  }

  // 取消按提交的批次来，同一批的几天、几位一起取消。
  Future<List<VisitorBooking>> batch(Map<String, Object?> a) async {
    final id = a.need<String>('id');
    final all = await (await data.read(visitorRepositoryProvider)).bookings();
    final one = all.where((b) => b.orderId == id).firstOrNull ?? (throw invalid('没有这条访客预约'));
    if (!one.status.upcoming) throw refused('这条访客预约不能取消');
    return [for (final b in all) if (b.visitBatch == one.visitBatch && b.status.upcoming) b];
  }

  return [
    Capability(
      name: 'visitor.options.get',
      version: 1,
      consequence: Consequence.read,
      scope: 'visitor:read',
      description: '预约访客时可选的内容 {campus}（校区 id，只有一个校区时不用给）：{campuses: [{id, name}], campus, '
          'gates: [{id, name}], days, needsApprover, approvers: [{id, name}], purposes, notice}。没给 campus 又有几个校区时，'
          'campus 为 null、只有 campuses 和 purposes 有内容。days 是从今天起能约几天，notice 是学校的预约须知。',
      run: (caller, a) {
        final id = a.maybe<String>('campus');
        return school(() async {
          final all = await data.get(visitorCampusesProvider.future);
          final where = id == null && all.length != 1 ? null : await campus(id);
          final rules = where == null ? null : await data.get(campusRulesProvider(where).future);
          return {
            'campuses': [
              for (final c in all) {'id': c.id, 'name': c.name},
            ],
            'campus': where?.id,
            'gates': [
              for (final g in rules?.gates ?? const <VisitorGate>[]) {'id': g.id, 'name': g.name},
            ],
            'days': rules?.days,
            'needsApprover': rules?.needsApprover ?? false,
            'approvers': [
              if (rules?.needsApprover ?? false)
                for (final p in await data.get(visitorApproversProvider.future)) {'id': p.id, 'name': p.name},
            ],
            'purposes': [...await data.get(visitorPurposesProvider.future), otherPurpose],
            'notice': rules?.notice ?? '',
          };
        });
      },
    ),
    Capability(
      name: 'visitor.past.list',
      version: 1,
      consequence: Consequence.read,
      scope: 'visitor:read',
      description: '以前约过的访客：[{id, name, phone, idNumber}]。phone、idNumber 只有末四位；再约同一位时把 id 交给 visitor.book。',
      run: (caller, a) => school(() async => [
            for (final v in await data.get(pastVisitorsProvider.future))
              {'id': _pastId(v), 'name': v.name, 'phone': _last4(v.phone), 'idNumber': _last4(v.identityNumber)},
          ]),
    ),
    Capability(
      name: 'visitor.book',
      version: 1,
      // 要审批的日子，交出去就到了审批人那里。
      consequence: Consequence.irreversible,
      scope: 'visitor:book',
      verb: '预约',
      description: '替访客预约入校 {campus, dates, gates, visitors, purpose, purposeDetail, approvers}，用户在确认卡上点头才提交。'
          'campus、gates、approvers 是 visitor.options.get 给的 id，dates 是 YYYY-MM-DD 的数组。visitors 每项是 {past}（往期访客的 id）'
          '或 {name, phone, idNumber, idType}，idType 是 idCard（默认）、passport 或 other；都可以加 plate（车牌）、'
          'plateColor（blue、yellow、white、black、green）、workUnit。返回 {booked: [{id, name, date}], message}：'
          '部分没约上时 message 是学校给的原因，否则为 null。',
      summarize: (a) => school(() async {
        final r = await request(a);
        return [
          '预约访客入校',
          for (final v in r.visitors)
            '${v.name}，手机${tail(v.phone)}，证件${tail(v.identityNumber)}${v.plate.isEmpty ? '' : '，车牌 ${v.plate}'}',
          '日期：${r.days.map(dayText).join('、')}',
          '校门：${r.campus.name} ${[for (final g in r.gates) g.name].join('、')}',
          '事由：${r.purpose == otherPurpose ? clip(r.purposeDetail) : r.purpose}',
          if (r.approvers.isNotEmpty) '审批人：${[for (final p in r.approvers) p.name].join('、')}',
        ].join('\n');
      }),
      run: (caller, a) async {
        final r = await school(() => request(a));
        final repo = await school(() => data.read(visitorRepositoryProvider));
        final actions = await data.read(campusActionsProvider);
        final before = {for (final b in await school(repo.bookings)) b.orderId};
        final message = await data.change(() async {
          try {
            await actions.bookVisitor(r);
            return null;
          } on VisitorFailure catch (e) {
            // 有几条没约上、其余约上了：约上的照实报，原因一并带回。
            if (e.code != 'partial') rethrow;
            return e.message;
          }
        });
        final List<VisitorBooking> added;
        try {
          added = [for (final b in await school(repo.bookings)) if (!before.contains(b.orderId)) b];
        } on CapabilityError {
          // 已经提交了，只是记录没读回来：不能报成失败，免得应用再交一次。
          return {'booked': const <Object?>[], 'message': message ?? '已提交，暂时读不到预约记录'};
        }
        if (added.isEmpty && message != null) throw refused(message);
        return {
          'booked': [
            for (final b in added) {'id': b.orderId, 'name': b.name, 'date': ymd(b.start)},
          ],
          'message': message,
        };
      },
    ),
    Capability(
      name: 'visitor.cancel',
      version: 1,
      consequence: Consequence.irreversible,
      scope: 'visitor:book',
      verb: '取消预约',
      destructive: true,
      description: '取消访客预约 {id}（id 来自 visitor.bookings.list），用户在确认卡上点头才取消。同一次提交的几天、几位一起取消。',
      summarize: (a) => school(() async {
        final all = await batch(a);
        final names = {for (final b in all) b.name}.join('、');
        final days = ({for (final b in all) DateTime(b.start.year, b.start.month, b.start.day)}.toList()..sort());
        return '取消 $names 的入校预约，${days.map(dayText).join('、')}。';
      }),
      run: (caller, a) async {
        final all = await school(() => batch(a));
        final actions = await data.read(campusActionsProvider);
        await data.change(() => actions.cancelVisitor(all.first));
        return null;
      },
    ),
  ];
}
