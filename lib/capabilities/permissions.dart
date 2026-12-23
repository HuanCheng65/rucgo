/// 迷你应用的权限：有哪几项、每个能力归哪一项、应用在 app.json 里怎么声明。
///
/// 用户对每个应用、每一项选的是什么，存在 miniapp/permissions.dart；这里只有规则，和界面、存储无关。
/// 公开信息（通知、空教室、人流、地点）、自己的存储与磁贴不归任何一项；办理类每次由用户确认，也不在这里。
library;

import 'capability.dart';

/// app.json 的 `api`。没写的算 1（0.2.0 做出来的都是），带授权的是 2。
///
/// 只在会让旧应用出错的行为变化时加一，新增函数不加。加的时候要写清旧应用照什么行为走，并在
/// miniapp/builder/tools.dart 的 appJsonProblems 里告诉写应用的模型从旧到新要改什么。
const miniAppApi = 2;

enum AppPermission {
  sms('sms'),
  mail('mail'),
  mailManage('mailManage'),
  schedule('schedule'),
  todos('todos'),
  grades('grades'),
  card('card'),
  payments('payments'),
  records('records'),
  location('location', background: false),
  conversations('conversations'),
  me('me', levels: false),
  apps('apps'),
  school('school'),
  notify('notify', levels: false),
  ai('ai', levels: false);

  const AppPermission(this.id, {this.levels = true, this.background = true});

  /// app.json 的 permissions 与 SDK 的 permission() 里的名字。
  final String id;

  /// 分始终、使用时、每次询问；不分的只有允许与不允许。
  final bool levels;

  /// 应用不在界面上时能不能用。不能的没有「始终允许」。
  final bool background;

  /// 能做的事，其余是能读的个人数据。
  bool get action => this == school || this == notify || this == ai;

  static AppPermission? byId(String id) => values.where((p) => p.id == id).firstOrNull;
}

/// 一次调用要的权限。
class PermissionNeed {
  const PermissionNeed(this.permission, {this.target, this.range = const {}});

  final AppPermission permission;

  /// 学校网站的主机、别的应用的编号：各自分开问。
  final String? target;

  /// 这次读的是其中哪些：短信是关键词（[everything] 是全部），别的是数据的名字（见 [rangeNames]）。
  /// 超出用户同意过的那些时重新问。
  final Set<String> range;

  static const everything = '*';

  /// 日程、待办里的：添加，与修改自己添加的。
  static const add = 'add';

  /// 位置：在哪栋楼、离各处多远；精确坐标。
  static const building = 'building', coordinates = 'coordinates';

  /// 邮件：标题（连同发件人、时间）与正文分开；[inbox] 是收件箱里的全部，只读一部分的写成
  /// 「from=词」「title=词」（见 [MailFilter]）。
  static const mailTitle = 'title', mailBody = 'body', inbox = 'inbox';

  /// 存用户选择的键。
  String get key => target == null ? permission.id : '${permission.id}:$target';

  static PermissionNeed? ofKey(String key) {
    final at = key.indexOf(':');
    final permission = AppPermission.byId(at < 0 ? key : key.substring(0, at));
    return permission == null ? null : PermissionNeed(permission, target: at < 0 ? null : key.substring(at + 1));
  }

  PermissionNeed withRange(Set<String> range) => PermissionNeed(permission, target: target, range: range);
}

/// 应用只要一部分邮件：发件人（名字或地址）含 [from] 里任一个词，且标题含 [title] 里任一个词。
class MailFilter {
  const MailFilter({this.from = const [], this.title = const []});

  /// [args] 里的 from、title，一个词或几个词；写得不对抛 [CapabilityError]。
  factory MailFilter.of(Map<Object?, Object?>? args) {
    List<String> words(String key) => switch (args?[key]) {
      null => const [],
      final String word when word.trim().isNotEmpty => [word.trim()],
      final List<Object?> list when list.isNotEmpty && list.every((w) => w is String && w.trim().isNotEmpty) => [
        for (final w in list) (w as String).trim(),
      ],
      _ => throw CapabilityError(CapabilityError.invalid, '$key 要是一个词或几个词的数组'),
    };
    return MailFilter(from: words('from'), title: words('title'));
  }

