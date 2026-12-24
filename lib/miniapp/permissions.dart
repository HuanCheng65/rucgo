/// 用户对每个迷你应用、每项权限选的是什么，和该不该问、怎么问。
///
/// 规则（有哪几项、每个能力归哪一项）在 capabilities/permissions.dart；弹窗在 permission_dialog.dart。
///
/// 存在 `<支持目录>/miniapps/permissions.json`：
/// `{"app:parcels": {"grants": {"sms": {"level": "always", "range": ["取件"]}}, "used": "2026-12-23"}}`；
/// 最近 7 天读过什么在旁边的 permission-log.jsonl，一行一次，只存本机。界面 isolate 启动时、后台 isolate
/// 被叫醒时各读一次（跟着 `UserApps.load`）；选择只在界面 isolate 改。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart' show Icons;
import 'package:flutter/widgets.dart';

import '../capabilities/capability.dart';
import '../capabilities/permissions.dart';
import '../plugins/switches.dart';
import 'apps.dart';

enum PermissionLevel {
  /// 包括在后台时。
  always,

  /// 使用时。
  inUse,

  /// 每次询问。
  ask,
  denied,
}

class PermissionGrant {
  const PermissionGrant(this.level, {this.range});

  final PermissionLevel level;

  /// 用户同意时弹窗上写的范围。为空是没有限定（旧应用沿用的、管理页里改的）。
  final Set<String>? range;

  /// 同意过的范围够不够这次用。
  bool covers(Set<String> asked) =>
      range == null ||
      range!.contains(PermissionNeed.everything) ||
      asked.every(
        (a) =>
            range!.contains(a) ||
            (range!.contains(PermissionNeed.inbox) && (a.startsWith('from=') || a.startsWith('title='))) ||
            // 给了坐标的，在哪栋楼自然也能知道。
            (a == PermissionNeed.building && range!.contains(PermissionNeed.coordinates)),
      );
}

/// 一次使用。
class PermissionUse {
  const PermissionUse(this.app, this.key, this.at, {required this.background});

  /// 调用方编号，如 `app:parcels`。
  final String app;
  final String key;
  final DateTime at;
  final bool background;
}

class _AppRecord {
  const _AppRecord({this.grants = const {}, this.used, this.keep = false, this.reclaimed = false, this.closed = const {}});

  final Map<String, PermissionGrant> grants;

  /// 最近一次用它是哪天。
  final DateTime? used;

  /// 用户关掉了「长期未使用时收回权限」。
  final bool keep;

  /// 收回过，用户还没再打开它。
  final bool reclaimed;

  /// 用户不让它用的邮箱。存不让的：以后添加的邮箱默认能用。
  final Set<String> closed;

  _AppRecord copyWith({Map<String, PermissionGrant>? grants, DateTime? used, bool? keep, bool? reclaimed, Set<String>? closed}) => _AppRecord(
    grants: grants ?? this.grants,
    used: used ?? this.used,
    keep: keep ?? this.keep,
    reclaimed: reclaimed ?? this.reclaimed,
    closed: closed ?? this.closed,
  );

  Map<String, Object?> toJson() => {
    'grants': {
      for (final MapEntry(:key, :value) in grants.entries)
        key: {'level': value.level.name, if (value.range case final range?) 'range': range.toList()},
    },
    'used': ?used?.toIso8601String().substring(0, 10),
    if (keep) 'keep': true,
    if (reclaimed) 'reclaimed': true,
    if (closed.isNotEmpty) 'closedMailboxes': closed.toList(),
  };

  static _AppRecord fromJson(Map<String, Object?> j) => _AppRecord(
    grants: {
      if (j['grants'] case final Map<String, Object?> all)
        for (final MapEntry(:key, :value) in all.entries)
          if (value case {'level': final String level})
            if (PermissionLevel.values.where((l) => l.name == level).firstOrNull case final level?)
              key: PermissionGrant(level, range: (value['range'] as List<Object?>?)?.whereType<String>().toSet()),
    },
    used: DateTime.tryParse('${j['used']}'),
    keep: j['keep'] == true,
    reclaimed: j['reclaimed'] == true,
    closed: {...?(j['closedMailboxes'] as List<Object?>?)?.whereType<String>()},
  );
}

abstract final class AppPermissions {
  static Directory? _dir;
  static var _apps = <String, _AppRecord>{};
  static var _log = <PermissionUse>[];
  static Future<void> _writing = Future.value();

  /// 选择变了加一。
  static final changes = ValueNotifier<int>(0);

  /// 多久没用就收回。
  static const idleAfter = Duration(days: 90);
  static const logDays = 7;

  /// 测试用：换一个时钟。
  @visibleForTesting
  static DateTime Function() clock = DateTime.now;

  /// 换目录、清空已读的（跟着 `UserApps.useRoot`）。
  static void useRoot(Directory dir) {
    _dir = dir;
    _apps = {};
    _log = [];
    _writing = Future.value();
  }

  static File get _file => File('${_dir!.path}/permissions.json');
  static File get _logFile => File('${_dir!.path}/permission-log.jsonl');

