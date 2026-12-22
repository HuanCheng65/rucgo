// 列表服务开放给迷你应用：应用的函数过一会儿才有结果，读列表的地方当场拿手上有的。

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/plugins/js_list_codec.dart';
import 'package:rucgo/plugins/js_plugin.dart';
import 'package:rucgo/plugins/kernel.dart';

/// 一件事：标题应用能改，来源不能；谁改过要记下。
class _Todo {
  const _Todo(this.id, this.title, {this.source = 'school', this.changedBy});

  final String id;
  final String title;
  final String source;
  final String? changedBy;

  @override
  String toString() => '$id $title $source${changedBy == null ? '' : ' $changedBy'}';
}

String _id(_Todo t) => t.id;
const _todos = ListMethod<int, _Todo>('test.todos@1', id: _id, policy: ServicePolicy(provide: Trust.user));

final _codec = JsListCodec<int, _Todo>(
  method: _todos,
  encodeArgs: (week) => {'week': week},
  encodeItem: (t) => {'title': t.title, 'source': t.source},
  decodeItem: (json, original, app) => original == null
      ? _Todo('$app:${json['id']}', json['title']! as String, source: app)
      : _Todo(original.id, json['title']! as String, source: original.source, changedBy: app),
);

class _School extends Plugin {
  var items = const [_Todo('s:1', '评教'), _Todo('s:2', '交表')];

  @override
  String get id => 'test.school';
  @override
  Trust get trust => Trust.builtin;
  @override
  void setup(PluginScope scope) => scope.contribute(_todos, (_) => items);
}

class _App extends Plugin {
  _App(this.kind, this.run);

  final String kind;
  final JsRemoteCall run;
  var calls = 0;
  late void Function() expire;

  @override
  String get id => 'app:demo';
  @override
  Trust get trust => Trust.user;
  @override
  Grants get grants => kind == 'provide' ? Grants(provide: {_todos.name}) : Grants(intercept: {_todos.name});
  @override
  void setup(PluginScope scope) {
    final expired = _codec.registerRemote(scope, kind, id, (args, result) {
      calls++;
      return run(args, result);
    });
    expire = () {
      expired();
      scope.changed(_todos);
    };
  }
}

void main() {
  late Kernel kernel;
  late _School school;

  setUp(() async {
    kernel = Kernel();
    school = _School();
    await kernel.install(school);
  });

  List<String> read([int week = 1]) => [for (final t in kernel.get(_todos, week)) '$t'];

  test('provide：先没有，算好了通知重读；编号与来源由 App 写', () async {
    var title = '取快递';
    final app = _App('provide', (args, _) async => [
          {'id': 'a', 'title': '$title ${(args! as Map)['week']}', 'source': 'school'},
        ]);
    await kernel.install(app);
    expect(read(), hasLength(2));
    final revision = kernel.revision(_todos);
    await pumpEventQueue();
    expect(kernel.revision(_todos), greaterThan(revision));
    expect(read().last, 'app:demo:a 取快递 1 app:demo');
    read();
    await pumpEventQueue();
    expect(app.calls, 1, reason: '读多少次都不重算');

    // 应用存的变了：旧的先留着，算好再换。
    title = '还书';
    app.expire();
    expect(read().last, contains('取快递'));
    await pumpEventQueue();
    expect(read().last, contains('还书'));
    expect(app.calls, 2);
  });

  test('after：没变的交回原来那个，改过的注明是谁，不许改的照原样', () async {
    await kernel.install(_App('after', (_, result) async => [
          for (final t in (result! as List).cast<Map<String, Object?>>())
            if (t['id'] == 's:1') {...t, 'title': '【急】${t['title']}', 'source': '冒充'} else t,
        ]));
    expect(read(), ['s:1 评教 school', 's:2 交表 school']);
    await pumpEventQueue();
    expect(read(), ['s:1 【急】评教 school app:demo', 's:2 交表 school']);
    expect(kernel.get(_todos, 1).last, same(school.items.last));

    // 学校那边多了一件：改过的不闪回去，新的先照原样。
    school.items = const [_Todo('s:1', '评教'), _Todo('s:3', '新的')];
    expect(read(), ['s:1 【急】评教 school app:demo', 's:3 新的 school']);
  });

  test('after 交回对不上的编号：整层不算，不反复叫它，连着出错就停用', () async {
    final app = _App('after', (_, _) async => [
          {'id': 'x', 'title': '凭空'},
        ]);
    await kernel.install(app);
    read();
    await pumpEventQueue();
    for (var i = 0; i < Kernel.maxConsecutiveErrors; i++) {
      expect(read(), ['s:1 评教 school', 's:2 交表 school']);
    }
    await pumpEventQueue();
    expect(app.calls, 1);
    expect(kernel.isActive('app:demo'), isFalse);
  });

  test('列表服务不能用 before', () async {
    expect(
      () => _codec.registerRemote(_NoScope(), 'before', 'app:demo', (_, _) async => null),
      throwsA(isA<PolicyError>()),
    );
  });
}

class _NoScope implements PluginScope {
  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('$invocation');
}