  final List<String> from;
  final List<String> title;

  static bool _has(List<String> words, String text) {
    final lower = text.toLowerCase();
    return words.isEmpty || words.any((w) => lower.contains(w.toLowerCase()));
  }

  bool matches({required String from, required String title}) => _has(this.from, from) && _has(this.title, title);

  /// 权限范围里怎么记。两样都限了的只记发件人：读到的都在它里面。
  Set<String> get range => from.isNotEmpty
      ? {for (final w in from) 'from=$w'}
      : title.isNotEmpty
      ? {for (final w in title) 'title=$w'}
      : const {PermissionNeed.inbox};
}

/// 能力归哪一项权限，与它读的是什么。读用户数据的能力都要在这里（test/capabilities/permissions_test.dart 查）。
const _reads = <String, (AppPermission, String)>{
  'mail.messages.list': (AppPermission.mail, PermissionNeed.mailTitle),
  'mail.messages.events': (AppPermission.mail, PermissionNeed.mailTitle),
  'mail.messages.get': (AppPermission.mail, PermissionNeed.mailBody),
  'mail.messages.mark': (AppPermission.mailManage, 'mark'),
  'mail.messages.move': (AppPermission.mailManage, 'move'),
  'mail.folders.list': (AppPermission.mailManage, 'move'),
  'mail.messages.trash': (AppPermission.mailManage, 'trash'),
  'academic.timetable.get': (AppPermission.schedule, 'timetable'),
  'academic.exams.list': (AppPermission.schedule, 'exams'),
  'calendar.events.list': (AppPermission.schedule, 'events'),
  // 只加、只改自己的，与读取分开写明。
  'agenda.events.list': (AppPermission.schedule, 'agenda'),
  'agenda.events.add': (AppPermission.schedule, PermissionNeed.add),
  'agenda.events.update': (AppPermission.schedule, PermissionNeed.add),
  'agenda.events.remove': (AppPermission.schedule, PermissionNeed.add),
  'agenda.todos.list': (AppPermission.todos, 'todos'),
  'agenda.todos.add': (AppPermission.todos, PermissionNeed.add),
  'agenda.todos.update': (AppPermission.todos, PermissionNeed.add),
  'agenda.todos.complete': (AppPermission.todos, PermissionNeed.add),
  'agenda.todos.remove': (AppPermission.todos, PermissionNeed.add),
  'agenda.todos.events': (AppPermission.todos, PermissionNeed.add),
  'courses.homework.events': (AppPermission.todos, 'homework'),
  'courses.files.events': (AppPermission.schedule, 'courseware'),
  'academic.grades.list': (AppPermission.grades, 'grades'),
  'academic.grades.events': (AppPermission.grades, 'grades'),
  'academic.program.progress': (AppPermission.grades, 'credits'),
  'card.account.get': (AppPermission.card, 'balance'),
  'card.balance.history': (AppPermission.card, 'balance'),
  'card.loss.get': (AppPermission.card, 'balance'),
  'card.dorm.get': (AppPermission.card, 'power'),
  'card.power.history': (AppPermission.card, 'power'),
  'card.trades.list': (AppPermission.payments, 'trades'),
  'card.trades.events': (AppPermission.payments, 'trades'),
  'card.bills.monthly': (AppPermission.payments, 'trades'),
  'finance.records.list': (AppPermission.payments, 'finance'),
  'space.bookings.list': (AppPermission.records, 'bookings'),
  'space.bookings.events': (AppPermission.records, 'bookings'),
  'spaces.mine': (AppPermission.records, 'bookings'),
  'hall.applications.list': (AppPermission.records, 'applications'),
  'hall.applications.events': (AppPermission.records, 'applications'),
  'repair.tickets.list': (AppPermission.records, 'repairs'),
  'repair.tickets.events': (AppPermission.records, 'repairs'),
  'visitor.bookings.list': (AppPermission.records, 'visitors'),
  'visitor.past.list': (AppPermission.records, 'visitors'),
  // 有没有报名这一个活动，也是办事记录。
  'activities.registration.get': (AppPermission.records, 'activities'),
  'activities.joined': (AppPermission.records, 'activities'),
  'evaluation.courses.list': (AppPermission.records, 'evaluation'),
  'evaluation.form.get': (AppPermission.records, 'evaluation'),
  'location.here': (AppPermission.location, PermissionNeed.building),
  'location.distance': (AppPermission.location, PermissionNeed.building),
  'location.coordinates': (AppPermission.location, PermissionNeed.coordinates),
  'remi.conversations.list': (AppPermission.conversations, 'chats'),
  'remi.conversations.read': (AppPermission.conversations, 'chats'),
  'remi.conversations.search': (AppPermission.conversations, 'chats'),
  'me.profile.get': (AppPermission.me, 'profile'),
};

