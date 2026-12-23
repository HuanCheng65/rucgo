// 借还登记：借来的东西到期前要还。示例应用，用来试把应用的事列进待办、日程（provide），往待办里
// 添加并知道用户勾选了没有（todos.add、on('todo')），改 App 给的日程（after），公开有结果的动作。
import { stored, state, provide, after, on, todos, action, view, open, back, s, toast } from 'rucgo';
import { Page, Section, Row, Field, Button, Message, Stack } from 'rucgo/ui';

interface Loan {
  id: string;
  what: string;
  /** 还给谁、在哪里。 */
  to: string;
  /** YYYY-MM-DD */
  due: string;
  /** 约好的归还时间，YYYY-MM-DDTHH:mm；没约是空的。 */
  meet: string;
  returned: boolean;
  /** 归还前的准备：在用户待办里的编号，做完了是 true。 */
  prep?: { todo: string; done: boolean };
}

const loans = stored<Loan[]>('loans', []);
const unreturned = () => loans.filter((l) => !l.returned);

// 到期的列进待办；还了就不再返回，自己消失。
provide('agenda.todos@1', () => unreturned().map((l) => ({ id: l.id, title: `归还${l.what}`, due: l.due })));

// 约好时间的列进日程。
provide('agenda.events@1', ({ from, to }) =>
  unreturned()
    .filter((l) => l.meet && l.meet.slice(0, 10) >= from && l.meet.slice(0, 10) <= to)
    .map((l) => ({ id: l.id, title: `归还${l.what}`, start: l.meet, place: l.to })),
);

// 借了东西要在考试前还的：考试后面写上。
after('agenda.events@1', (events) =>
  events.map((e) => {
    const same = e.kind === 'exam' && unreturned().find((l) => l.due === e.start.slice(0, 10));
    return same ? { ...e, title: `${e.title}（带上${same.what}）` } : e;
  }),
);

on('todo', null, (t) => {
  const loan = loans.find((l) => l.prep?.todo === t.todoId);
  if (!loan) return;
  if (t.status === 'removed') loan.prep = undefined;
  else loan.prep = { todo: t.todoId, done: t.status === 'done' };
});

async function prepare(loan: Loan) {
  const todo = await todos.add({ title: `找出${loan.what}`, due: loan.due });
  loan.prep = { todo, done: false };
}

function giveBack(loan: Loan) {
  loan.returned = true;
}

export const borrowed = view(() => unreturned().map(({ what, to, due }) => ({ what, to, due })), {
  describe: '还没归还的东西',
  type: s.list({ what: s.string(), to: s.string('还给谁、在哪里'), due: s.string('YYYY-MM-DD') }),
});

export const markReturned = action(
  { describe: '把借来的一样东西标为已归还', input: s.object({ what: s.string('东西的名字') }), output: s.object({ left: s.number('还有几样没还') }) },
  ({ what }) => {
    const loan = unreturned().find((l) => l.what === what);
    if (!loan) throw new Error(`没有借来的「${what}」`);
    giveBack(loan);
    return { left: unreturned().length };
  },
);

export default function Home() {
  const list = unreturned();
  return (
    <Page title="借还登记" actions={[{ icon: 'add', label: '添加', to: Add }]}>
      {list.length === 0 && <Message kind="empty" text="暂无要归还的东西" />}
      <Section>
        {list.map((l) => (
          <Row key={l.id} title={l.what} meta={[l.to, `${l.due} 前归还`]} onPress={() => open(Detail, { id: l.id })} />
        ))}
      </Section>
    </Page>
  );
}

function Detail({ id }: { id: string }) {
  const loan = loans.find((l) => l.id === id);
  if (!loan) return null;
  return (
    <Page title={loan.what}>
      <Section>
        <Row title="归还期限" value={loan.due} />
        <Row title="归还给" value={loan.to} />
        <Row title="准备事项" value={!loan.prep ? '未添加' : loan.prep.done ? '已完成' : '待完成'} />
      </Section>
      <Stack dir="row" gap="s">
        {!loan.prep && (
          <Button flex={1} muted onPress={() => prepare(loan)}>
            添加准备事项
          </Button>
        )}
        <Button
          flex={1}
          primary
          onPress={() => {
            giveBack(loan);
            back();
            toast('已归还');
          }}
        >
          标为已归还
        </Button>
      </Stack>
    </Page>
  );
}

function Add() {
  const form = state({ what: '', to: '', due: '' });
  const save = () => {
    loans.push({ id: String(Date.now()), what: form.what.trim(), to: form.to.trim(), due: form.due, meet: '', returned: false });
    back();
  };
  return (
    <Page title="添加" footer={{ label: '添加', disabled: !form.what.trim() || !form.due, onPress: save }}>
      <Section>
        <Field label="东西" type="text" value={form.what} onChange={(v) => (form.what = v)} />
        <Field label="归还给" type="text" value={form.to} onChange={(v) => (form.to = v)} />
        <Field label="归还期限" type="date" value={form.due} onChange={(v) => (form.due = v)} />
      </Section>
    </Page>
  );
}