  /// [dir] 是放名册的目录，[installed] 是刚读出来的名册。
  static Future<void> load(Directory dir, List<MiniAppManifest> installed) async {
    _dir = dir;
    await _writing;
    var apps = <String, _AppRecord>{};
    try {
      if (await _file.exists()) {
        apps = {
          for (final MapEntry(:key, :value) in (jsonDecode(await _file.readAsString()) as Map<String, Object?>).entries)
            if (value is Map<String, Object?>) key: _AppRecord.fromJson(value),
        };
      }
    } on Object catch (e) {
      debugPrint('读迷你应用的权限失败：$e');
    }
    _apps = apps;
    _log = await _readLog();
    final today = _today;
    var changed = false;
    for (final app in installed) {
      var r = _apps[app.caller];
      if (r == null) {
        // 有授权之前添加的：添加时权限单上写清楚的沿用。
        r = _AppRecord(grants: app.api < 2 ? legacyGrants(app.scopes) : const {}, used: today);
      } else if (r.used == null || (app.changesApp && PluginSwitches.isOn(app.caller) && r.used != today)) {
        r = r.copyWith(used: today);
      } else if (!r.keep && r.grants.isNotEmpty && today.difference(r.used!) > idleAfter) {
        // 不允许的留着：收回是为了少给，不是重新问一遍拒绝过的。
        r = r.copyWith(
          grants: {for (final e in r.grants.entries) if (e.value.level == PermissionLevel.denied) e.key: e.value},
          reclaimed: true,
        );
      }
      if (identical(r, _apps[app.caller])) continue;
      _apps[app.caller] = r;
      changed = true;
    }
    if (changed) await _save();
    changes.value++;
  }

  static DateTime get _today {
    final now = clock();
    return DateTime(now.year, now.month, now.day);
  }

  /// 0.2.0 的权限单上写清楚了的，算用户同意过、包括在后台时。没写清的（读取校历其实是全部日程、
  /// 校园卡没提流水、别的应用没列出来）不算，下次用到时问。
  static Map<String, PermissionGrant> legacyGrants(Set<String> scopes) {
    const always = PermissionGrant(PermissionLevel.always);
    return {
      if (scopes.contains('sms:read')) 'sms': always,
      if (scopes.contains('academic:read')) ...{
        'grades': always,
        'schedule': const PermissionGrant(PermissionLevel.always, range: {'timetable', 'exams'}),
      },
      if (scopes.contains('card:read')) 'card': always,
      if (scopes.contains('finance:read'))
        'payments': const PermissionGrant(PermissionLevel.always, range: {'finance'}),
      if (_legacyRecords.entries.where((e) => scopes.contains(e.key)).map((e) => e.value).toSet() case final range
          when range.isNotEmpty)
        'records': PermissionGrant(PermissionLevel.always, range: range),
      if (scopes.contains('me:read')) 'me': always,
      if (scopes.contains('notify')) 'notify': always,
      if (scopes.contains('ai')) 'ai': always,
      for (final s in scopes)
        if (s.startsWith('school:')) s.toLowerCase(): always,
    };
  }

  static const _legacyRecords = {
    'spaces:read': 'bookings',
    'hall:read': 'applications',
    'repair:read': 'repairs',
    'visitor:read': 'visitors',
    'activities:read': 'activities',
    'evaluation:read': 'evaluation',
  };

  static PermissionGrant? grant(String app, String key) => _apps[app]?.grants[key];
  static Map<String, PermissionGrant> grantsOf(String app) => _apps[app]?.grants ?? const {};
  static bool keeps(String app) => _apps[app]?.keep ?? false;
  static bool reclaimed(String app) => _apps[app]?.reclaimed ?? false;
  static Set<String> closedMailboxes(String app) => _apps[app]?.closed ?? const {};

  static Future<void> setMailbox(String app, String account, bool open) =>
      _change(app, (r) => r.copyWith(closed: open ? ({...r.closed}..remove(account)) : {...r.closed, account}));

  static Future<void> set(String app, String key, PermissionLevel level, {Set<String>? range}) => _change(
    app,
    (r) => r.copyWith(grants: {...r.grants, key: PermissionGrant(level, range: range)}, reclaimed: false),
  );

  static Future<void> setKeep(String app, bool keep) => _change(app, (r) => r.copyWith(keep: keep));

  /// 用户用了它：打开、点了它的通知、看见它的磁贴。一天记一次。
  static void touch(String app) {
    final r = _apps[app];
    if (_dir == null || (r != null && r.used == _today && !r.reclaimed)) return;
    unawaited(_change(app, (r) => r.copyWith(used: _today, reclaimed: false)));
  }

  /// 应用删了：选过的、用过的都不留。
  static Future<void> forget(String app) {
    _apps = {..._apps}..remove(app);
    _log = [for (final u in _log) if (u.app != app) u];
    changes.value++;
    unawaited(_save());
    return _writing = _writing.then((_) => _writeLog());
  }

