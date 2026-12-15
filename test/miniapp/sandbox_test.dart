// 试跑的存储：应用的数据在几次试跑之间留着；SDK 记「发过哪些通知」这类的不留（试跑时
// 通知是拦下的，留着下一次会以为真发过）。
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/capabilities/capability.dart';
import 'package:rucgo/capabilities/registry.dart';
import 'package:rucgo/miniapp/studio/sandbox.dart';

void main() {
  test('应用数据留着，通知、磁贴、对外数据的记录不留', () async {
    final sandbox = StudioSandbox(CapabilityRegistry(const []), appId: 'todo');
    await sandbox.call('store.set@1', {'key': 'todos', 'value': [1]});
    await sandbox.call('store.set@1', {'key': r'$notify', 'value': {'a': 'x'}});
    await sandbox.call('store.set@1', {'key': r'$tile', 'value': {'sig': 'y'}});
    expect(await sandbox.call('store.get@1', {'key': 'todos'}), [1]);
    expect(await sandbox.call('store.get@1', {'key': r'$notify'}), isNull);
    expect(await sandbox.call('store.keys@1', null), ['todos']);
  });

  test('fetch 不联网：浏览器里录到过同一个请求的用录下的回应，没录到的拒绝', () async {
    final sandbox = StudioSandbox(CapabilityRegistry(const []), appId: 'grades');
    final asked = <(String, String, String?)>[];
    sandbox.replay = (method, url, body) {
      asked.add((method, url, body));
      return url.endsWith('/list') ? {'status': 200, 'text': '[]'} : null;
    };
    final r = await sandbox.call('net.fetch@1', {
      'url': 'https://jw.ruc.edu.cn/list',
      'method': 'post',
      'body': base64Encode(utf8.encode('term=1')),
    });
    expect(r, {'status': 200, 'text': '[]'});
    expect(asked.single, ('POST', 'https://jw.ruc.edu.cn/list', 'term=1'));
    expect(sandbox.blocked.single, contains('录下的回应'));
    await expectLater(
      sandbox.call('net.fetch@1', {'url': 'https://jw.ruc.edu.cn/other'}),
      throwsA(isA<CapabilityError>().having((e) => e.message, 'message', contains('rucgo web'))),
    );
  });
}
