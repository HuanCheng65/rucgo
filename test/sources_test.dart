import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/net/request_log.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/state/sources.dart';

const _calm = Source('calm', Duration(minutes: 15));
const _perishable = Source('perishable', Duration(minutes: 5), staleIsWorse: true);

/// 一个数据源：每取一次数一次，结果是第几次，[failing] 为真时失败。
class _Remote {
  int calls = 0;
  bool failing = false;
  bool offline = false;
  Completer<int>? hold;

  Future<int> fetch() async {
    calls++;
    if (hold case final h?) return h.future;
    if (failing) throw StateError('取不到');
    if (offline) {
      throw DioException(requestOptions: RequestOptions(), type: DioExceptionType.connectionError);
    }
    return calls;
  }
}

void main() {
  late DateTime now;
  late _Remote remote;
  late FutureProvider<int> calm;
  late FutureProvider<int> perishable;
  late FutureProvider<int> derived;
  late ProviderContainer container;

  setUp(() {
    now = DateTime(2026, 11, 30, 9);
    remote = _Remote();
    calm = FutureProvider.autoDispose<int>((ref) => ref.source(_calm, remote.fetch), name: 'calm');
    perishable =
        FutureProvider.autoDispose<int>((ref) => ref.source(_perishable, remote.fetch), name: 'perishable');
    derived = FutureProvider.autoDispose<int>((ref) async => (await ref.watch(calm.future)) * 10, name: 'derived');
    container = ProviderContainer(
      retry: (_, _) => null,
      overrides: [sourceClockProvider.overrideWithValue(() => now)],
    );
    addTearDown(container.dispose);
  });

  /// 看一会儿再走开：页面打开、关上。
  Future<int> look(FutureProvider<int> provider) async {
    final sub = container.listen(provider, (_, _) {});
    // 刚重新看时，过期的源要等一个微任务才开始补。
    await Future<void>.delayed(Duration.zero);
    try {
      return await container.read(provider.future);
    } finally {
      sub.close();
      await Future<void>.delayed(Duration.zero);
    }
  }

  test('没过期：再打开不发请求，留着上次的结果', () async {
    expect(await look(calm), 1);
    now = now.add(const Duration(minutes: 14));
    expect(await look(calm), 1);
    expect(remote.calls, 1);
    expect(container.read(sourceLedgerProvider.notifier).isFresh(calm), isTrue);
  });

  test('过期了：再打开时先给旧的，补一次', () async {
    await look(calm);
    now = now.add(const Duration(minutes: 15));

    final seen = <AsyncValue<int>>[];
    final sub = container.listen(calm, (_, next) => seen.add(next), fireImmediately: true);
    await Future<void>.delayed(Duration.zero);
    await container.read(calm.future);
    await Future<void>.delayed(Duration.zero);
    sub.close();

    expect(remote.calls, 2);
    // 重取的时候旧值一直在。
    expect(seen.first.value, 1);
    expect(seen.where((v) => v.isLoading).every((v) => v.value == 1), isTrue);
    expect(seen.last.value, 2);
  });

  test('从源头算出来的也一样：看的是派生的，补的是源头', () async {
    final sub = container.listen(derived, (_, _) {});
    expect(await container.read(derived.future), 10);
    sub.close();
    await Future<void>.delayed(Duration.zero);

    now = now.add(const Duration(hours: 1));
    final again = container.listen(derived, (_, _) {});
    await Future<void>.delayed(Duration.zero);
    expect(await container.read(derived.future), 20);
    again.close();
    expect(remote.calls, 2);
  });

  test('失败了退避：半分钟内重新打开不再试，过了才试', () async {
    remote.failing = true;
    await expectLater(look(calm), throwsStateError);
    expect(remote.calls, 1);

    now = now.add(const Duration(seconds: 10));
    final sub = container.listen(calm, (_, _) {});
    await Future<void>.delayed(Duration.zero);
    sub.close();
    await Future<void>.delayed(Duration.zero);
    expect(remote.calls, 1);

    remote.failing = false;
    now = now.add(const Duration(seconds: 30));
    expect(await look(calm), 2);
  });

  test('取到过、后来一次重取失败了：不再算新鲜，退避过后重新看会再试', () async {
    final sub = container.listen(calm, (_, _) {});
    await container.read(calm.future);
    final ledger = container.read(sourceLedgerProvider.notifier);
    expect(ledger.isFresh(calm), isTrue);

    remote.failing = true;
    container.invalidate(calm);
    await expectLater(container.read(calm.future), throwsStateError);
    sub.close();
    expect(ledger.isFresh(calm), isFalse);

    remote.failing = false;
    now = now.add(const Duration(minutes: 1));
    expect(await look(calm), 3);
  });

  test('还没 await 就失败：报出来的是原本的错误', () async {
    final sync = FutureProvider<int>(
        (ref) => ref.source(_calm, () => throw const FormatException('当场失败')), name: 'calm');
    await expectLater(container.read(sync.future), throwsFormatException);
    await Future<void>.delayed(Duration.zero);
    expect(container.read(sourceLedgerProvider), greaterThan(0));
  });

  test('换了身份：手上的不再算新鲜；不看身份的源取到一半换身份也不出错', () async {
    await look(calm);
    final ledger = container.read(sourceLedgerProvider.notifier);
    expect(ledger.isFresh(calm), isTrue);

    remote.hold = Completer();
    final sub = container.listen(perishable, (_, _) {});
    container.read(signInEpochProvider.notifier).bump();
    expect(container.read(sourceLedgerProvider.notifier).isFresh(calm), isFalse);

    remote.hold!.complete(9);
    expect(await container.read(perishable.future), 9);
    await Future<void>.delayed(Duration.zero);
    sub.close();
  });

  test('变化慢的另给期限：过了新鲜期、后来重取失败，上次取到的仍在期限内就算手上有', () async {
    final sub = container.listen(calm, (_, _) {});
    await container.read(calm.future);
    final ledger = container.read(sourceLedgerProvider.notifier);

    now = now.add(const Duration(hours: 1));
    remote.failing = true;
    container.invalidate(calm);
    await expectLater(container.read(calm.future), throwsStateError);
    sub.close();

    // 重取失败时 Riverpod 把旧值留在错误里：值还在手上。
    expect(container.read(calm).hasValue, isTrue);
    expect(ledger.inHand(calm, within: const Duration(hours: 3)), isTrue);
    now = now.add(const Duration(hours: 2));
    expect(ledger.inHand(calm, within: const Duration(hours: 3)), isFalse);
  });

  test('数据自己说的时间点到了：没过新鲜期也算过期，再看时补一次', () async {
    final timed = FutureProvider.autoDispose<int>(
      (ref) => ref.source(_calm, remote.fetch, expiresAt: (_) => now.add(const Duration(minutes: 3))),
      name: 'calm',
    );
    final sub = container.listen(timed, (_, _) {});
    await container.read(timed.future);
    sub.close();
    await Future<void>.delayed(Duration.zero);
    final ledger = container.read(sourceLedgerProvider.notifier);
    expect(ledger.isFresh(timed), isTrue);

    now = now.add(const Duration(minutes: 3));
    expect(ledger.isFresh(timed), isFalse);
    final again = container.listen(timed, (_, _) {});
    await Future<void>.delayed(Duration.zero);
    expect(await container.read(timed.future), 2);
    again.close();
  });

  test('连不上而失败：网络回来（有请求拿到了回应）时不等退避，有人看着的立刻重试', () async {
    remote.offline = true;
    final sub = container.listen(calm, (_, _) {});
    await expectLater(container.read(calm.future), throwsA(isA<DioException>()));
    expect(remote.calls, 1);

    remote.offline = false;
    // 还在退避：回到前台也不重试。
    container.read(sourceLedgerProvider.notifier).revalidate();
    await Future<void>.delayed(Duration.zero);
    expect(remote.calls, 1);

    container.read(sourceLedgerProvider.notifier).networkBack(const HostAnswer(host: '', sent: 1, recovered: false));
    expect(await container.read(calm.future), 2);
    sub.close();
  });

  test('回到前台：有人看着的过期源补一次；正在取的不另起一次', () async {
    final sub = container.listen(calm, (_, _) {});
    await container.read(calm.future);
    final ledger = container.read(sourceLedgerProvider.notifier);

    ledger.revalidate();
    await Future<void>.delayed(Duration.zero);
    expect(remote.calls, 1, reason: '没过期不补');

    now = now.add(const Duration(minutes: 20));
    remote.hold = Completer();
    ledger.revalidate();
    await Future<void>.delayed(Duration.zero);
    expect(remote.calls, 2);
    expect(ledger.isLoading(calm), isTrue);

    ledger.revalidate();
    await Future<void>.delayed(Duration.zero);
    expect(remote.calls, 2, reason: '正在取的不再起一次');

    remote.hold!.complete(7);
    expect(await container.read(calm.future), 7);
    expect(ledger.isFresh(calm), isTrue);
    sub.close();
  });

  test('过期的比没有更坏：过期后不算手上有，没人看就放掉', () async {
    await look(perishable);
    final ledger = container.read(sourceLedgerProvider.notifier);
    expect(ledger.inHand(perishable), isTrue);

    now = now.add(const Duration(minutes: 5));
    expect(ledger.inHand(perishable), isFalse);

    // 没过期时走开，结果留着；过期以后再看一眼又走开，就放掉了。
    expect(container.read(perishable.exists), isTrue);
    remote.hold = Completer();
    container.listen(perishable, (_, _) {}).close();
    await Future<void>.delayed(Duration.zero);
    expect(container.read(perishable.exists), isFalse);
  });

  testWidgets('看不见的标签页切回来：过期的源补一次，建造途中不出错', (tester) async {
    final visible = ValueNotifier(true);
    var clock = DateTime(2026, 11, 30, 9);
    var calls = 0;
    final root = FutureProvider<int>((ref) => ref.source(_calm, () async => ++calls), name: 'calm');
    final shown = FutureProvider.autoDispose<int>((ref) => ref.watch(root.future), name: 'shown');

    await tester.pumpWidget(ProviderScope(
      retry: (_, _) => null,
      overrides: [sourceClockProvider.overrideWithValue(() => clock)],
      child: Directionality(
        textDirection: TextDirection.ltr,
        child: ValueListenableBuilder(
          valueListenable: visible,
          builder: (context, on, _) => TickerMode(
            enabled: on,
            child: Consumer(builder: (context, ref, _) => Text('${ref.watch(shown).value}')),
          ),
        ),
      ),
    ));
    await tester.pump();
    expect(find.text('1'), findsOneWidget);

    visible.value = false;
    await tester.pump();
    clock = clock.add(const Duration(minutes: 5));
    visible.value = true;
    await tester.pump();
    await tester.pump();
    expect(calls, 1, reason: '没过期');

    visible.value = false;
    await tester.pump();
    clock = clock.add(const Duration(minutes: 20));
    visible.value = true;
    await tester.pump();
    expect(find.text('1'), findsOneWidget, reason: '新的到之前旧的一直在');
    await tester.pump();
    await tester.pump();
    expect(calls, 2);
    expect(find.text('2'), findsOneWidget);
  });
}
