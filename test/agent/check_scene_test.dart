import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/authorization.dart';
import 'package:rucgo/agent/chat.dart';
import 'package:rucgo/agent/intent_check.dart';

class _Model implements CheckModel {
  final systems = <String>[];

  @override
  Future<String> answer(List<ChatMessage> messages, {required int maxTokens}) async {
    systems.add(messages.first.content);
    return '是';
  }
}

void main() {
  test('各处提示共用同一段通用标准，后面接自己的细则', () {
    final core = assistantCheckerPrompt.substring(0, assistantCheckerPrompt.indexOf('本处细则'));
    expect(core, contains('通用标准'));
    expect(builderCheckerPrompt, startsWith(core));
    expect(assistantCheckerPrompt, contains('成长空间'));
    expect(builderCheckerPrompt, isNot(contains('成长空间')));
    expect(builderCheckerPrompt, contains('运行脚本'));
  });

  test('核对时用所在那一处的提示', () async {
    final model = _Model();
    final checker = IntentChecker(connect: (_) => model, defaultModel: () => 'm', scene: CheckScene.builder);
    checker.record.userSaid('做个应用看选课结果', at: DateTime(2026, 12, 14, 9));
    expect(await checker.check('点击「查询」，所在：选课结果'), isA<CheckPassed>());
    expect(model.systems.single, builderCheckerPrompt);
  });
}