/// 能力 [name]（不带版本）归哪一项；不归任何一项为空。联网按主机另算。
AppPermission? permissionOf(String name) => switch (name) {
  'device.sms.list' => AppPermission.sms,
  'app.read' || 'app.action' => AppPermission.apps,
  _ when name.startsWith('notify.') => AppPermission.notify,
  _ when name.startsWith('ai.') => AppPermission.ai,
  _ => _reads[name]?.$1,
};

/// 能力 [name] 读的是其中哪一样（[PermissionNeed.range] 里的名字）。
String? rangeOf(String name) => _reads[name]?.$2;

/// 这次调用要的权限；不要权限的为空。[scopes] 是调用方声明的。
PermissionNeed? permissionNeed(String name, Map<String, Object?> args, Set<String> scopes) {
  if (name == 'net.fetch') {
    final url = Uri.tryParse('${args['url']}');
    if (url == null) return null;
    // 从统一认证登录到某个系统，算那个系统的。
    final service = url.host.toLowerCase() == 'cas.ruc.edu.cn' ? Uri.tryParse(url.queryParameters['service'] ?? '') : null;
    final host = (service ?? url).host.toLowerCase();
    return scopes.contains('school:$host') ? PermissionNeed(AppPermission.school, target: host) : null;
  }
  final permission = permissionOf(name);
  return switch (permission) {
    null => null,
    AppPermission.sms => PermissionNeed(
      permission,
      range: switch (args['contains']) {
        final List<Object?> words when words.isNotEmpty => {for (final w in words) '$w'},
        _ => const {PermissionNeed.everything},
      },
    ),
    AppPermission.apps => PermissionNeed(permission, target: '${args['app']}'),
    AppPermission.mail => PermissionNeed(
      permission,
      range: {
        _reads[name]!.$2,
        // 读正文只认列表、事件里给过的邮件，不另外扩大范围。
        if (name == 'mail.messages.list') ...MailFilter.of(args).range,
        if (name == 'mail.messages.events')
          ...MailFilter.of(switch (args['filter']) { final Map<Object?, Object?> f => f, _ => null }).range,
      },
    ),
    _ => PermissionNeed(permission, range: {?_reads[name]?.$2}),
  };
}

/// 应用声明的一项权限写的用途。
typedef PermissionPurpose = ({String use, String? background});

/// app.json 里与权限有关的部分。
class DeclaredPermissions {
  const DeclaredPermissions({this.api = 1, this.scopes = const {}, this.purposes = const {}});

  factory DeclaredPermissions.of(Map<String, Object?> appJson) => DeclaredPermissions(
    api: switch (appJson['api']) {
      final int api when api >= 1 => api,
      _ => 1,
    },
    scopes: {...?(appJson['scopes'] as List<Object?>?)?.whereType<String>()},
    purposes: {
      if (appJson['permissions'] case final Map<Object?, Object?> all)
        for (final MapEntry(:key, :value) in all.entries)
          ?AppPermission.byId('$key'): ?purposeOf(value),
    },
  );

