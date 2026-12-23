import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agenda/agenda.dart';
import 'package:rucgo/handin/handin.dart';
import 'package:rucgo/handin/handin_book.dart';
import 'package:rucgo/intake/intake.dart';
import 'package:rucgo/mail/mail_account.dart';
import 'package:rucgo/state/agenda.dart';
import 'package:rucgo/state/handin.dart';
import 'package:rucgo/ui/handin/handin_intake.dart';
import 'package:rucgo/ui/intake/intake_kind.dart';

import 'samples.dart';

void main() {
  test('读模型给的要求：原文里没有的地址不要，格式与文件名归一', () {
    final need = readNeed(
      const IntakeValues({
        'to': [
          {'address': 'Zhao@example.edu.cn', 'name': '赵老师'},
          {'address': 'made-up@example.edu.cn'},
          {'address': '不是地址'},
        ],
        'files': [
          {'name': '报告', 'formats': ['Word', '.pdf', '任意格式'], 'rename': '{学号}-报告.pdf'},
          {'formats': ['PDF']},
        ],
        'info': ['手机号'],
      }),
      quote: '报告发给赵老师 zhao@example.edu.cn',
    );
    expect(need.to, const [MailPerson('Zhao@example.edu.cn', '赵老师')]);
    expect(need.slots.single.formats, ['DOCX', 'DOC', 'PDF']);
    expect(need.slots.single.rename, '{学号}-报告');
    expect(need.asks, ['手机号']);
  });

  test('没认出要交哪些文件时留一个位置', () {
    expect(readNeed(const IntakeValues({}), quote: null).slots.single.name, '文件');
  });

  test('保存、撤销；没交的在待办里，交了归到已完成，截止能跟着重算存下来', () async {
    final store = MemoryHandinStore();
    final container = ProviderContainer(overrides: [handinStoreProvider.overrideWithValue(store)]);
    addTearDown(container.dispose);
    final now = DateTime(2026, 12, 22, 9);
    const item = IntakeItem(
      title: '期末论文',
      course: AgendaLink(to: 'course:传播学概论01', title: '传播学概论'),
      quote: '发到 homework@example.edu.cn',
    );
    final draft = const HandinIntake().read(
      item,
      const IntakeValues({
        'due': '2026-12-31 22:00',
        'to': [
          {'address': 'homework@example.edu.cn'},
        ],
      }),
      IntakeContext(now: now),
    );
    final undo = await draft.save(container, item, const IntakeOrigin(kind: 'text'));
    final saved = store.book.handins.values.single;
    expect(saved.origin!.quote, item.quote);

    final sub = container.listen(handinTodoSource.todos, (_, _) {});
    addTearDown(sub.close);
    AgendaTodo todo() => sub.read().value!.single;
    expect(handinTodoSource.owns(todo().id), isTrue);
    expect(todo().openId, saved.id);
    expect(todo().done, isFalse);

    await handinTodoSource.moveDues!(container, {todo().id: TodoDue.at(DateTime(2027, 1, 3, 8))});
    expect(store.book.handins[saved.id]!.due!.at, DateTime(2027, 1, 3, 8));

    await container.read(handinBookProvider.notifier).change(
          saved.id,
          (h) => h.copyWith(records: [HandinRecord(at: now, account: 'ruc', to: h.need.to, subject: '')]),
        );
    expect(todo().doneAt, now);

    await undo();
    expect(store.book.handins, isEmpty);
  });

  test('分享窗口另加的，回到前台重读得到，改的时候也不会盖掉', () async {
    final store = MemoryHandinStore(const HandinBook(nextId: 2).put(paper));
    final container = ProviderContainer(overrides: [handinStoreProvider.overrideWithValue(store)]);
    addTearDown(container.dispose);
    await container.read(handinBookProvider.future);
    store.book = store.book.put(form);
    await container.read(handinBookProvider.notifier).change('hd_1', (h) => h.copyWith(due: () => null));
    expect(store.book.handins.keys, ['hd_1', 'hd_3']);
  });

  test('待办的来源登记了', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    expect(container.read(todoSourcesProvider).map((s) => s.id), contains(AgendaSource.handin));
  });
}
