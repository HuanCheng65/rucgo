/// 校园生活里的只读能力：我的预约、场馆和食堂人流、活动、办事大厅、报修、访客、通知公告。
library;

import 'package:html/parser.dart' as html;

import '../../state/activities.dart';
import '../../state/booking.dart';
import '../../state/canteen.dart';
import '../../state/dependencies.dart';
import '../../state/hall.dart';
import '../../state/portal.dart';
import '../../state/repair.dart';
import '../../state/sports.dart';
import '../../state/visitor.dart';
import '../../systems/canteen/canteen.dart' show Campus;
import '../../systems/portal/notice.dart' show NoticeQuery;
import '../capability.dart';
import 'common.dart';

/// 搜索、列表一次最多给几条。
const _maxRows = 50;

int _limit(Map<String, Object?> a, {int fallback = 20}) {
  final raw = a['limit'];
  if (raw == null) return fallback;
  if (raw is! num || raw < 1) throw const CapabilityError(CapabilityError.invalid, 'limit 要是正整数');
  return raw.toInt().clamp(1, _maxRows);
}

String _keyword(Map<String, Object?> a, {bool required = false}) {
  final raw = a['keyword'];
  if (raw == null && !required) return '';
  if (raw is! String || (required && raw.trim().isEmpty)) {
    throw const CapabilityError(CapabilityError.invalid, 'keyword 要是非空文字');
  }
  return raw.trim();
}

