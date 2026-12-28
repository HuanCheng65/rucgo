/// 助手的授权设置：办理方式、始终允许的规则、核对模型，以及确认过的须知与声明、提交
/// 过的事项。都存在本机设置里，见 `agent/authorization.dart`。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../agent/authorization.dart';
import 'dependencies.dart';

/// 存在设置里的几项。
abstract final class AuthKeys {
  static const mode = 'assistant.auth.mode';
  static const rules = 'assistant.auth.rules';
  static const checkModel = 'assistant.auth.checkModel';
  static const declarations = 'assistant.auth.declarations';
  static const submitted = 'assistant.auth.submitted';

  static const all = {mode, rules, checkModel, declarations, submitted};
}

/// 退出登录时清掉这个人的同意：始终允许的规则、确认过的声明、提交过的事项。办理方式与
/// 核对模型是偏好，留着。
Future<void> forgetAuthorization(SharedPreferencesWithCache prefs) async {
  for (final key in const [AuthKeys.rules, AuthKeys.declarations, AuthKeys.submitted]) {
    await prefs.remove(key);
  }
}

final authSettingsProvider =
    AsyncNotifierProvider<AuthSettingsNotifier, AuthSettings>(AuthSettingsNotifier.new, name: 'authSettings');

class AuthSettingsNotifier extends AsyncNotifier<AuthSettings> {
  @override
  Future<AuthSettings> build() async {
    final prefs = ref.watch(preferencesProvider);
    final mode = prefs.getString(AuthKeys.mode);
    List<Object?> list(String key) => switch (prefs.getString(key)) {
          null => const [],
          final text => jsonDecode(text) as List<Object?>,
        };
    return AuthSettings(
      mode: mode == null
          ? AuthMode.auto
          : AuthMode.values.firstWhere((m) => m.name == mode,
              orElse: () => throw StateError('存的办理方式是「$mode」，不认得')),
      rules: [for (final r in list(AuthKeys.rules)) AllowRule.fromJson(r as Map<String, dynamic>)],
      checkModel: prefs.getString(AuthKeys.checkModel),
      declarations: [
        for (final d in list(AuthKeys.declarations)) DeclarationRecord.fromJson(d as Map<String, dynamic>),
      ],
      submitted: {for (final id in list(AuthKeys.submitted)) id as int},
    );
  }

  Future<void> _save(AuthSettings settings) async {
    await persist(settings);
    state = AsyncData(settings);
  }

  /// 写进本机设置。测试里换成不写的。
  Future<void> persist(AuthSettings settings) async {
    final prefs = ref.read(preferencesProvider);
    await prefs.setString(AuthKeys.mode, settings.mode.name);
    await prefs.setString(AuthKeys.rules, jsonEncode([for (final r in settings.rules) r.toJson()]));
    if (settings.checkModel case final String model) {
      await prefs.setString(AuthKeys.checkModel, model);
    } else {
      await prefs.remove(AuthKeys.checkModel);
    }
    await prefs.setString(AuthKeys.declarations, jsonEncode([for (final d in settings.declarations) d.toJson()]));
    await prefs.setString(AuthKeys.submitted, jsonEncode(settings.submitted.toList()..sort()));
  }

  Future<AuthSettings> _current() => future;

  AuthSettings _with(
    AuthSettings s, {
    AuthMode? mode,
    List<AllowRule>? rules,
    String? Function()? checkModel,
    List<DeclarationRecord>? declarations,
    Set<int>? submitted,
  }) =>
      AuthSettings(
        mode: mode ?? s.mode,
        rules: rules ?? s.rules,
        checkModel: checkModel == null ? s.checkModel : checkModel(),
        declarations: declarations ?? s.declarations,
        submitted: submitted ?? s.submitted,
      );

  Future<void> setMode(AuthMode mode) async => _save(_with(await _current(), mode: mode));

  /// 核对模型；为空是「与助手相同」。
  Future<void> setCheckModel(String? model) async => _save(_with(await _current(), checkModel: () => model));

  Future<void> addRule(AllowScope scope) async {
    final s = await _current();
    await _save(_with(s, rules: [
      for (final r in s.rules)
        if (!r.covers(scope)) r,
      AllowRule(scope: scope, added: DateTime.now()),
    ]));
  }

  /// 移除几条规则（设置页上一行可能合着同一类操作的几处）。
  Future<void> removeRules(Iterable<AllowRule> rules) async {
    final s = await _current();
    final gone = {for (final r in rules) r.scope};
    await _save(_with(s, rules: [for (final r in s.rules) if (!gone.contains(r.scope)) r]));
  }

