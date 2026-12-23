/// 提示与工具名单的接法，单独一个文件：拿旧版对比时只换这一个，题目、数据和判分都不动。
library;

import 'package:rucgo/agent/chat.dart';
import 'package:rucgo/agent/memory.dart';
import 'package:rucgo/agent/opening.dart';
import 'package:rucgo/agent/prompt.dart';
import 'package:rucgo/agent/terms.dart';
import 'package:rucgo/plugins/builtin/memory_plugin.dart';
import 'package:rucgo/systems/graduate/timetable.dart' show Term;
import 'package:rucgo/systems/portal/identity.dart';

const evalFeatures = {'booking': '空间预约', 'evaluation': '评教', 'finance': '缴费与发放'};

String evalSystem() => systemPrompt(memory: true, features: evalFeatures);

const _term = CurrentTerm(term: Term(code: '20261', name: '2026-2027学年 第一学期'), code: '2026-2027-1', week: 13);

/// 一段对话里各条用户消息的写法，照 `state/assistant.dart`：资料头一条写全，之后只写变化。
class EvalMessages {
  final _told = ToldOpening();

  ({List<OpeningBlock> opening, List<String> updates}) _next(List<MemoryEntry> memories) => _told.next([
        contextBlock(level: StudyLevel.graduate, organization: '信息学院', term: _term, places: const {'宿舍': '品园3楼'}),
        memoryBlock(memories),
      ]);

  String user(String text, {required DateTime now, required List<MemoryEntry> memories}) {
    final (:opening, :updates) = _next(memories);
    return userMessage(now: now, week: 13, opening: opening, updates: updates, text: text);
  }

  /// 用户回答了 ask_user。
  String answer(String text, {required DateTime now, required List<MemoryEntry> memories}) {
    final (:opening, :updates) = _next(memories);
    assert(opening.isEmpty);
    return encodeToolResult({
      'answer': text,
      'now': nowText(now, week: 13),
      if (updates.isNotEmpty) 'updates': updates,
    });
  }
}