List<Capability> lifeCapabilities(CampusData data) => [
      Capability(
        name: 'space.bookings.list',
        version: 1,
        consequence: Consequence.read,
        scope: 'spaces:read',
        description: '我在图书馆、教室等预约平台的预约：[{id, room, date, from, to, active, status, sign}]。'
            'from、to 是 HH:mm；status、sign 是学校给的状态原文。成长空间的预约见 spaces.mine。',
        run: (caller, a) => school(() async => [
              for (final r in await data.get(myReservationsProvider.future))
                {
                  'id': r.id,
                  'room': r.roomName,
                  'date': ymd(r.date),
                  'from': hm(r.from),
                  'to': hm(r.to),
                  'active': r.active,
                  'status': r.statusText,
                  'sign': r.signText,
                },
            ]),
      ),
      Capability(
        name: 'sports.crowd.get',
        version: 1,
        consequence: Consequence.read,
        scope: 'crowd:read',
        description: '体育场馆此刻的人数：[{site, venue, inside, today}]。inside 是场内人数，today 是今天累计进场，'
            '学校没给的为 null。',
        run: (caller, a) => school(() async => [
              for (final s in await data.get(venueTrafficProvider.future))
                {'site': s.site.name, 'venue': s.site.venue, 'inside': s.inside, 'today': s.today},
            ]),
      ),
      Capability(
        name: 'canteen.crowd.get',
        version: 1,
        consequence: Consequence.read,
        scope: 'crowd:read',
        description: '食堂此刻的人数（campus: zhongguancun 或 tongzhou，默认 zhongguancun）：'
            '{updatedAt, places: [{name, current, peak, crowding}]}。crowding 是 relaxed、moderate、crowded 或 packed。',
        run: (caller, a) {
          final campus = switch (a['campus']) {
            null || 'zhongguancun' => Campus.zhongguancun,
            'tongzhou' => Campus.tongzhou,
            _ => throw const CapabilityError(CapabilityError.invalid, 'campus 要是 zhongguancun 或 tongzhou'),
          };
          return school(() async {
            final board = await data.get(canteenCampusProvider(campus).future);
            return {
              'updatedAt': local(board.updatedAt),
              'places': [
                for (final p in board.places)
                  {'name': p.name, 'current': p.current, 'peak': p.peak, 'crowding': p.crowding.name},
              ],
            };
          });
        },
      ),
      Capability(
        name: 'activities.list',
        version: 1,
        consequence: Consequence.read,
        scope: 'activities:read',
        description: '近期可报名的校园活动：[{id, name, begin, end, location, campus, awardsPoints, progress, '
            'registration, capacity, registered}]。progress、registration 是学校给的状态原文。',
        run: (caller, a) => school(() async => [
              for (final x in await data.get(upcomingActivitiesProvider.future))
                {
                  'id': x.id,
                  'name': x.name,
                  'begin': local(x.begin),
                  'end': local(x.end),
                  'location': x.location,
                  'campus': x.campus,
                  'awardsPoints': x.awardsPoints,
                  'progress': x.progress,
                  'registration': x.registration,
                  'capacity': x.capacity,
                  'registered': x.registered,
                },
            ]),
      ),
      Capability(
        name: 'activities.joined',
        version: 1,
        consequence: Consequence.read,
        scope: 'activities:read',
        description: '我参加过的活动，从晚到早：[{id, name, begin, end, location}]。limit 默认 20，最多 50。',
        run: (caller, a) {
          final limit = _limit(a);
          return school(() async => [
                for (final x in (await data.get(joinedActivitiesProvider.future)).take(limit))
                  {'id': x.id, 'name': x.name, 'begin': local(x.begin), 'end': local(x.end), 'location': x.location},
              ]);
        },
      ),
      Capability(
        name: 'hall.matters.search',
        version: 1,
        consequence: Consequence.read,
        scope: 'hall:read',
        description: '在办事大厅里按名字找能办的事项（keyword 必填）：[{id, name, departments, online}]，'
            '访问量高的在前。online 为 false 的只能线下或扫码办理。',
        run: (caller, a) {
          final keyword = _keyword(a, required: true);
          final limit = _limit(a);
          return school(() async => [
                for (final m in (await data.get(hallMattersProvider.future))
                    .where((m) => m.name.contains(keyword))
                    .take(limit))
                  {'id': m.id, 'name': m.name, 'departments': m.departments, 'online': m.entry != null},
              ]);
        },
      ),
      Capability(
        name: 'hall.applications.list',
        version: 1,
        consequence: Consequence.read,
        scope: 'hall:read',
        description: '我在办事大厅提交过的申请：[{id, name, ongoing, status, node, created, finished, revocable}]。'
            'status 是学校给的状态原文，node 是当前所在环节，revocable 是还能不能撤回（hall.applications.revoke）。',
        run: (caller, a) => school(() async => [
              for (final x in await data.get(hallApplicationsProvider.future))
                {
                  'id': x.instId,
                  'name': x.name,
                  'ongoing': x.ongoing,
                  'status': x.statusText,
                  'node': x.node,
                  'created': local(x.created),
                  'finished': switch (x.finished) { final d? => local(d), null => null },
                  'revocable': x.revocable,
                },
            ]),
      ),
      Capability(
        name: 'repair.tickets.list',
        version: 1,
        consequence: Consequence.read,
        scope: 'repair:read',
        description: '我提交过的报修：[{id, kind, formNo, state, created}]。kind 是 network、card 或 billing；'
            'state 是 processing、done、returned 或 canceled。',
        run: (caller, a) => school(() async => [
              for (final t in await data.get(repairTicketsProvider.future))
                {
                  'id': t.processId,
                  'kind': t.kind.name,
                  'formNo': t.formNo,
                  'state': t.state.name,
                  'created': local(t.created),
                },
            ]),
      ),
      Capability(
        name: 'visitor.bookings.list',
        version: 1,
        consequence: Consequence.read,
        scope: 'visitor:read',
        description: '我替访客登记过的入校预约：[{id, name, purpose, start, end, status, campus, gates}]。'
            '不含访客电话。status 是 pending、valid、arrived、expired 等。',
        run: (caller, a) => school(() async => [
              for (final v in await data.get(visitorBookingsProvider.future))
                {
                  'id': v.orderId,
                  'name': v.name,
                  'purpose': v.purpose,
                  'start': local(v.start),
                  'end': local(v.end),
                  'status': v.status.name,
                  'campus': v.campus,
                  'gates': v.gates,
                },
            ]),
      ),
      Capability(
        name: 'notices.search',
        version: 1,
        consequence: Consequence.read,
        scope: 'notices:read',
        description: '门户里的通知公告，新的在前（keyword 可选，limit 默认 20、最多 50）：'
            '[{id, title, org, publishedAt, pinned, read}]。全文用 notices.get。',
        run: (caller, a) {
          final keyword = _keyword(a);
          final limit = _limit(a);
          return school(() async {
            final repo = await data.read(portalRepositoryProvider);
            final page = await repo.notices(rows: limit, query: NoticeQuery(keyword: keyword));
            return [
              for (final n in page.items)
                {
                  'id': n.id,
                  'title': n.title,
                  'org': n.org,
                  'publishedAt': local(n.publishedAt),
                  'pinned': n.pinned,
                  'read': n.read,
                },
            ];
          });
        },
      ),
      Capability(
        name: 'notices.get',
        version: 1,
        consequence: Consequence.read,
        scope: 'notices:read',
        description: '一条通知的全文（id 来自 notices.search）：{id, title, org, publishedAt, text, attachments: [{name, url}]}。'
            'text 是去掉排版的正文。',
        run: (caller, a) {
          final id = a['id'];
          if (id is! num) throw const CapabilityError(CapabilityError.invalid, 'id 要是数字');
          return school(() async {
            final d = await data.get(noticeDetailProvider(id.toInt()).future);
            return {
              'id': d.id,
              'title': d.title,
              'org': d.org,
              'publishedAt': local(d.publishedAt),
              'text': (html.parse(d.contentHtml).body?.text ?? '').replaceAll(RegExp(r'\n\s*\n+'), '\n\n').trim(),
              'attachments': [
                for (final f in d.attachments) {'name': f.name, 'url': '${f.url}'},
              ],
            };
          });
        },
      ),
    ];