  /// 把刚移除的几条原样放回去。
  Future<void> restoreRules(Iterable<AllowRule> rules) async {
    final s = await _current();
    final back = {for (final r in rules) r.scope};
    await _save(_with(s, rules: [for (final r in s.rules) if (!back.contains(r.scope)) r, ...rules]));
  }

  Future<void> declare(DeclarationRecord record) async {
    final s = await _current();
    await _save(_with(s, declarations: [
      for (final d in s.declarations)
        if (d.matterId != record.matterId) d,
      record,
    ]));
  }

  /// 移除一个事项确认过的须知与声明：下次提交前要重新确认。
  Future<void> removeDeclaration(int matterId) async {
    final s = await _current();
    await _save(_with(s, declarations: [for (final d in s.declarations) if (d.matterId != matterId) d]));
  }

  Future<void> markSubmitted(int matterId) async {
    final s = await _current();
    if (s.submitted.contains(matterId)) return;
    await _save(_with(s, submitted: {...s.submitted, matterId}));
  }
}

/// 后台跑自动任务时用的那一份（手上只有容器，没有 Ref）。
final authStoreProvider = Provider<AuthStore>(ProviderAuthStore.new, name: 'authStore');

/// 对话与工具用的那一份：读写都经 [authSettingsProvider]，设置页同时看得到变化。
class ProviderAuthStore implements AuthStore {
  ProviderAuthStore(this._ref);

  final Ref _ref;

  AuthSettingsNotifier get _notifier => _ref.read(authSettingsProvider.notifier);

  @override
  Future<AuthSettings> read() => _ref.read(authSettingsProvider.future);

  @override
  Future<void> addRule(AllowScope scope) => _notifier.addRule(scope);

  @override
  Future<void> declare(DeclarationRecord record) => _notifier.declare(record);

  @override
  Future<void> markSubmitted(int matterId) => _notifier.markSubmitted(matterId);
}

/// 授权判断的调试日志存在哪，在 `AppServices` 里按应用数据目录给。测试里换成内存里的。
final authLogProvider = Provider<AuthLog>(
  (ref) => throw UnimplementedError('authLogProvider 要在 AppServices 里给'),
  name: 'authLog',
);

/// 每次判断一行 JSON，追加到一个文件里。只在本机，排查「为什么被拦」时看。
class FileAuthLog implements AuthLog {
  FileAuthLog(this.file);

  final File file;

  Future<void> _tail = Future.value();

  @override
  void record(AuthLogEntry entry) {
    // 一个接一个地写，免得同一轮里并行的几步交错写坏一行。写不进去不挡办事，但也
    // 不吞掉：交给 Zone 的错误处理报出来。
    _tail = _tail.then((_) async {
      await file.parent.create(recursive: true);
      await file.writeAsString('${jsonEncode(maskNumbers(entry.toJson()))}\n', mode: FileMode.append, flush: true);
    });
  }

  /// 导出用的一份：每行再打一遍码，写进 [into]。这一版以前写下的行落盘时没打码。
  /// 还没有日志为 null。
  Future<File?> exportMasked(Directory into) async {
    await _tail;
    if (!await file.exists()) return null;
    final lines = await file.readAsLines();
    final out = File('${into.path}/auth_log.jsonl');
    await out.writeAsString(lines.map((l) => '${maskNumbersIn(l)}\n').join(), flush: true);
    return out;
  }

  @override
  Future<void> clear() async {
    final pending = _tail;
    _tail = pending.then((_) async {
      if (await file.exists()) await file.delete();
    });
    await _tail;
  }
}

/// 落盘前把手机号、身份证号打码，只留末四位：这份日志会导出来发给开发者，申请表各栏
/// 与访客信息写在这一步的话里（[AuthLogEntry.intent]）。
Map<String, Object?> maskNumbers(Map<String, Object?> json) => {
      for (final MapEntry(:key, :value) in json.entries) key: value is String ? maskNumbersIn(value) : value,
    };

final _idNumber = RegExp(r'(?<![0-9])[0-9]{17}[0-9Xx](?![0-9])');
final _phone = RegExp(r'(?<![0-9])1[3-9][0-9]{9}(?![0-9])');

String maskNumbersIn(String text) => text
    .replaceAllMapped(_idNumber, (m) => '${'*' * 14}${m[0]!.substring(14)}')
    .replaceAllMapped(_phone, (m) => '${'*' * 7}${m[0]!.substring(7)}');

class MemoryAuthLog implements AuthLog {
  final entries = <AuthLogEntry>[];

  @override
  void record(AuthLogEntry entry) => entries.add(entry);

  @override
  Future<void> clear() async => entries.clear();
}
