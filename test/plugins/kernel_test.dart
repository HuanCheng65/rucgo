import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/plugins/kernel.dart';

class _P extends Plugin {
  _P(this.id, this.trust, this.body);

  @override
  final String id;
  @override
  final Trust trust;
  final void Function(PluginScope) body;

  @override
  void setup(PluginScope scope) => body(scope);
}

const _greet = Method<String, String>('test.greet@1');
const _restricted = Method<String, String>(
  'test.book@1',
  policy: ServicePolicy(userIntercept: InterceptMode.restrict, timeout: Duration(milliseconds: 50)),
);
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
}