  final int api;

  /// app.json 的 scopes 原样。
  final Set<String> scopes;
  final Map<AppPermission, PermissionPurpose> purposes;

  /// `"用途"`，或 `{"use": "用途", "background": "在后台读来做什么"}`。写得不对为空。
  static PermissionPurpose? purposeOf(Object? value) {
    String? text(Object? v) => v is String && v.trim().isNotEmpty ? v.trim() : null;
    final use = text(value is Map ? value['use'] : value);
    return use == null ? null : (use: use, background: value is Map ? text(value['background']) : null);
  }

  /// 交给能力层核对的那一份：scopes 加上 [can]，api 2 起再加 [strict]。
  Set<String> get granted => {
    ...scopes,
    for (final p in purposes.keys) can(p),
    if (api >= 2) strict,
  };

  static String can(AppPermission p) => 'can:${p.id}';

  /// 有它时，归某项权限的能力只认 permissions 里的声明，不认旧的 scope 名。
  static const strict = 'api:2';
}

/// 调用方声明了这个能力没有；没有时给一句怎么写。
String? undeclared(Capability capability, PermissionNeed? need, Set<String> scopes) {
  final permission = need?.permission ?? permissionOf(capability.name);
  if (permission != null) {
    if (scopes.contains(DeclaredPermissions.can(permission))) return null;
    if (scopes.contains(DeclaredPermissions.strict)) {
      return '没有声明权限 ${permission.id}（app.json 的 permissions 里写上它和用途）';
    }
  }
  // 权限为空的（clock.wake、net.fetch）人人能调。
  return capability.scope.isEmpty || scopes.contains(capability.scope) ? null : '没有声明权限 ${capability.scope}';
}

/// 能力要用户授权的调用方（迷你应用）。制作时的试跑、测试不是。
abstract interface class PermissionHolder implements CapabilityCaller {
  /// 该问就问。允许返回 true；返回 false 是这次不办也不报错（通知关了）；不允许时抛出。
  Future<bool> permit(PermissionNeed need);

  Future<PermissionStatus> status(PermissionNeed need);

  /// 应用请 App 再问一次。拒绝过的，只有用户刚点了应用里的按钮才弹窗。
  Future<PermissionStatus> request(PermissionNeed need);

  /// 用户正在用它。
  bool get visible;

  /// 用户刚点了应用里的按钮，这次调用是用户要的。
  bool get justTapped;

  /// 用户不让它用的邮箱（`MailAccount.id`）。
  Set<String> get closedMailboxes;
}

/// [status] 是 granted、denied 或 unasked。
typedef PermissionStatus = ({String status, bool background});

/// permission.get / permission.request：SDK 的 permission() 用。
List<Capability> permissionCapabilities() {
  Capability one(String name, String description, Future<PermissionStatus> Function(PermissionHolder, PermissionNeed) run) =>
      Capability(
        name: name,
        version: 1,
        consequence: Consequence.read,
        scope: '',
        description: description,
        run: (caller, a) async {
          final permission = AppPermission.byId(a.need<String>('permission'));
          if (permission == null) throw CapabilityError(CapabilityError.invalid, '没有权限 ${a['permission']}');
          final need = PermissionNeed(permission, target: a.maybe<String>('target'));
          if ((permission == AppPermission.school || permission == AppPermission.apps) && need.target == null) {
            throw CapabilityError(CapabilityError.invalid, '${permission.id} 要写是哪一个（permission(\'${permission.id}\', …)）');
          }
          final r = caller is PermissionHolder ? await run(caller, need) : (status: 'granted', background: true);
          return {'status': r.status, 'background': r.background};
        },
      );
  return [
    one('permission.get', '一项权限现在的状态：{status: granted | denied | unasked, background}。SDK 里用 permission()。',
        (c, n) => c.status(n)),
    one('permission.request', '请用户授权，返回之后的状态。用户拒绝过的，只有刚点了应用里的按钮时才会再问。',
        (c, n) => c.request(n)),
  ];
}
