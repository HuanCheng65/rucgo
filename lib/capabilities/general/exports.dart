/// 迷你应用的对外接口（view / action）在能力层的那一半。
///
/// - app.publish：应用交它公开的数据（每跑完一步、数据变了才交）。存成文件，读的时候
///   不用把那个应用跑起来。
/// - app.read：读别的应用公开的数据。调用方要在清单里声明 `app:<编号>` 并经用户同意。
/// - app.action：调别的应用公开的动作。App 把那个应用叫起来（不出界面）跑。改了别处
///   东西的（consequence 是 write）先让用户确认。
library;

import 'dart:convert';
import 'dart:io';

import '../capability.dart';

/// 各应用公开数据的文件。
class ExportStore {
  ExportStore(this._root);

  final Future<Directory> Function() _root;

  static String _safe(String id) => id.replaceAll(RegExp(r'[^A-Za-z0-9_.-]'), '_');

  Future<File> _file(String caller) async {
    final dir = Directory('${(await _root()).path}/exports');
    await dir.create(recursive: true);
    return File('${dir.path}/${_safe(caller)}.json');
  }

  /// 这个应用公开的全部数据：名字对值。没交过是空的。
  Future<Map<String, Object?>> read(String caller) async {
    final file = await _file(caller);
    if (!file.existsSync()) return const {};
    try {
      return switch (jsonDecode(await file.readAsString())) {
        {'views': final Map<String, Object?> views} => views,
        _ => const {},
      };
    } on FormatException {
      return const {};
    }
  }

  Future<void> write(String caller, Map<String, Object?> views) async {
    final file = await _file(caller);
    // 同一个应用可能连着交两次：各写各的临时文件，后改名的为准。
    final tmp = File('${file.path}.${DateTime.now().microsecondsSinceEpoch}.tmp');
    await tmp.writeAsString(jsonEncode({'views': views, 'at': DateTime.now().toIso8601String()}), flush: true);
    await tmp.rename(file.path);
  }
}

/// 一个应用对外公开的动作：名字、说明、后果（来自它的清单）。
typedef ExportedAction = ({String describe, String consequence});

/// App 这一侧：查某个应用公开了哪些动作，叫它跑一个。
abstract interface class AppActions {
  /// 应用 [app]（不带 `app:` 前缀）公开的动作。没有这个应用返回 null。
  Future<Map<String, ExportedAction>?> actionsOf(String app);

  /// 叫 [app] 跑动作 [name]，等它做完。没做成抛 [AppActionFailed]。
  ///
  /// `known` 为假的是以前做的应用：只知道交给了它，不知道做成没有。
  Future<({bool known, Object? result})> run(String app, String name, Object? input);
}

/// 应用没做成它公开的动作，[message] 是它写的原因。
class AppActionFailed implements Exception {
  const AppActionFailed(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 一个应用 [caller] 能不能用应用 [app]：要声明 `app:<编号>`。
void _mayUse(CapabilityCaller caller, String app) {
  if (!caller.scopes.contains('app:$app')) {
    throw CapabilityError(CapabilityError.denied, '没有声明用应用 $app（清单里写 app:$app）');
  }
}

List<Capability> exportCapabilities(ExportStore store, AppActions actions) => [
      Capability(
        name: 'app.publish',
        version: 1,
        consequence: Consequence.local,
        scope: 'store',
        description: '交这个应用公开的数据：views 是名字对值。',
        run: (caller, args) async {
          final views = args.need<Map<String, Object?>>('views');
          if (jsonEncode(views).length > 256 * 1024) {
            throw const CapabilityError(CapabilityError.limited, '公开的数据太大了');
          }
          await store.write(caller.id, views);
          return null;
        },
      ),
      Capability(
        name: 'app.read',
        version: 1,
        consequence: Consequence.read,
        scope: 'apps',
        description: '读应用 app 公开的数据 name。',
        run: (caller, args) async {
          final app = args.need<String>('app');
          _mayUse(caller, app);
          final views = await store.read('app:$app');
          return views[args.need<String>('name')];
        },
      ),
      Capability(
        name: 'app.action',
        version: 1,
        consequence: Consequence.local,
        scope: 'apps',
        description: '调应用 app 公开的动作 name，参数是 input，返回它的结果。没做成报 failed，message 是那个应用写的原因。',
        run: (caller, args) async {
          final app = args.need<String>('app');
          final name = args.need<String>('name');
          _mayUse(caller, app);
          final list = await actions.actionsOf(app);
          if (list == null) throw CapabilityError(CapabilityError.notAvailable, '没有应用 $app');
          final action = list[name];
          if (action == null) throw CapabilityError(CapabilityError.invalid, '应用 $app 没有公开动作 $name');
          if (action.consequence == 'write' && !await caller.confirm(_self, action.describe)) {
            throw const CapabilityError(CapabilityError.declined, '用户没有同意');
          }
          try {
            return (await actions.run(app, name, args['input'])).result;
          } on AppActionFailed catch (e) {
            throw CapabilityError(CapabilityError.failed, e.message);
          }
        },
      ),
    ];

/// 确认卡上用的「这一项能力」：调别的应用的动作。
final _self = Capability(
  name: 'app.action',
  version: 1,
  consequence: Consequence.irreversible,
  scope: 'apps',
  description: '调别的应用公开的动作',
  run: (_, _) async => null,
);
