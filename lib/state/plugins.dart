/// 插件内核与 App 自带插件（技术验证）。
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../plugins/agent_services.dart';
import '../plugins/builtin/memory_plugin.dart';
import '../plugins/js_plugin.dart';
import '../plugins/kernel.dart';
import '../plugins/points.dart';
import 'assistant.dart' show assistantMemoryProvider;
import 'chat_history.dart';

/// 全 App 一个内核。App 自带的插件（提示、记忆）在建内核时就装上：它们的 setup 是同步的，
/// 第一帧就生效。
final pluginKernelProvider = Provider<Kernel>((ref) {
  final kernel = Kernel();
  unawaited(kernel.install(ref.read(basePromptPluginProvider)));
  // 记忆插件跟着身份换：旧实例撤掉，装新的。
  ref.listen(
    memoryPluginProvider,
    (prev, next) async {
      if (prev != null) await kernel.uninstall(prev.id);
      await kernel.install(next);
    },
    // 没有存储（只测某个页面时）就不装记忆插件。
    onError: (_, _) {},
    fireImmediately: true,
  );
  return kernel;
});

/// 内核每变一次（装、撤插件，插件改了自己的设置）加一。包过的界面看它重建。
final pluginGenerationProvider = NotifierProvider<_Generation, int>(_Generation.new);

class _Generation extends Notifier<int> {
  @override
  int build() {
    final kernel = ref.watch(pluginKernelProvider);
    // 内核可能在 build 里被改（插件出错停用），通知放到之后。
    void changed() => scheduleMicrotask(() {
      if (ref.mounted) state = kernel.generation;
    });
    kernel.addChangeListener(changed);
    ref.onDispose(() => kernel.removeChangeListener(changed));
    return kernel.generation;
  }
}

final basePromptPluginProvider = Provider<BasePromptPlugin>((ref) => BasePromptPlugin());

/// 记忆插件：存储与对话记录跟着身份走，换身份时整个重建。
final memoryPluginProvider = Provider<MemoryPlugin>(
  (ref) => MemoryPlugin(store: ref.watch(assistantMemoryProvider), log: ref.watch(chatStoreProvider)),
);

/// 拿到装好内置服务的内核，并按设置开关记忆。
Future<Kernel> readyKernel(Ref ref, {required bool memory}) async {
  final kernel = ref.read(pluginKernelProvider);
  ref.read(memoryPluginProvider).setEnabled(memory);
  return kernel;
}

/// 慢 JS 插件共用的后台。
final jsHostProvider = Provider<JsHost>((ref) {
  final host = JsHost();
  ref.onDispose(host.dispose);
  return host;
});

/// 调试页「插件试验」用的示例 JS 插件：课表上早八的课标出来。
const demoTimetablePluginSource = r'''
const early = (p) => p.fromPeriod <= 2;

// 周网格的一块：地方小，只在底下加一个小标签。
wrap('timetable.block@1', (props, Original) =>
  early(props)
    ? h('Stack', { dir: 'column', gap: 'xs' }, h(Original, { flex: 1 }), h('Badge', { text: '早八', tone: 'warning' }))
    : h(Original));

// 按天看的一节：下面加一行提醒。
wrap('timetable.lesson@1', (props, Original) =>
  early(props)
    ? h('Stack', { dir: 'column', gap: 's' },
        h(Original),
        h('Box', { bg: 'surface', radius: 'card', pad: 'l' },
          h('Stack', { dir: 'row', gap: 's', align: 'center' },
            h('Icon', { name: 'alarm', tone: 'warning', size: 18 }),
            h('Text', { text: '早八，' + (props.room ? '去' + props.room + '，' : '') + '记得早点出门', role: 'bodyMedium' }))))
    : h(Original));
''';

final demoTimetablePluginProvider = Provider<JsPlugin>(
  (ref) => JsPlugin(
    id: 'demo.early-class',
    source: demoTimetablePluginSource,
    codecs: const {},
    wraps: {timetableBlock.name, timetableLesson.name},
    host: ref.watch(jsHostProvider),
  ),
);
