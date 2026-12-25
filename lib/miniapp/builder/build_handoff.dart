/// 制作应用的交接：文件都在 /app 里，摘要只写用户的要求与进度，另附文件列表和最近改过的几个文件。
library;

import '../../agent/handoff.dart';
import '../../agent/system_reminder.dart';
import '../../agent/tools/todo.dart';
import '../../plugins/kernel.dart';
import 'tools.dart';

/// 重新附上的最近改过的文件：至多几个、内容合计至多多少字。
const restoredFiles = 5;
const restoredChars = 24000;

final buildHandoffPrompt = systemReminder('''
过程太长了，要压缩。这一次不要调用工具，也不要回答用户，只把到目前为止的过程写成一份摘要：后面会用它代替上面的原文，再附上步骤清单与最近改过的文件。

摘要保留四类内容：
1. 用户的要求与回答：原话照抄，包括问了什么、用户怎么答的。
2. 已经定下的做法：应用的 id 与名字、用到的能力与权限、数据怎么存、有哪些页面。
3. 进度：写过、改过哪些文件（只写路径和改了什么，不抄代码）、最近一次 rucgo check 的结论、交付过第几版。
4. 还没解决的问题：检查或试运行报的错、用户提了还没做的改动。

已有 <handoff> 时，那是更早的摘要，其中的内容照样并入这四类，不要丢。

不保留文件内容和命令的完整输出：文件都还在 /app 里，随时能读。

用中文，按上面四类各写一个小标题，下面分条，每条一句；哪一类没有就写「无」。只输出摘要本身。''');

class BuildHandoffPlugin extends Plugin {
  BuildHandoffPlugin(this.tools, {required this.steps});

  final BuildTools tools;
  final List<WorkStep> Function() steps;

  @override
  String get id => 'remi.handoff.build';

  @override
  Trust get trust => Trust.builtin;

  @override
  void setup(PluginScope scope) => scope
    ..provideSync(agentHandoffPrompt, (_) => buildHandoffPrompt)
    ..contribute(agentHandoffState, (_) => [stepsHandoff(steps), HandoffState('files', () async => _files())]);

  /// /app 里的文件，与最近改过的至多 [restoredFiles] 个文件的内容（太长的只给路径）。
  String _files() {
    final files = tools.draftFiles;
    final restored = <String>[];
    final pathsOnly = <String>[];
    var room = restoredChars;
    for (final f in tools.recentFiles.take(restoredFiles)) {
      if (f.content.length <= room) {
        room -= f.content.length;
        restored.add('<file path="/app/${f.path}">\n${f.content}\n</file>');
      } else {
        pathsOnly.add('/app/${f.path}');
      }
    }
    return [
      '<current_state>',
      '/app 里的文件：${files.isEmpty ? '（空）' : files.join('、')}',
      if (restored.isNotEmpty) ...['最近改过的文件（现在的内容）：', ...restored],
      if (pathsOnly.isNotEmpty) '最近改过、太长没附上的：${pathsOnly.join('、')}（要改先 read）',
      '</current_state>',
    ].join('\n');
  }
}