  static Future<void> _change(String app, _AppRecord Function(_AppRecord) f) {
    _apps = {..._apps, app: f(_apps[app] ?? _AppRecord(used: _today))};
    changes.value++;
    return _save();
  }

  static Future<void> _save() => _writing = _writing.then((_) async {
    await _file.parent.create(recursive: true);
    final temp = File('${_file.path}.tmp');
    await temp.writeAsString(jsonEncode({for (final e in _apps.entries) e.key: e.value.toJson()}), flush: true);
    await temp.rename(_file.path);
  }).catchError((Object e) => debugPrint('存迷你应用的权限失败：$e'));

  // ---- 使用记录 ----

  /// 最近 [logDays] 天的，新的在前。
  static List<PermissionUse> get uses {
    final since = clock().subtract(const Duration(days: logDays));
    return [for (final u in _log.reversed) if (u.at.isAfter(since)) u];
  }

  /// 记一次使用。一分钟内同一项只记一次。
  static void record(String app, String key, {required bool background}) {
    if (_dir == null) return;
    final now = clock();
    for (final u in _log.reversed) {
      if (now.difference(u.at) >= const Duration(minutes: 1)) break;
      if (u.app == app && u.key == key && u.background == background) return;
    }
    final use = PermissionUse(app, key, now, background: background);
    _log.add(use);
    _writing = _writing.then((_) async {
      await _logFile.parent.create(recursive: true);
      await _logFile.writeAsString('${_encode(use)}\n', mode: FileMode.append);
    }).catchError((Object e) => debugPrint('记权限使用失败：$e'));
  }

  static String _encode(PermissionUse u) =>
      jsonEncode([u.app, u.key, u.at.toIso8601String(), if (u.background) 1]);

  /// 读出来，顺手丢掉过期的。
  static Future<List<PermissionUse>> _readLog() async {
    final out = <PermissionUse>[];
    try {
      if (!await _logFile.exists()) return out;
      final since = clock().subtract(const Duration(days: logDays));
      var old = 0;
      for (final line in await _logFile.readAsLines()) {
        try {
          final [app as String, key as String, at as String, ...rest] = jsonDecode(line) as List<Object?>;
          final use = PermissionUse(app, key, DateTime.parse(at), background: rest.isNotEmpty);
          use.at.isAfter(since) ? out.add(use) : old++;
        } on Object {
          old++;
        }
      }
      if (old > 0) {
        _log = out;
        await _writeLog();
      }
    } on Object catch (e) {
      debugPrint('读权限使用记录失败：$e');
    }
    return out;
  }

  static Future<void> _writeLog() async {
    try {
      final temp = File('${_logFile.path}.tmp');
      await temp.writeAsString([for (final u in _log) '${_encode(u)}\n'].join(), flush: true);
      await temp.rename(_logFile.path);
    } on Object catch (e) {
      debugPrint('存权限使用记录失败：$e');
    }
  }
}

/// 要问用户的一个问题。
class PermissionQuestion {
  const PermissionQuestion(this.app, this.need, {this.purpose, this.timing, this.background = false});

  final MiniAppManifest app;

  /// 哪一项、读哪些。
  final PermissionNeed need;

  /// 应用写的用途；旧应用没有。
  final String? purpose;

  /// 后台什么时候读，[background] 时才有。
  final String? timing;

  /// 问的是在后台时可不可以，否则是第一次用到时那个。
  final bool background;
}

enum PermissionAnswer { allow, once, always, inUseOnly, deny }

/// 弹窗问用户。用户没有选（按了返回）为空。
typedef PermissionPrompt = Future<PermissionAnswer?> Function(BuildContext context, PermissionQuestion question);

/// 一个跑着的应用的授权：每次调能力都过它。前台、后台的调用方各有一个。
class PermissionGate {
  /// [prompt] 为空（后台）时从不弹窗。[screen] 是现在能弹窗的地方，没有为空。
  PermissionGate(
    this.app, {
    this.prompt,
    this.screen,
    this.inUse = _never,
    this.tapped = _never,
    this.manifest,
    this.onRefused,
  });

  static bool _never() => false;

  final MiniAppManifest app;
  final PermissionPrompt? prompt;
  final BuildContext? Function()? screen;

  /// 用户正在用它。
  final bool Function() inUse;

  /// 用户刚点了它里面的按钮。
  final bool Function() tapped;

  /// 编译时收的清单（短信关键词、定时、事件、读哪些数据）。
  final Future<Map<String, Object?>?> Function()? manifest;

  /// 这次因为用户没允许而没给。
  final void Function(PermissionNeed need)? onRefused;

  /// 选了「允许一次」的，用户离开应用就不算数了。
  final _once = <String, Set<String>>{};
  final _asking = <String, Future<void>>{};
  Future<void> _queue = Future.value();

  /// 有弹窗开着或排着：别的限时等着它的先不算超时。
  bool get asking => _asking.isNotEmpty;

  /// 用户离开了应用。
  void left() => _once.clear();

