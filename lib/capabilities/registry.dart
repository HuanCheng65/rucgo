/// 能力目录：每个能力一条，按名字与版本查找，调用前核对权限、后果与确认。
library;

import 'capability.dart';

class CapabilityRegistry {
  CapabilityRegistry(Iterable<Capability> capabilities, {this.retired = const {}}) {
    for (final c in capabilities) {
      final versions = _byName.putIfAbsent(c.name, () => {});
      assert(!versions.containsKey(c.version), '${c.id} 登记了两次');
      versions[c.version] = c;
    }
  }

  final _byName = <String, Map<int, Capability>>{};
  /// 已下线的 `名字@版本`。
  final Set<String> retired;

  Iterable<Capability> get all => _byName.values.expand((v) => v.values);

  /// 按 `名字@版本` 查。不写版本取最新的那个（只给调试与 Remi 用，应用要写版本）。
  Capability lookup(String id) {
    final at = id.lastIndexOf('@');
    final name = at < 0 ? id : id.substring(0, at);
    final versions = _byName[name];
    if (retired.contains(id)) throw CapabilityError(CapabilityError.retired, id);
    if (versions == null || versions.isEmpty) throw CapabilityError(CapabilityError.invalid, '没有能力 $name');
    if (at < 0) return versions[versions.keys.reduce((a, b) => a > b ? a : b)]!;
    final version = int.tryParse(id.substring(at + 1));
    return versions[version] ?? (throw CapabilityError(CapabilityError.invalid, '没有能力 $id'));
  }

  /// 调一个能力。参数必须是 JSON 对象（或不给）。
  Future<Object?> call(String id, Object? args, CapabilityCaller caller) async {
    final capability = lookup(id);
    if (capability.consequence == Consequence.forbidden) {
      throw CapabilityError(CapabilityError.denied, '${capability.name} 不对外开放');
    }
    // 权限为空的（clock.wake）人人能调。
    if (capability.scope.isNotEmpty && !caller.scopes.contains(capability.scope)) {
      throw CapabilityError(CapabilityError.denied, '没有声明权限 ${capability.scope}');
    }
    final map = switch (args) {
      null => <String, Object?>{},
      final Map<String, Object?> m => m,
      final Map<Object?, Object?> m => m.cast<String, Object?>(),
      _ => throw CapabilityError(CapabilityError.invalid, '参数要是一个对象'),
    };
    if (capability.consequence.needsConfirm) {
      final summary = await capability.summarize?.call(map) ?? capability.description;
      if (!await caller.confirm(capability, summary)) throw const CapabilityError(CapabilityError.declined);
    }
    return capability.run(caller, map);
  }
}
