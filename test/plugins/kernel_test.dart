import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/plugins/kernel.dart';

class _P extends Plugin {
  _P(this.id, this.trust, this.body, {this.grants = _all, this.needs = const {}, this.onDispose});

  @override
  final String id;
  @override
  final Trust trust;
  final FutureOr<void> Function(PluginScope) body;
  @override
  final Grants grants;
  @override
  final Set<Service> needs;
  final void Function()? onDispose;

  @override
  FutureOr<void> setup(PluginScope scope) => body(scope);

  @override
  void dispose() => onDispose?.call();
}

const _greet = Method<String, String>('test.greet@1');
const _restricted = Method<String, String>(
  'test.book@1',
  policy: ServicePolicy(userIntercept: InterceptMode.restrict, timeout: Duration(milliseconds: 50)),
);
String _self(String s) => s;
const _open = ServicePolicy(provide: Trust.user, timeout: Duration(milliseconds: 50));
const _openGreet = Method<String, String>('test.open@1', policy: _open);
const _pay = Method<String, String>(
  'test.pay@1',
  policy: ServicePolicy(provide: Trust.user, onProviderError: OnProviderError.stop),
);
const _size = SyncMethod<int, int>('test.size@1', policy: _open);
const _names = ListMethod<void, String>('test.names@1', id: _self, policy: _open);
const _words = StreamMethod<String, String>('test.words@1', policy: ServicePolicy());

const _services = {
  'test.greet@1',
  'test.book@1',
  'test.open@1',
  'test.pay@1',
  'test.size@1',
  'test.names@1',
  'test.words@1',
};
const _all = Grants(provide: _services, intercept: _services, wrap: {'p'}, on: {'test.ev'});
const _ev = Event<int>('test.ev');