  bool _allowed(PermissionNeed need) {
    // 不让读邮件的，也不能动邮件。
    if (need.permission == AppPermission.mailManage &&
        AppPermissions.grant(app.caller, AppPermission.mail.id)?.level == PermissionLevel.denied) {
      return false;
    }
    if (_once[need.key] case final range? when inUse() && PermissionGrant(PermissionLevel.ask, range: range).covers(need.range)) {
      return true;
    }
    final grant = AppPermissions.grant(app.caller, need.key);
    if (grant == null || !grant.covers(need.range)) return false;
    return switch (grant.level) {
      PermissionLevel.always => true,
      PermissionLevel.inUse => inUse(),
      PermissionLevel.ask || PermissionLevel.denied => false,
    };
  }

  /// 现在可以主动问吗：没问过、每次询问、或范围比同意过的大。
  bool _unasked(PermissionNeed need) {
    if (need.permission == AppPermission.mailManage &&
        AppPermissions.grant(app.caller, AppPermission.mail.id)?.level == PermissionLevel.denied) {
      return false;
    }
    final grant = AppPermissions.grant(app.caller, need.key);
    return switch (grant?.level) {
      null || PermissionLevel.ask => true,
      PermissionLevel.denied => false,
      _ => !grant!.covers(need.range),
    };
  }

  Future<bool> permit(PermissionNeed need) async {
    // 同一项正在问别的范围：等它问完，不够再问。
    if (_asking[need.key] case final running?) await running;
    // 通知由应用自己在合适的时候请求（permission('notify').request()），发的时候不弹窗。旧应用不会请求，照旧问。
    final asks = app.api < 2 || need.permission != AppPermission.notify;
    if (asks && !_allowed(need) && _unasked(need)) await ask(need);
    if (_allowed(need)) {
      if (need.permission != AppPermission.notify) {
        AppPermissions.record(app.caller, need.key, background: !inUse());
      }
      return true;
    }
    // 旧应用不认识这种错误，通知就当发过了。
    if (app.api < 2 && need.permission == AppPermission.notify) return false;
    onRefused?.call(need);
    throw CapabilityError(
      app.api < 2 ? CapabilityError.declined : CapabilityError.notPermitted,
      '未允许${permissionAction(need)}',
      need.key,
    );
  }

  PermissionStatus status(PermissionNeed need) {
    final grant = AppPermissions.grant(app.caller, need.key);
    return (
      status: _allowed(need) || grant?.level == PermissionLevel.inUse || grant?.level == PermissionLevel.always
          ? 'granted'
          : grant?.level == PermissionLevel.denied
          ? 'denied'
          : 'unasked',
      background: grant?.level == PermissionLevel.always,
    );
  }

  Future<PermissionStatus> request(PermissionNeed need) async {
    if (!_allowed(need) && (_unasked(need) || tapped())) await ask(need);
    return status(need);
  }

  /// 问 [need]：同一项正在问就等它，不同的一个一个来。没有地方弹窗就不问。
  Future<void> ask(PermissionNeed need) => _asking[need.key] ??= _queue = _queue
      .then((_) => _ask(need))
      .catchError((Object e) => debugPrint('${app.id} 询问权限失败：$e'))
      .whenComplete(() {
        // 不能把移走的那个（就是它自己）交回去，不然等自己等不完。
        _asking.remove(need.key);
      });

  Future<void> _ask(PermissionNeed need) async {
    if (prompt == null || screen?.call() == null) return;
    final permission = need.permission;
    final declared = await manifest?.call() ?? const <String, Object?>{};
    final before = AppPermissions.grant(app.caller, need.key)?.range ?? const <String>{};
    final range = {...need.range, ...declaredRange(declared, permission), ...before};
    final full = need.withRange(range.contains(PermissionNeed.everything) ? const {PermissionNeed.everything} : range);
    final purpose = app.purposes[permission];
    Future<PermissionAnswer?> show(PermissionQuestion q) async {
      final context = screen!();
      return context == null || !context.mounted ? null : prompt!(context, q);
    }

    final answer = await show(PermissionQuestion(app, full, purpose: purpose?.use));
    if (answer == null) return;
    Future<void> set(PermissionLevel level) => AppPermissions.set(app.caller, need.key, level, range: full.range);
    switch (answer) {
      case PermissionAnswer.deny:
        _once.remove(need.key);
        await AppPermissions.set(app.caller, need.key, PermissionLevel.denied);
      case PermissionAnswer.once:
        _once[need.key] = full.range;
        await set(PermissionLevel.ask);
      case PermissionAnswer.allow || PermissionAnswer.always || PermissionAnswer.inUseOnly:
        if (!permission.levels) return set(PermissionLevel.always);
        await set(PermissionLevel.inUse);
        // 会在后台读的，紧接着问后台。
        final timing = backgroundTiming(declared, permission);
        if (timing == null || (app.api >= 2 && purpose?.background == null)) return;
        final more = await show(
          PermissionQuestion(app, full, purpose: purpose?.background, timing: timing, background: true),
        );
        if (more == PermissionAnswer.always) await set(PermissionLevel.always);
    }
  }
}

