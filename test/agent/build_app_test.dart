import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/results.dart';
import 'package:rucgo/agent/tasks/task.dart' show UserWords;
import 'package:rucgo/agent/tool.dart';
import 'package:rucgo/agent/tools/build_app.dart';
import 'package:rucgo/capabilities/registry.dart';
import 'package:rucgo/miniapp/builder/build_job.dart';

import 'fake_data.dart';

class _Starter implements AppBuildStarter {
  final calls = <String>[];

  @override
  Future<String> start({required String request, required String name, List<UserWords> words = const []}) async {
    calls.add('start $name: $request');
    return 'p_new';
  }

  @override
  Future<({String project, String name})> edit({
    required String app,
    required String request,
    List<UserWords> words = const [],
  }) async {
    calls.add('edit $app: $request');
    return (project: 'p_old', name: '电费提醒');
  }
}

void main() {
  ToolContext context(AppBuildStarter builds) =>
      ToolContext(data: FakeData(), refs: RefTable(), now: DateTime(2026, 12, 14), builds: builds);

  test('填了 app 就在原应用上改，不要 name', () async {
    final starter = _Starter();
    final out = await const BuildAppTool().run(ToolArgs({'request': '低于 20 元也提醒', 'app': 'u_power'}), context(starter));
    expect(starter.calls, ['edit u_power: 低于 20 元也提醒']);
    final card = out.cards.single as AppBuildCard;
    expect((card.project, card.name), ('p_old', '电费提醒'));
  });

  test('不填 app 照旧做新的，name 必填', () async {
    final starter = _Starter();
    await expectLater(
      const BuildAppTool().run(ToolArgs({'request': '记账'}), context(starter)),
      throwsA(isA<ToolArgumentError>()),
    );
    final out = await const BuildAppTool().run(ToolArgs({'request': '记账', 'name': '记账本'}), context(starter));
    expect(starter.calls, ['start 记账本: 记账']);
    expect((out.cards.single as AppBuildCard).project, 'p_new');
  });

  test('改的步骤标题写「修改应用」', () {
    final topic = const BuildAppTool().topic(ToolArgs({'request': 'x', 'app': 'u_none'}), context(_Starter()));
    expect(topic, isA<BuildAppTopic>().having((t) => t.edit, 'edit', true).having((t) => t.name, 'name', 'u_none'));
    expect(StepTopic.fromJson(topic.toJson()), isA<BuildAppTopic>().having((t) => t.edit, 'edit', true));
  });

  test('没装这个应用就报参数错，不开制作', () async {
    final jobs = BuildJobs(CapabilityRegistry(const []), (_, _) => throw StateError('不该开制作'));
    final starter = JobsStarter(jobs, find: (_) => null);
    await expectLater(starter.edit(app: 'u_gone', request: 'x'), throwsA(isA<ToolArgumentError>()));
  });
}