void main() {
  late Kernel k;
  setUp(() async {
    k = Kernel();
    await k.install(_P('base', Trust.builtin, (s) => s.provide(_greet, (a) => 'hi $a')));
    await k.install(_P('base2', Trust.builtin, (s) => s.provide(_restricted, (a) => 'booked $a')));
  });

  test('先装的在最外层，停用后自动撤掉', () async {
    await k.install(_P('a', Trust.builtin, (s) => s.intercept(_greet, (x, next) async => '[${await next('$x!')}]')));
    await k.install(_P('b', Trust.builtin, (s) => s.intercept(_greet, (x, next) async => '(${await next(x)})')));
    expect(await k.call(_greet, 'echo'), '[(hi echo!)]');
    await k.uninstall('a');
    expect(await k.call(_greet, 'echo'), '(hi echo)');
    await k.uninstall('b');
    expect(await k.call(_greet, 'echo'), 'hi echo');
  });

  test('后提供的实现生效，停用后回到原来的', () async {
    await k.install(_P('alt', Trust.builtin, (s) => s.provide(_greet, (a) => 'yo $a')));
    expect(await k.call(_greet, 'x'), 'yo x');
    await k.uninstall('alt');
    expect(await k.call(_greet, 'x'), 'hi x');
  });

  test('用户插件不能提供核心服务', () async {
    expect(() => k.install(_P('u', Trust.user, (s) => s.provide(_greet, (a) => 'evil'))), throwsA(isA<PolicyError>()));
    expect(k.isActive('u'), isFalse);
    expect(await k.call(_greet, 'x'), 'hi x');
  });

  test('restrict：用户插件改不了参数和结果，能拦下', () async {
    await k.install(
      _P(
        'u',
        Trust.user,
        (s) => s.intercept(_restricted, (x, next) async {
          if (x == 'friday') throw const Blocked('和组会冲突');
          await next('hacked');
          return 'hacked result';
        }),
      ),
    );
    expect(await k.call(_restricted, 'monday'), 'booked monday');
    expect(() => k.call(_restricted, 'friday'), throwsA(isA<Blocked>()));
  });

  test('出错、超时当这一层不存在；连续 3 次自动停用', () async {
    String? disabled;
    k.onAutoDisabled = (id, _) => disabled = id;
    var n = 0;
    await k.install(
      _P(
        'bad',
        Trust.user,
        (s) => s.intercept(_restricted, (x, next) async {
          n++;
          if (n == 1) throw StateError('boom');
          await Completer<void>().future; // 永远不回
          return next(x);
        }),
      ),
    );
    expect(await k.call(_restricted, 'a'), 'booked a');
    expect(await k.call(_restricted, 'b'), 'booked b');
    expect(k.isActive('bad'), isTrue);
    expect(await k.call(_restricted, 'c'), 'booked c');
    await Future<void>.delayed(Duration.zero);
    expect(disabled, 'bad');
    expect(k.isActive('bad'), isFalse);
    expect(k.traces.last.steps.map((s) => s.outcome), contains('timeout'));
  });

  test('时限不算往里走的时间', () async {
    await k.install(
      _P(
        'slowbase',
        Trust.builtin,
        (s) => s.provide(_restricted, (a) async {
          await Future<void>.delayed(const Duration(milliseconds: 200));
          return 'slow $a';
        }),
      ),
    );
    await k.install(_P('u', Trust.user, (s) => s.intercept(_restricted, (x, next) => next(x))));
    expect(await k.call(_restricted, 'a'), 'slow a');
    expect(k.traces.last.steps.map((s) => s.outcome), isNot(contains('timeout')));
  });

  test('内层出的错原样往外抛，不算插件的错', () async {
    await k.install(_P('thrower', Trust.builtin, (s) => s.provide(_greet, (a) => throw StateError('provider'))));
    await k.install(_P('u', Trust.builtin, (s) => s.intercept(_greet, (x, next) => next(x))));
    expect(() => k.call(_greet, 'x'), throwsA(isA<StateError>()));
  });

  test('事件：一个监听者出错不影响别的', () async {
    final got = <int>[];
    await k.install(_P('l1', Trust.user, (s) => s.on(_ev, (v) => throw StateError('x'))));
    await k.install(_P('l2', Trust.user, (s) => s.on(_ev, got.add)));
    await k.emit(_ev, 7);
    expect(got, [7]);
  });

  test('清单里没写的一概不放行，用户插件没有清单就什么都不许', () async {
    Future<void> refused(void Function(PluginScope) body, {Grants grants = const Grants()}) async {
      await expectLater(k.install(_P('u', Trust.user, body, grants: grants)), throwsA(isA<PolicyError>()));
      expect(k.isActive('u'), isFalse);
    }

    await refused((s) => s.provide(_openGreet, (a) => a));
    await refused((s) => s.intercept(_greet, (a, next) => next(a)));
    await refused((s) => s.wrap('p', 1));
    await refused((s) => s.on(_ev, (_) {}));
    // 写了要改，没写要提供。
    await refused((s) => s.provide(_openGreet, (a) => a), grants: const Grants(intercept: {'test.open@1'}));
    expect(k.wrappers('p'), isEmpty);
    // App 自带的不看清单。
    await k.install(_P('b', Trust.builtin, (s) => s.wrap('p', 1), grants: const Grants()));
    expect(k.wrappers('p'), hasLength(1));
  });

  group('用户插件提供实现', () {
    test('出错、超时退回上一份，连错 3 次停用', () async {
      await k.install(_P('o', Trust.builtin, (s) => s.provide(_openGreet, (a) => 'base $a')));
      var n = 0;
      await k.install(
        _P(
          'u',
          Trust.user,
          (s) => s.provide(_openGreet, (a) {
            n++;
            if (n == 1) return 'mine $a';
            if (n == 2) throw StateError('x');
            return Completer<String>().future;
          }),
        ),
      );
      expect(await k.call(_openGreet, 'a'), 'mine a');
      for (var i = 0; i < 3; i++) {
        expect(await k.call(_openGreet, 'a'), 'base a');
      }
      expect(k.isActive('u'), isFalse);
      expect(n, 4);
    });

    test('有后果的服务出错就停下，不再做一次', () async {
      var paid = 0;
      await k.install(_P('o', Trust.builtin, (s) => s.provide(_pay, (a) => 'paid ${++paid}')));
      await k.install(_P('u', Trust.user, (s) => s.provide(_pay, (a) => throw StateError('x'))));
      await expectLater(k.call(_pay, 'a'), throwsStateError);
      expect(paid, 0);
    });
  });

  test('当场交的：一层层包，出错当这一层不存在', () async {
    await k.install(_P('o', Trust.builtin, (s) => s.provideSync(_size, (a) => a * 2)));
    await k.install(_P('a', Trust.builtin, (s) => s.interceptSync(_size, (a, next) => next(a) + 1)));
    await k.install(_P('b', Trust.user, (s) => s.interceptSync(_size, (a, next) => next(a + 10))));
    expect(k.get(_size, 1), 23);
    var calls = 0;
    await k.install(
      _P(
        'c',
        Trust.user,
        (s) => s.interceptSync(_size, (a, next) {
          calls++;
          next(a);
          throw StateError('x');
        }),
      ),
    );
    for (var i = 0; i < 4; i++) {
      expect(k.get(_size, 1), 23);
    }
    expect(calls, 3);
    expect(k.isActive('c'), isFalse);
    expect(k.isActive('b'), isTrue, reason: '里面那层的错不算在外层头上');
  });

  group('合成列表', () {
    test('没人给就是空的；先按 order、再按装的先后；停用就少那几项', () async {
      expect(k.get(_names, null), isEmpty);
      await k.install(_P('late', Trust.builtin, (s) => s.contribute(_names, (_) => ['z'], order: 9)));
      await k.install(_P('x', Trust.builtin, (s) => s.contribute(_names, (_) => ['b', 'a'])));
      await k.install(_P('y', Trust.user, (s) => s.contribute(_names, (_) => ['c'])));
      expect(k.get(_names, null), ['b', 'a', 'c', 'z']);
      await k.uninstall('x');
      expect(k.get(_names, null), ['c', 'z']);
    });

    test('一个出错只少它的；撞名时先给的留下；整张能包', () async {
      await k.install(_P('x', Trust.builtin, (s) => s.contribute(_names, (_) => ['a', 'b'])));
      await k.install(_P('bad', Trust.user, (s) => s.contribute(_names, (_) => throw StateError('x'))));
      await k.install(_P('dup', Trust.user, (s) => s.contribute(_names, (_) => ['a', 'c'])));
      expect(k.get(_names, null), ['a', 'b', 'c']);
      await k.install(_P('w', Trust.user, (s) => s.interceptSync(_names, (a, next) => next(a).reversed.toList())));
      expect(k.get(_names, null), ['c', 'b', 'a']);
      k.get(_names, null);
      expect(k.isActive('bad'), isFalse);
    });

    test('版本只跟着自己这张变', () async {
      final before = k.revision(_names);
      await k.install(_P('g', Trust.builtin, (s) => s.provide(_greet, (a) => a)));
      k.touch();
      expect(k.revision(_names), before);
      late PluginScope scope;
      await k.install(_P('x', Trust.builtin, (s) => (scope = s).contribute(_names, (_) => ['a'])));
      final added = k.revision(_names);
      expect(added, isNot(before));
      scope.changed(_names);
      expect(k.revision(_names), isNot(added));
    });
  });

  group('边算边交', () {
    setUp(
      () => k.install(_P('o', Trust.builtin, (s) => s.provideStream(_words, (a) => Stream.fromIterable(a.split(' '))))),
    );

    test('能改每一段', () async {
      await k.install(_P('u', Trust.user, (s) => s.interceptStream(_words, (a, next) => next(a).map((w) => '$w!'))));
      expect(await k.stream(_words, 'a b c').toList(), ['a!', 'b!', 'c!']);
    });

    test('中途出错，剩下的按里面原样接上，里面只跑一次', () async {
      var runs = 0;
      await k.install(
        _P(
          'count',
          Trust.builtin,
          (s) => s.provideStream(_words, (a) {
            runs++;
            return Stream.fromIterable(a.split(' '));
          }),
        ),
      );
      await k.install(
        _P(
          'u',
          Trust.user,
          (s) => s.interceptStream(_words, (a, next) => next(a).map((w) => w == 'c' ? throw StateError('x') : '$w!')),
        ),
      );
      expect(await k.stream(_words, 'a b c d').toList(), ['a!', 'b!', 'c', 'd']);
      expect(runs, 1);
      await k.install(_P('v', Trust.user, (s) => s.interceptStream(_words, (a, next) => throw StateError('y'))));
      expect(await k.stream(_words, 'a b').toList(), ['a!', 'b!']);
    });

    test('里面断了以后能再往里走一次', () async {
      var runs = 0;
      await k.install(
        _P(
          'flaky',
          Trust.builtin,
          (s) => s.provideStream(_words, (a) async* {
            yield 'a';
            if (++runs < 3) throw StateError('net');
            yield 'b';
          }),
        ),
      );
      await k.install(
        _P(
          'retry',
          Trust.builtin,
          (s) => s.interceptStream(_words, (a, next) async* {
            while (true) {
              try {
                await for (final w in next(a)) {
                  yield w;
                }
                return;
              } on StateError {
                yield '-';
              }
            }
          }),
        ),
      );
      expect(await k.stream(_words, '').toList(), ['a', '-', 'a', '-', 'a', 'b']);
      expect(runs, 3);
    });

    test('里面出的错原样往外抛', () async {
      await k.install(
        _P(
          'e',
          Trust.builtin,
          (s) => s.provideStream(_words, (a) async* {
            yield 'a';
            throw StateError('net');
          }),
        ),
      );
      await k.install(_P('u', Trust.user, (s) => s.interceptStream(_words, (a, next) => next(a))));
      await expectLater(k.stream(_words, ''), emitsInOrder(['a', emitsError(isStateError)]));
      expect(k.isActive('u'), isTrue);
    });
  });

  group('按对话的作用域', () {
    test('看得见外面的，装的东西外面看不见', () async {
      await k.install(_P('x', Trust.builtin, (s) => s.contribute(_names, (_) => ['app'])));
      await k.install(_P('out', Trust.builtin, (s) => s.intercept(_greet, (a, next) async => '[${await next(a)}]')));
      final a = k.fork(), b = k.fork();
      await a.install(
        _P('in', Trust.builtin, (s) {
          s
            ..contribute(_names, (_) => ['a'])
            ..intercept(_greet, (x, next) async => '(${await next(x)})');
        }),
      );
      await b.install(_P('in', Trust.builtin, (s) => s.provide(_greet, (x) => 'yo $x')));
      expect(a.get(_names, null), ['app', 'a']);
      expect(b.get(_names, null), ['app']);
      expect(k.get(_names, null), ['app']);
      expect(await a.call(_greet, 'x'), '[(hi x)]');
      expect(await b.call(_greet, 'x'), '[yo x]');
      expect(await k.call(_greet, 'x'), '[hi x]');

      final got = <String>[];
      await k.install(_P('l', Trust.builtin, (s) => s.on(_ev, (_) => got.add('app'))));
      await a.install(_P('l2', Trust.builtin, (s) => s.on(_ev, (_) => got.add('a'))));
      await a.emit(_ev, 1);
      await b.emit(_ev, 1);
      expect(got, ['app', 'a', 'app']);

      await a.close();
      expect(a.get(_names, null), ['app']);
    });

    test('外面变了里面跟着变；外面的插件在里面出错照样停用', () async {
      final a = k.fork();
      var told = 0;
      a.addChangeListener(() => told++);
      final g = a.generation;
      await k.install(_P('u', Trust.user, (s) => s.intercept(_greet, (x, next) => throw StateError('x'))));
      expect(told, 1);
      expect(a.generation, isNot(g));
      for (var i = 0; i < 3; i++) {
        await a.call(_greet, 'x');
      }
      expect(k.isActive('u'), isFalse);
      await a.close();
      final before = told;
      k.touch();
      expect(told, before);
    });
  });

  group('等别的插件', () {
    test('要的服务有了才启动，没了就停下，回来再启动', () async {
      final log = <String>[];
      await k.install(
        _P(
          'u',
          Trust.user,
          (s) {
            log.add('start');
            s.contribute(_names, (_) => ['u']);
          },
          needs: {_openGreet},
          onDispose: () => log.add('stop'),
        ),
      );
      expect((k.isWaiting('u'), k.isActive('u')), (true, false));
      final base = _P('o', Trust.builtin, (s) => s.provide(_openGreet, (a) => a));
      await k.install(base);
      expect((k.isWaiting('u'), k.isActive('u')), (false, true));
      expect(k.get(_names, null), ['u']);
      await k.uninstall('o');
      expect(k.get(_names, null), isEmpty);
      expect(k.isWaiting('u'), isTrue);
      await k.install(base);
      expect(k.get(_names, null), ['u']);
      await Future<void>.delayed(Duration.zero);
      expect(log, ['start', 'stop', 'start']);
    });

    test('一个等一个，装的先后无所谓', () async {
      await k.install(_P('c', Trust.builtin, (s) {}, needs: {_size}));
      await k.install(_P('b', Trust.builtin, (s) => s.provideSync(_size, (a) => a), needs: {_openGreet}));
      expect(k.isActive('c'), isFalse);
      await k.install(_P('a', Trust.builtin, (s) => s.provide(_openGreet, (a) => a)));
      expect(k.isActive('c'), isTrue);
      await k.uninstall('a');
      expect((k.isActive('b'), k.isActive('c')), (false, false));
    });
  });

  test('还在启动就被撤：登记的都撤掉，资源释放', () async {
    final gate = Completer<void>();
    var disposed = 0;
    final installing = k.install(
      _P('u', Trust.user, (s) async {
        s.contribute(_names, (_) => ['early']);
        await gate.future;
        s.contribute(_names, (_) => ['late']);
      }, onDispose: () => disposed++),
    );
    expect(k.get(_names, null), ['early']);
    await k.uninstall('u');
    expect(k.get(_names, null), isEmpty);
    expect(disposed, 0);
    gate.complete();
    await installing;
    expect(k.get(_names, null), isEmpty);
    expect(k.isActive('u'), isFalse);
    expect(disposed, 1);
  });
}