/// 清单里写着它读这一项的哪些：短信的关键词、编译时从代码里认出来的数据（见 [scanReads]）。
Set<String> declaredRange(Map<String, Object?> manifest, AppPermission permission) {
  if (permission == AppPermission.sms) {
    return {
      for (final words in (manifest['sms'] as List<Object?>? ?? const []).whereType<List<Object?>>())
        ...words.isEmpty ? const {PermissionNeed.everything} : words.map((w) => '$w'),
    };
  }
  return {
    if (permission == AppPermission.mail)
      for (final filter in (manifest['mail'] as List<Object?>? ?? const []).whereType<Map<Object?, Object?>>())
        ...MailFilter.of(filter).range,
    for (final name in (manifest['reads'] as List<Object?>? ?? const []).whereType<String>())
      if (permissionOf(name) == permission) ?rangeOf(name),
  };
}

/// 事件（SDK 的 on('card.trade', …)）读的是哪一项。
const eventReads = {
  'card.trade': AppPermission.payments,
  'grade': AppPermission.grades,
  'booking': AppPermission.records,
  'application': AppPermission.records,
  'repair': AppPermission.records,
  'todo': AppPermission.todos,
  'homework': AppPermission.todos,
  'courseware': AppPermission.schedule,
  'mail': AppPermission.mail,
};

/// 它会在什么时候在后台读这一项；不会为空。
String? backgroundTiming(Map<String, Object?> manifest, AppPermission permission) {
  if (!permission.background) return null;
  if (permission == AppPermission.sms && (manifest['sms'] as List<Object?>? ?? const []).isNotEmpty) return '收到新短信时';
  final events = (manifest['events'] as List<Object?>? ?? const []).whereType<String>();
  // 来了新邮件就整理的，两项都在这时用。
  if (permission == AppPermission.mailManage && events.contains('mail')) return '收到新邮件时';
  if (events.any((e) => eventReads[e] == permission)) {
    return switch (permission) {
      AppPermission.mail => '收到新邮件时',
      AppPermission.payments => '有新流水时',
      AppPermission.grades => '有新成绩时',
      AppPermission.schedule => '有新课件时',
      AppPermission.todos when !events.contains('todo') => '有新作业时',
      _ => '状态变化时',
    };
  }
  // 给 Remi 的常驻动作在用户问 Remi 时跑，应用多半没有打开。
  if (permission == AppPermission.conversations && hasAlwaysActions(manifest)) return '向 Remi 提问时';
  final every = manifest['every'];
  if (every is! num || !every.isFinite || permission == AppPermission.sms) return null;
  final minutes = every.round();
  return everyText(minutes);
}

String everyText(int minutes) => switch (minutes) {
  60 => '每小时',
  _ when minutes % 60 == 0 => '每 ${minutes ~/ 60} 小时',
  _ => '每 $minutes 分钟',
};

/// 会在后台跑，又会发通知：第一次打开时就问通知，在后台弹不了窗。
bool notifiesInBackground(Map<String, Object?> manifest) =>
    (manifest['sms'] as List<Object?>? ?? const []).isNotEmpty ||
    (manifest['events'] as List<Object?>? ?? const []).isNotEmpty ||
    manifest['every'] is num;

/// 项目文件里算应用代码的那些（测试不算）。
List<String> appSources(Map<String, String> files) => [
  for (final MapEntry(:key, :value) in files.entries)
    if (RegExp(r'(?<!\.test)\.tsx?$').hasMatch(key)) value,
];

/// 从应用的源码里认出它读哪些数据：SDK（[sdk] 是 rucgo.ts 的内容）里每个函数背后是哪个能力，应用里写了
/// `card.trades(` 就算读它。认漏了不要紧，真读到时范围对不上会再问。
Set<String> scanReads(String sdk, Iterable<String> sources) {
  final functions = <String, String>{};
  for (final object in RegExp(r'^export const (\w+) = \{\n([\s\S]*?)^\};', multiLine: true).allMatches(sdk)) {
    String? member;
    for (final line in object[2]!.split('\n')) {
      member = RegExp(r'^  (?:async )?(\w+)').firstMatch(line)?[1] ?? member;
      final name = RegExp("(?:call|tidyMail)\\('([\\w.]+)@").firstMatch(line)?[1];
      if (member != null && name != null) functions.putIfAbsent('${object[1]}.$member', () => name);
    }
  }
  final code = sources.join('\n');
  return {
    for (final MapEntry(:key, :value) in functions.entries)
      if (rangeOf(value) != null && RegExp('\\b${RegExp.escape(key)}\\b').hasMatch(code)) value,
    if (code.contains(RegExp(r'''history\(\s*['"]dorm\.power'''))) 'card.power.history',
    if (code.contains(RegExp(r'''history\(\s*['"]card\.balance'''))) 'card.balance.history',
    for (final (event, name) in const [
      ('card.trade', 'card.trades.events'),
      ('grade', 'academic.grades.events'),
      ('booking', 'space.bookings.events'),
      ('application', 'hall.applications.events'),
      ('repair', 'repair.tickets.events'),
      ('todo', 'agenda.todos.events'),
      ('mail', 'mail.messages.events'),
      ('homework', 'courses.homework.events'),
      ('courseware', 'courses.files.events'),
    ])
      if (code.contains(RegExp('\\bon\\(\\s*[\'"]${RegExp.escape(event)}[\'"]'))) name,
  };
}

