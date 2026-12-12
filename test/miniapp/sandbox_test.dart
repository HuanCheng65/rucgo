// 试跑的存储：应用的数据在几次试跑之间留着；SDK 记「发过哪些通知」这类的不留（试跑时
// 通知是拦下的，留着下一次会以为真发过）。
import 'package:flutter_test/flutter_test.dart';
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
}
