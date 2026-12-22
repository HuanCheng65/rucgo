/// 活动报名与取消。能不能报、按钮叫什么都以学校此刻给的为准。
library;

import '../../state/activities.dart';
import '../../state/dependencies.dart';
import '../../systems/activities/activity.dart';
import '../capability.dart';
import 'common.dart';

List<Capability> activityRegistrationCapabilities(CampusData data) {
  int idOf(Map<String, Object?> a) => a.need<num>('id').toInt();

  Future<RegistrationState> state(int id) async => (await data.read(activitiesRepositoryProvider)).registration(id);

  String noteOf(RegistrationState s) => s.note.replaceAll(RegExp(r'<[^>]*>'), '').trim();

  String when(ActivityDetail d) =>
      '${dayText(d.begin)} ${two(d.begin.hour)}:${two(d.begin.minute)}${d.location.isEmpty ? '' : '，${d.location}'}';

  Future<(ActivityDetail, RegistrationState, String phone)> joining(int id) async {
    final repo = await data.read(activitiesRepositoryProvider);
    final detail = await repo.detail(id);
    final s = await repo.registration(id);
    final note = noteOf(s);
    switch (s.action) {
      case RegistrationAction.register:
        break;
      case RegistrationAction.cancel:
        throw refused('已报名这个活动');
      case RegistrationAction.none:
        throw refused([s.label, note].where((t) => t.isNotEmpty).join('，'));
      case RegistrationAction.upload || RegistrationAction.evaluate || RegistrationAction.team:
        throw CapabilityError(CapabilityError.notAvailable, '「${s.label}」要在 RUCGo 的活动页里办');
    }
    if (detail.teamOnly) throw const CapabilityError(CapabilityError.notAvailable, '这个活动只能团队报名');
    final phone = await repo.contactPhone() ??
        (throw const CapabilityError(CapabilityError.notAvailable, '学务中心没有登记联系手机号，要先在网页上填写'));
    return (detail, s, phone);
  }

  Future<(ActivityDetail, int registration)> leaving(int id) async {
    final s = await state(id);
    final registration = s.registrationId;
    if (s.action != RegistrationAction.cancel || registration == null) throw refused('这个活动现在不能取消报名');
    return (await (await data.read(activitiesRepositoryProvider)).detail(id), registration);
  }

  return [
    Capability(
      name: 'activities.registration.get',
      version: 1,
      consequence: Consequence.read,
      scope: 'activities:read',
      description: '一个活动 {id} 现在能不能报名：{canRegister, canCancel, label, note}。label 是学校按钮上的字（「报名」'
          '「名额已满」），note 是学校的说明；canCancel 为 true 是已报名、还能取消。要传材料、团队报名的两个都是 false。',
      run: (caller, a) {
        final id = idOf(a);
        return school(() async {
          final s = await state(id);
          return {
            'canRegister': s.action == RegistrationAction.register,
            'canCancel': s.action == RegistrationAction.cancel && s.registrationId != null,
            'label': s.label,
            'note': noteOf(s),
          };
        });
      },
    ),
    Capability(
      name: 'activities.register',
      version: 1,
      consequence: Consequence.reversible,
      scope: 'activities:join',
      verb: '报名',
      description: '报名一个活动 {id}，用户在确认卡上点头才报。用学务中心登记的手机号。返回 {message}，是学校的答复。'
          '名额已满等报 school_error，只能团队报名、没登记手机号等报 not_available。',
      summarize: (a) {
        final id = idOf(a);
        return school(() async {
          final (d, s, phone) = await joining(id);
          // 「候补报名」不是「报名」：照学校给的说法写。
          return '${s.label}「${d.name}」\n${when(d)}\n联系手机：${tail(phone)}';
        });
      },
      run: (caller, a) async {
        final id = idOf(a);
        await school(() => joining(id));
        final repo = await school(() => data.read(activitiesRepositoryProvider));
        final message = await data.change(
          () => repo.register(id),
          stale: [activityRegistrationProvider(id), joinedActivitiesProvider, upcomingActivitiesProvider],
        );
        return {'message': message.trim()};
      },
    ),
    Capability(
      name: 'activities.cancel',
      version: 1,
      consequence: Consequence.irreversible,
      scope: 'activities:join',
      verb: '取消报名',
      destructive: true,
      description: '取消一个活动 {id} 的报名，用户在确认卡上点头才取消。返回 {message}，是学校的答复。',
      summarize: (a) {
        final id = idOf(a);
        return school(() async {
          final (d, _) = await leaving(id);
          return '取消「${d.name}」的报名，${when(d)}。取消后名额释放。';
        });
      },
      run: (caller, a) async {
        final id = idOf(a);
        final (_, registration) = await school(() => leaving(id));
        final repo = await school(() => data.read(activitiesRepositoryProvider));
        final message = await data.change(
          () => repo.cancel(registration),
          stale: [activityRegistrationProvider(id), joinedActivitiesProvider, upcomingActivitiesProvider],
        );
        return {'message': message.trim()};
      },
    ),
  ];
}