/// [name] 这一处会带着哪些数据。
(AppPermission, String)? changeReadOf(Object? name) => name is String ? changeReads[name] : null;

/// 改动 App 的哪一处会带着哪些数据交给应用：包装点、服务的名字 → 权限与范围。
const changeReads = <String, (AppPermission, String)>{
  'agenda.lesson@1': (AppPermission.schedule, 'timetable'),
  'exams.exam@1': (AppPermission.schedule, 'exams'),
  'agenda.lesson.detail@1': (AppPermission.schedule, 'timetable'),
  'agenda.event@1': (AppPermission.schedule, 'agenda'),
  'agenda.event.detail@1': (AppPermission.schedule, 'agenda'),
  'agenda.todo@1': (AppPermission.todos, 'todos'),
  'agenda.todo.detail@1': (AppPermission.todos, 'todos'),
  'courses.homework@1': (AppPermission.todos, 'homework'),
  'courses.homework.detail@1': (AppPermission.todos, 'homework'),
  'page.handin@1': (AppPermission.todos, 'homework'),
  'page.homework@1': (AppPermission.todos, 'homework'),
  'courses.file@1': (AppPermission.schedule, 'courseware'),
  'bookings.item@1': (AppPermission.records, 'bookings'),
  'spaces.item@1': (AppPermission.records, 'bookings'),
  'hall.application@1': (AppPermission.records, 'applications'),
  'hall.application.detail@1': (AppPermission.records, 'applications'),
  'repair.ticket@1': (AppPermission.records, 'repairs'),
  'repair.ticket.detail@1': (AppPermission.records, 'repairs'),
  'visitor.booking@1': (AppPermission.records, 'visitors'),
  'visitor.booking.detail@1': (AppPermission.records, 'visitors'),
  'mail.item@1': (AppPermission.mail, PermissionNeed.inbox),
  'mail.item.detail@1': (AppPermission.mail, PermissionNeed.inbox),
  'grades.course@1': (AppPermission.grades, 'grades'),
  'grades.course.detail@1': (AppPermission.grades, 'grades'),
  'card.balance@1': (AppPermission.card, 'balance'),
  'card.power@1': (AppPermission.card, 'power'),
  'card.trade@1': (AppPermission.payments, 'trades'),
  'data.timetable@1': (AppPermission.schedule, 'timetable'),
  'data.schedule@1': (AppPermission.schedule, 'events'),
  'data.grades@1': (AppPermission.grades, 'grades'),
  'data.exams@1': (AppPermission.schedule, 'exams'),
  'data.bookings@1': (AppPermission.records, 'bookings'),
  'data.spaces@1': (AppPermission.records, 'bookings'),
  'data.applications@1': (AppPermission.records, 'applications'),
  'data.repairs@1': (AppPermission.records, 'repairs'),
  'data.visitors@1': (AppPermission.records, 'visitors'),
  'data.activities.joined@1': (AppPermission.records, 'activities'),
  'data.activities.scores@1': (AppPermission.records, 'activities'),
  'data.fees@1': (AppPermission.payments, 'finance'),
  'data.credits@1': (AppPermission.grades, 'credits'),
  'data.evaluations@1': (AppPermission.records, 'evaluation'),
  'calendar.events@1': (AppPermission.schedule, 'agenda'),
  'today.now@1': (AppPermission.schedule, 'agenda'),
  'reminders.list@1': (AppPermission.schedule, 'agenda'),
  'agenda.events@1': (AppPermission.schedule, 'agenda'),
  'agenda.todos@1': (AppPermission.todos, 'todos'),
  'data.card.account@1': (AppPermission.card, 'balance'),
  'data.card.dorm@1': (AppPermission.card, 'power'),
  'data.card.trades@1': (AppPermission.payments, 'trades'),
  'data.card.bill@1': (AppPermission.payments, 'trades'),
};

/// 一个应用能用的一项权限。[need] 的范围是它读的那些。
class AppNeed {
  const AppNeed(this.app, this.need, {required this.declared});

  final MiniAppManifest app;
  final PermissionNeed need;

  /// 应用自己会来读。为假时只因为它改动的界面里带着这些数据：添加时列过，默认允许。
  final bool declared;

  /// 只有允许与不允许。
  bool get two => !declared || !need.permission.levels;

  /// 能选的几档。
  List<PermissionLevel> get choices => [
    for (final level in PermissionLevel.values)
      if (level != PermissionLevel.always || need.permission.background) level,
  ];

  /// 现在的选择；没问过为空。
  PermissionLevel? get level =>
      AppPermissions.grant(app.caller, need.key)?.level ?? (declared ? null : PermissionLevel.always);

