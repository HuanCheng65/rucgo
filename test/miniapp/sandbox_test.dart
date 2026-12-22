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

  group('fetch', () {
    late List<(String, Set<String>)> sent;
    late StudioSandbox sandbox;
    late List<(String, String, String?)> asked;

    setUp(() {
      sent = [];
      asked = [];
      sandbox = StudioSandbox(
        CapabilityRegistry([
          Capability(
            name: 'net.fetch',
            version: 1,
            consequence: Consequence.read,
            scope: 'net',
            description: '发请求',
            run: (caller, args) async {
              sent.add(('${args['method'] ?? 'GET'} ${args['url']}', caller.scopes));
              return {'status': 200, 'text': '真的'};
            },
          ),
        ]),
        appId: 'grades',
      );
      sandbox
        ..declared = (() => ['school:jw.ruc.edu.cn'])
        ..replay = (method, url, body) {
          asked.add((method, url, body));
          return url.endsWith('/list')
              ? (
                  response: {'status': 200, 'text': '[]'},
                  headers: {
                    'X-Requested-With': 'XMLHttpRequest',
                    'Content-Type': 'application/x-www-form-urlencoded; charset=UTF-8',
                    'Cookie': 'JSESSIONID=1',
                    'User-Agent': 'Mozilla',
                    'Authorization': 'Bearer abcdefghijk',
                  },
                )
              : null;
        };
    });

    Map<String, Object?> post(String path, {List<List<String>> headers = const []}) => {
          'url': 'https://jw.ruc.edu.cn$path',
          'method': 'post',
          'body': base64Encode(utf8.encode('term=1')),
          'headers': headers,
        };

    test('GET 真的发，带上 app.json 里声明的主机', () async {
      expect(await sandbox.call('net.fetch@1', {'url': 'https://jw.ruc.edu.cn/home'}), {'status': 200, 'text': '真的'});
      expect(sent.single.$1, 'GET https://jw.ruc.edu.cn/home');
      expect(sent.single.$2, contains('school:jw.ruc.edu.cn'));
      expect(sandbox.blocked, isEmpty);
    });

    test('不在一步动作里的 POST 不发：用录下的回应，列出浏览器带了、应用没带的头', () async {
      final r = await sandbox.call('net.fetch@1', post('/list', headers: [
        ['content-type', 'application/json'],
      ]));
      expect(r, {'status': 200, 'text': '[]'});
      expect(sent, isEmpty);
      expect(asked.single, ('POST', 'https://jw.ruc.edu.cn/list', 'term=1'));
      final line = sandbox.blocked.single;
      expect(line, contains('录下的回应'));
      expect(line, contains('X-Requested-With: XMLHttpRequest'));
      expect(line, contains('应用发的是 application/json'));
      expect(line, contains('Authorization: Bearer…'));
      expect(line, isNot(contains('Cookie')));
      expect(line, isNot(contains('User-Agent')));
      await expectLater(
        sandbox.call('net.fetch@1', post('/other')),
        throwsA(isA<CapabilityError>().having((e) => e.message, 'message', contains('rucgo web'))),
      );
    });

    test('一步动作里的 POST：核对放行了才真的发，没放行用录下的回应并说理由', () async {
      var checks = 0;
      Future<String?>? verdict;
      sandbox.acting = () => verdict ??= () async {
            checks++;
            return null;
          }();
      await sandbox.call('net.fetch@1', post('/renew'));
      await sandbox.call('net.fetch@1', post('/renew'));
      expect(sent.map((s) => s.$1), ['post https://jw.ruc.edu.cn/renew', 'post https://jw.ruc.edu.cn/renew']);
      expect(checks, 1, reason: '一步只核对一次');

      sandbox.acting = () async => '没做：用户没有允许这一步。';
      expect(await sandbox.call('net.fetch@1', post('/list')), {'status': 200, 'text': '[]'});
      expect(sandbox.blocked.single, contains('用户没有允许'));
      expect(sent, hasLength(2));
    });

    test('rucgo run 和没声明的不联网', () async {
      sandbox.offline = true;
      await expectLater(sandbox.call('net.fetch@1', {'url': 'https://jw.ruc.edu.cn/home'}), throwsA(isA<CapabilityError>()));
      expect(sent, isEmpty);
      sandbox
        ..offline = false
        ..declared = null;
      await expectLater(sandbox.call('net.fetch@1', {'url': 'https://jw.ruc.edu.cn/home'}), throwsA(isA<CapabilityError>()));
      expect(sent, isEmpty);
      expect(appScopes('{"scopes": ["net:a.com", 3]}'), ['net:a.com']);
      expect(appScopes('{'), isEmpty);
    });
  });
}
