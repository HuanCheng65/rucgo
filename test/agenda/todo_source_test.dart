import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agenda/agenda.dart';
import 'package:rucgo/agenda/book.dart';
import 'package:rucgo/state/agenda.dart';
import 'package:rucgo/state/agenda_book.dart';

const _course = 'course:数据库系统01班';

/// 一个存在别处的来源：能勾选，有一件跟着课走。
class _Work extends Notifier<Map<String, AgendaTodo>> {
  @override
  Map<String, AgendaTodo> build() {
    final old = DateTime.now().add(const Duration(days: 9));
    return {
      for (final t in [
        const AgendaTodo(id: 'work:1', title: '交报告', source: 'work', can: {AgendaCan.complete}),
        AgendaTodo(
          id: 'work:2',
          title: '交分组名单',
          source: 'work',
          can: const {AgendaCan.complete},
          due: TodoDue.at(old, anchor: DueAnchor(to: _course, after: DateTime.now())),
        ),
      ])
        t.id: t,
    };
  }

  void put(AgendaTodo t) => state = {...state, t.id: t};
}

final _work = NotifierProvider<_Work, Map<String, AgendaTodo>>(_Work.new);
final _todos = Provider<AsyncValue<List<AgendaTodo>>>((ref) => AsyncData([...ref.watch(_work).values]));

void main() {
  final next = DateTime.now().add(const Duration(days: 2));

  ProviderContainer open({bool broken = false}) {
    final c = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        agendaStoreProvider.overrideWithValue(MemoryAgendaStore()),
        agendaAheadProvider.overrideWith((ref) async => [
              AgendaEvent(
                id: 'x',
                title: '数据库系统',
                source: AgendaSource.courses,
                kind: EventKind.course,
                series: _course,
                start: next,
                end: next.add(const Duration(hours: 2)),
              ),
            ]),
        todoSourcesProvider.overrideWithValue([
          TodoSource(
            id: 'work',
            todos: _todos,
            settle: (c, id, {required done}) async {
              if (broken && id == 'work:2') throw StateError('存不下去');
              final t = c.read(_work)[id]!;
              c.read(_work.notifier).put(AgendaTodo(
                    id: t.id,
                    title: t.title,
                    source: t.source,
                    can: t.can,
                    due: t.due,
                    doneAt: done ? DateTime.now() : null,
                  ));
            },
            moveDues: (c, dues) async {
              for (final MapEntry(:key, :value) in dues.entries) {
                c.read(_work.notifier).put(c.read(_work)[key]!.withDue(value));
              }
            },
          ),
        ]),
      ],
    );
    addTearDown(c.dispose);
    c.listen(agendaTodosProvider, (_, _) {});
    return c;
  }

  Future<void> settle(ProviderContainer c) async {
    for (var i = 0; i < 5; i++) {
      await c.pump();
      await Future<void>.delayed(Duration.zero);
    }
  }

  List<String> titles(List<AgendaTodo> all) => [for (final t in all) t.title];

  test('别的来源的待办：与本机的合在一起，下次课前照实际的课重算并存回去', () async {
    final c = open();
    await c.read(agendaChangeProvider)([const AddTodo('还书')]);
    await settle(c);
    expect(titles(c.read(agendaTodosProvider).open), ['交分组名单', '交报告', '还书']);
    expect(c.read(agendaTodosProvider).open.first.due!.at, next);
    expect(c.read(_work)['work:2']!.due!.at, next);
  });

  test('完成转给来源，与本机的一起做、一起撤', () async {
    final c = open();
    final added = await c.read(agendaChangeProvider)([const AddTodo('还书')]);
    final result = await c.read(agendaChangeProvider)([const CompleteTodo('work:1'), CompleteTodo(added.added.single)]);
    await settle(c);
    expect(titles(c.read(agendaTodosProvider).open), ['交分组名单']);
    expect(titles(c.read(agendaTodosProvider).done), unorderedEquals(['还书', '交报告']));
    await c.read(agendaChangeProvider)(result.undo);
    await settle(c);
    expect(c.read(agendaTodosProvider).done, isEmpty);
  });

  test('来源那边做不成：整组都不生效', () async {
    final c = open(broken: true);
    final added = await c.read(agendaChangeProvider)([const AddTodo('还书')]);
    await expectLater(
      c.read(agendaChangeProvider)(
          [CompleteTodo(added.added.single), const CompleteTodo('work:1'), const CompleteTodo('work:2')]),
      throwsStateError,
    );
    await settle(c);
    expect(c.read(agendaTodosProvider).done, isEmpty);
    expect(c.read(agendaTodosProvider).open, hasLength(3));
  });
}