  bool get allowed => level == PermissionLevel.always || level == PermissionLevel.inUse;

  Future<void> set(PermissionLevel level) =>
      AppPermissions.set(app.caller, need.key, level, range: need.range.isEmpty ? null : need.range);
}

/// 旧应用的 scope 对着哪几项。
const _legacyNeeds = <String, List<AppPermission>>{
  'sms:read': [AppPermission.sms],
  'academic:read': [AppPermission.schedule, AppPermission.grades],
  'calendar:read': [AppPermission.schedule],
  'card:read': [AppPermission.card, AppPermission.payments],
  'finance:read': [AppPermission.payments],
  'spaces:read': [AppPermission.records],
  'hall:read': [AppPermission.records],
  'repair:read': [AppPermission.records],
  'visitor:read': [AppPermission.records],
  'activities:read': [AppPermission.records],
  'evaluation:read': [AppPermission.records],
  'me:read': [AppPermission.me],
  'notify': [AppPermission.notify],
  'ai': [AppPermission.ai],
};

/// 应用 [app] 用到的权限，照 [AppPermission] 的先后。[manifest] 是编译时收的清单。
List<AppNeed> appNeeds(MiniAppManifest app, Map<String, Object?> manifest) {
  final own = app.api >= 2
      ? app.purposes.keys.toSet()
      : {for (final s in app.scopes) ...?_legacyNeeds[s]};
  final changed = <AppPermission, Set<String>>{};
  for (final name in [
    ...(manifest['wraps'] as List<Object?>? ?? const []),
    // 只往里列自己的，拿不到别的内容。
    for (final h in (manifest['hooks'] as List<Object?>? ?? const []).whereType<Map<String, Object?>>())
      if (h['kind'] != 'provide') h['name'],
  ]) {
    if (changeReadOf(name) case (final p, final range)) (changed[p] ??= {}).add(range);
  }
  return [
    for (final p in AppPermission.values)
      if (p == AppPermission.school || p == AppPermission.apps)
        ...[
          for (final s in [...app.scopes]..sort())
            if (s.startsWith(p == AppPermission.school ? 'school:' : 'app:'))
              AppNeed(
                app,
                PermissionNeed(p, target: s.substring(s.indexOf(':') + 1).toLowerCase()),
                declared: true,
              ),
        ]
      else if (own.contains(p) || changed.containsKey(p))
        AppNeed(
          app,
          PermissionNeed(
            p,
            range: {
              ...?AppPermissions.grant(app.caller, p.id)?.range,
              ...declaredRange(manifest, p),
              ...?changed[p],
            },
          ),
          declared: own.contains(p),
        ),
  ];
}

/// 应用没有声明这一项。
bool undeclaredPermission(MiniAppManifest app, AppPermission p) =>
    !app.purposes.containsKey(p) && !(app.api < 2 && app.scopes.contains(p.id));

/// 权限的名字。
String permissionName(PermissionNeed need) => switch (need.permission) {
  AppPermission.sms => '短信',
  AppPermission.mail => '邮件',
  AppPermission.mailManage => '整理邮件',
  AppPermission.schedule => '日程',
  AppPermission.todos => '待办',
  AppPermission.grades => '成绩',
  AppPermission.card => '余额与电量',
  AppPermission.payments => '收支记录',
  AppPermission.records => '办事记录',
  AppPermission.location => '位置',
  AppPermission.conversations => '与 Remi 的对话',
  AppPermission.me => '身份信息',
  AppPermission.apps => need.target == null ? '其他迷你应用' : miniAppByCaller('app:${need.target}')?.name ?? need.target!,
  AppPermission.school => need.target ?? '学校网站',
  AppPermission.notify => '通知',
  AppPermission.ai => '模型',
};

/// 权限在列表里的图标。
IconData permissionIcon(AppPermission p) => switch (p) {
  AppPermission.sms => Icons.sms_outlined,
  AppPermission.mail || AppPermission.mailManage => Icons.mail_outline,
  AppPermission.schedule => Icons.calendar_today_outlined,
  AppPermission.todos => Icons.task_alt,
  AppPermission.grades => Icons.school_outlined,
  AppPermission.card => Icons.credit_card,
  AppPermission.payments => Icons.receipt_long_outlined,
  AppPermission.records => Icons.assignment_outlined,
  AppPermission.location => Icons.location_on_outlined,
  AppPermission.conversations => Icons.forum_outlined,
  AppPermission.me => Icons.badge_outlined,
  AppPermission.apps => Icons.extension_outlined,
  AppPermission.school => Icons.language,
  AppPermission.notify => Icons.notifications_none,
  AppPermission.ai => Icons.psychology_outlined,
};

/// 四档怎么叫；行尾用短的。
String permissionLevelName(PermissionLevel level) => switch (level) {
  PermissionLevel.always => '始终允许',
  PermissionLevel.inUse => '使用时允许',
  PermissionLevel.ask => '每次询问',
  PermissionLevel.denied => '不允许',
};

