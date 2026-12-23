import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agenda/agenda.dart';
import 'package:rucgo/state/agenda.dart';
import 'package:rucgo/state/agenda_book.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/state/evaluation.dart';
import 'package:rucgo/state/finance.dart';
import 'package:rucgo/state/handin.dart';
import 'package:rucgo/state/identity.dart';
import 'package:rucgo/state/repair.dart';
import 'package:rucgo/state/settings.dart';
import 'package:rucgo/systems/finance/finance.dart';
import 'package:rucgo/systems/finance/finance_repository.dart';
import 'package:rucgo/systems/portal/identity.dart';
import 'package:rucgo/systems/repair/repair.dart';

import '../support/reminders.dart';

FeeItem fee(int year, String item, int owed) =>
    FeeItem(year: year, item: item, due: 500000, paid: 500000 - owed, refunded: 0, waived: 0, owed: owed);

FinanceRecord record(List<FeeItem> fees) => FinanceRecord(fees: fees, payouts: const [], fetchedAt: DateTime(2026));

RepairTicket ticket(String id, RepairKind kind, RepairState state, {bool toModify = false}) => RepairTicket(
      kind: kind,
      entityId: id,
      processId: id,
      formNo: id,
      state: state,
      toModify: toModify,
      created: DateTime(2026),
      webUrl: Uri.parse('https://example.invalid/$id'),
    );

class Finance implements FinanceRepository {
  Finance({this.fresh, this.stored, this.failure});

  FinanceRecord? fresh;
  FinanceRecord? stored;
  Object? failure;
  int fetches = 0;

  @override
  Future<FinanceRecord> fetch() async {
    fetches++;
    if (failure case final error?) throw error;
    return fresh!;
  }

  @override
  Future<FinanceRecord?> cached() async => stored;

  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('替身里没有 ${invocation.memberName}');
}

void main() {
  final year = DateTime.now().year;
  var repairReads = 0;

  Future<ProviderContainer> open(Finance finance,
      {String? level = '本科', bool submitted = false, List<RepairTicket> repairs = const []}) async {
    repairReads = 0;
    final c = ProviderContainer(retry: (_, _) => null, overrides: [
      agendaStoreProvider.overrideWithValue(MemoryAgendaStore()),
      handinStoreProvider.overrideWithValue(MemoryHandinStore()),
      agendaAheadProvider.overrideWith((ref) async => const []),
      preferencesProvider.overrideWithValue(
          MemoryPrefs({SettingKeys.locale: 'zh', if (submitted) RepairKeys.submitted: true})),
      evaluationReminderProvider.overrideWith((ref) async => null),
      financeRepositoryProvider.overrideWithValue(finance),
      accountProvider.overrideWith((ref) async => Account(identities: [
            Identity(
                code: '1', name: '某某', category: '学生', alumni: false, orgCode: '1', orgName: '学院', levelText: level),
          ], currentCode: '1')),
      repairTicketsProvider.overrideWith((ref) async {
        repairReads++;
        return repairs;
      }),
    ]);
    addTearDown(c.dispose);
    c.listen(agendaTodosProvider, (_, _) {});
    for (var i = 0; i < 10; i++) {
      await c.pump();
      await Future<void>.delayed(Duration.zero);
    }
    return c;
  }

  List<String> titles(ProviderContainer c) => [for (final t in c.read(agendaTodosProvider).open) t.title];
  SourceStatus status(ProviderContainer c, String source) =>
      c.read(agendaTodosProvider).sources.singleWhere((s) => s.source == source).status;

  test('欠费：到了缴纳时间、没交清的一项一条，交清的与以后学年的不算', () async {
    final finance = Finance(
        fresh: record([
      fee(year + 1, '学费', 500000),
      fee(year - 1, '学费', 500000),
      fee(year - 1, '住宿费', 90000),
      fee(year - 2, '学费', 0),
    ]));
    final c = await open(finance);
    expect(titles(c), ['缴纳 ${year - 1} 年度学费', '缴纳 ${year - 1} 年度住宿费']);
    final todo = c.read(agendaTodosProvider).open.first;
    expect(todo.can, {AgendaCan.hide});
    expect(todo.due, isNull);
    // 自己加载与隔一阵的检查合成一次。
    expect(finance.fetches, 1);

    // 交清以后再查一次就没有了。
    finance.fresh = record([fee(year - 1, '学费', 0)]);
    await c.read(financeProvider.notifier).load();
    await c.pump();
    expect(titles(c), isEmpty);
  });

  test('在校外：有上次的用上次的；一次都没取到过不算出错', () async {
    var c = await open(Finance(failure: const CampusNetworkOnly('x'), stored: record([fee(year - 1, '学费', 1)])));
    expect(titles(c), ['缴纳 ${year - 1} 年度学费']);
    c = await open(Finance(failure: const CampusNetworkOnly('x')));
    expect(titles(c), isEmpty);
    expect(status(c, AgendaSource.fees), SourceStatus.ready);
  });

  test('财务系统真出了错要说', () async {
    final c = await open(Finance(failure: const FormatException('x')));
    expect(status(c, AgendaSource.fees), SourceStatus.failed);
  });

  test('不是学生的不去财务系统取', () async {
    final finance = Finance(fresh: record([fee(year - 1, '学费', 1)]));
    final c = await open(finance, level: null);
    expect(titles(c), isEmpty);
    expect(finance.fetches, 0);
  });

  test('报修：只有退回来要改的，点开到那一单；没报过修的不去取', () async {
    final repairs = [
      ticket('a', RepairKind.network, RepairState.returned, toModify: true),
      ticket('b', RepairKind.card, RepairState.returned),
      ticket('c', RepairKind.card, RepairState.processing),
      ticket('d', RepairKind.billing, RepairState.canceled),
    ];
    var c = await open(Finance(fresh: record(const [])), submitted: true, repairs: repairs);
    expect(titles(c), ['修改网络报修']);
    expect(c.read(agendaTodosProvider).open.single.openId, 'a');

    c = await open(Finance(fresh: record(const [])), repairs: repairs);
    expect(titles(c), isEmpty);
    expect(repairReads, 0);
  });
}
