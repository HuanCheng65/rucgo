/// plugin.return：应用交回 App 调它的 after / before 的结果（见 lib/plugins/miniapp_plugin.dart）。
///
/// App 把调用交给应用（后台那份，编号 `hook:第几个`），应用跑完处理函数调这个能力交结果。
library;

import '../capability.dart';

/// [answer] 收下第 call 次调用的结果；ok 为假时 value 是出错的说明。
List<Capability> hookCapabilities(void Function(String caller, int call, bool ok, Object? value) answer) => [
  Capability(
    name: 'plugin.return',
    version: 1,
    consequence: Consequence.read,
    scope: '',
    description: '交回 App 调这个应用的 after / before 的结果。',
    run: (caller, args) async {
      answer(caller.id, args.need<int>('call'), args['ok'] == true, args['value']);
      return null;
    },
  ),
];