/// 行尾的状态。
String permissionStatus(AppNeed n) => switch (n.level) {
  null => '未询问',
  PermissionLevel.denied => '不允许',
  _ when n.two => '允许',
  PermissionLevel.always => '始终',
  PermissionLevel.inUse => '使用时',
  PermissionLevel.ask => '每次询问',
};

/// 接在「允许「取快递」」「未允许」后面的动作。
String permissionAction(PermissionNeed need) => switch (need.permission) {
  AppPermission.apps => '使用「${permissionName(need)}」',
  AppPermission.school => '以你的身份访问 ${permissionName(need)}',
  AppPermission.notify => '发送通知',
  AppPermission.ai => '使用你设置的模型',
  AppPermission.mailManage => '整理邮件',
  AppPermission.location => '使用你的位置',
  _ when need.range.contains(PermissionNeed.add) =>
    '${need.range.length > 1 ? '读取和添加' : '添加'}${permissionName(need)}',
  _ => '读取${permissionName(need)}',
};

/// 范围怎么写；没有要写的为空。
String? permissionRange(PermissionNeed need) {
  switch (need.permission) {
    case AppPermission.sms:
      if (need.range.isEmpty) return null;
      return need.range.contains(PermissionNeed.everything)
          ? '全部短信'
          : '含${need.range.map((w) => '「$w」').join()}的短信';
    case AppPermission.mail:
      if (need.range.isEmpty) return null;
      List<String> words(String key) => [for (final r in need.range) if (r.startsWith(key)) '「${r.substring(key.length)}」'];
      final from = words('from='), title = words('title=');
      final which = need.range.contains(PermissionNeed.inbox) || (from.isEmpty && title.isEmpty)
          ? '收件箱的全部邮件'
          : '${[if (from.isNotEmpty) '发件人含${from.join()}', if (title.isNotEmpty) '标题含${title.join()}'].join('或')}的邮件';
      return '$which，${need.range.contains(PermissionNeed.mailBody) ? '标题与正文' : '标题'}';
    case AppPermission.school:
      return '登录后可查看和提交的内容';
    case AppPermission.location:
      if (need.range.isEmpty) return null;
      return need.range.contains(PermissionNeed.coordinates) ? '精确坐标' : '所在的楼，与校内各处的距离';
    case AppPermission.me:
      return '姓名、学号与院系';
    default:
      final names = [for (final e in rangeNames.entries) if (need.range.contains(e.key)) e.value];
      return names.isEmpty ? null : names.join('、');
  }
}

/// 读短信、邮件、位置、对话的应用还会把东西发到哪里：允许之前要看得到。两样都没有的为空。
String? permissionNetwork(MiniAppManifest app, AppPermission p) {
  if (!const {AppPermission.sms, AppPermission.mail, AppPermission.location, AppPermission.conversations}.contains(p)) return null;
  final hosts = {
    for (final s in app.scopes)
      if (s.startsWith('net:') || s.startsWith('school:')) s.substring(s.indexOf(':') + 1),
  }.toList()..sort();
  final model = app.purposes.containsKey(AppPermission.ai) || app.scopes.contains('ai');
  if (hosts.isEmpty && !model) return null;
  return [
    if (hosts.isNotEmpty) '会访问 ${hosts.join('、')}',
    if (model) '会使用你设置的模型',
  ].join('，');
}

/// 应用页上一项权限一行：读取与整理邮件合成一行。返回要列的与右边写的状态。
List<(AppNeed, String)> permissionRows(List<AppNeed> needs) {
  final manage = needs.where((n) => n.need.permission == AppPermission.mailManage).firstOrNull;
  return [
    for (final n in needs)
      if (n.need.permission == AppPermission.mail && manage != null)
        (
          n,
          n.level == manage.level
              ? permissionStatus(n)
              : n.allowed && manage.allowed
              ? '允许'
              : n.allowed || manage.allowed
              ? '部分允许'
              : permissionStatus(n),
        )
      else if (n.need.permission != AppPermission.mailManage)
        (n, permissionStatus(n)),
  ];
}

/// [PermissionNeed.range] 里的名字怎么叫。
const rangeNames = {
  'mark': '标为已读、加星标',
  'move': '归档和移动',
  'trash': '移到「已删除」',
  'timetable': '课表',
  'exams': '考试安排',
  'events': '课程、考试、会议与个人日程',
  'agenda': '课程、考试、预约与自己添加的日程',
  'todos': '未完成与已完成的待办',
  'homework': '课程作业',
  'courseware': '课件',
  'grades': '成绩',
  'credits': '学分进度',
  'chats': '以前问过的话与 Remi 的回答',
  'balance': '校园卡余额与状态',
  'power': '宿舍电量',
  'trades': '校园卡流水',
  'finance': '缴费与发放',
  'bookings': '空间预约',
  'applications': '办事大厅申请',
  'repairs': '报修',
  'visitors': '访客预约',
  'activities': '参加过的活动',
  'evaluation': '评教',
};
