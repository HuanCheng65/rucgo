// 制作时浏览器里可能改东西的一步（点、回车、运行脚本）走自动模式的授权关：没通过退回给
// 模型，原样再要时等用户在制作页上确认。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/authorization.dart';
import 'package:rucgo/agent/chat.dart';
import 'package:rucgo/agent/intent_check.dart';
import 'package:rucgo/capabilities/registry.dart';
import 'package:rucgo/miniapp/browser/web_devtool.dart';
import 'package:rucgo/miniapp/builder/build_job.dart';
import 'package:rucgo/miniapp/user_apps.dart';

class _Checker implements CheckModel {
  _Checker(this.replies);

  final List<String> replies;
  final asked = <String>[];

  @override
  Future<String> answer(List<ChatMessage> messages, {required int maxTokens}) async {
    asked.add(messages.first.content);
    return replies.removeAt(0);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('核对没通过退回给模型；原样再要时等用户确认', () async {
    final tmp = Directory.systemTemp.createTempSync('webgate');
    addTearDown(() => tmp.deleteSync(recursive: true));
    UserApps.useRoot(Directory('${tmp.path}/miniapps'));
    final model = _Checker(['否', '理由：用户只要看成绩\n改法：别点退课\n结论：否']);
    final jobs = BuildJobs(
      CapabilityRegistry(const []),
      (project, appId, thread) => throw UnimplementedError(),
      authorization: (record) async => AuthSession(
        record: record,
        store: MemoryAuthStore(),
        connect: (_) => model, defaultModel: () => 'm', scene: CheckScene.builder,
        now: DateTime.now,
      ),
    );
    final job = await jobs.create(hint: '成绩');
    addTearDown(job.dispose);
    const intent = WebAction(intent: '点击「退课」（button），网页：jw.ruc.edu.cn/xk', verb: '点击', title: '点击「退课」');

    final no = await job.allow(intent);
    expect(no, contains('用户只要看成绩'));
    expect(no, contains('改法：别点退课'));
    expect(model.asked.first, contains('写应用的模型'), reason: '用写应用那一处的核对提示');

    // 没说新的话又要同一步：交给用户。
    final pending = job.allow(intent);
    await Future<void>.delayed(Duration.zero);
    expect(job.confirming?.action, same(intent));
    job.confirming!.answer(true);
    expect(await pending, isNull);
    expect(job.confirming, isNull);

    // 再来一次（这回核对出错），用户不允许。
    model.replies.add('嗯');
    final again = job.allow(
      const WebAction(intent: '点击「保存」（button），网页：jw.ruc.edu.cn/xk', verb: '点击', title: '点击「保存」'),
    );
    await Future<void>.delayed(Duration.zero);
    job.confirming!.answer(false);
    expect(await again, contains('用户没有允许'));
  });
}
