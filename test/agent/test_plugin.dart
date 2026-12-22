import 'package:rucgo/plugins/kernel.dart';

/// 一个 setup 函数就是一个插件。
class TestPlugin extends Plugin {
  TestPlugin(this.id, this._setup, {this.trust = Trust.builtin, this.grants = const Grants()});

  @override
  final String id;
  @override
  final Trust trust;
  @override
  final Grants grants;
  final void Function(PluginScope scope) _setup;

  @override
  void setup(PluginScope scope) => _setup(scope);
}
