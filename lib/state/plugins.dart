/// 插件内核与 App 自带插件（技术验证）。
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../plugins/agent_services.dart';
import '../plugins/builtin/memory_plugin.dart';
import '../plugins/kernel.dart';
import 'assistant.dart' show assistantMemoryProvider;
import 'chat_history.dart';

/// 全 App 一个内核。内置的提示服务在第一次用时装上（见 [readyKernel]）。
final pluginKernelProvider = Provider<Kernel>((ref) => Kernel());

final basePromptPluginProvider = Provider<BasePromptPlugin>((ref) => BasePromptPlugin());

/// 记忆插件：存储与对话记录跟着身份走，换身份时整个重建。
final memoryPluginProvider = Provider<MemoryPlugin>(
  (ref) => MemoryPlugin(store: ref.watch(assistantMemoryProvider), log: ref.watch(chatStoreProvider)),
);

/// 拿到装好内置服务的内核，并按设置开关记忆插件。
///
/// 技术验证里开关跟着每一问的设置走；正式做时应由「插件」设置页的开关直接装、撤。
Future<Kernel> readyKernel(Ref ref, {required bool memory}) async {
  final kernel = ref.read(pluginKernelProvider);
  await kernel.install(ref.read(basePromptPluginProvider));
  final plugin = ref.read(memoryPluginProvider);
  // 换了身份：旧实例撤掉，换新的。
  if (kernel.isActive(plugin.id) && !identical(_installed[kernel], plugin)) await kernel.uninstall(plugin.id);
  await kernel.setEnabled(plugin, memory);
  if (memory) _installed[kernel] = plugin;
  return kernel;
}

final _installed = Expando<MemoryPlugin>();
