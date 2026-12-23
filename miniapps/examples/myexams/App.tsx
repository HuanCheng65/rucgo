// 我的考试：自己记考试，把 App 里和考试有关的地方整个换成自己的。示例应用，用来试代替名单里的一项：服务页图标、
// 今天页磁贴、日程来源、「此刻」、提醒，停用后都回到原来的。
import { stored, state, permission, provide, replace, notifications, tile, open, back } from 'rucgo';
import { Page, Section, Row, Field, Tile, Text, Stack } from 'rucgo/ui';

replace('services.exams');
replace('today.tiles.exams');
replace('agenda.sources.exams');
replace('today.now.exams');
replace('reminders.exams');

interface Exam {
  id: string;
  course: string;
  room: string;
  /** YYYY-MM-DDTHH:mm */
  start: string;
  end: string;
}

const exams = stored<Exam[]>('exams', []);
const sorted = () => [...exams].sort((a, b) => a.start.localeCompare(b.start));
const before = (time: string, minutes: number) => new Date(new Date(time).getTime() - minutes * 60_000);
const local = (d: Date) => {
  const two = (n: number) => String(n).padStart(2, '0');
  return `${d.getFullYear()}-${two(d.getMonth() + 1)}-${two(d.getDate())}T${two(d.getHours())}:${two(d.getMinutes())}`;
};

provide('agenda.events@1', ({ from, to }) =>
  exams
    .filter((e) => e.start.slice(0, 10) >= from && e.start.slice(0, 10) <= to)
    .map((e) => ({ id: e.id, title: `${e.course}考试`, start: e.start, end: e.end, place: e.room })),
);

// 考前一天出现在「此刻」，考完收起。
provide('today.now@1', () =>
  exams.map((e) => ({
    id: e.id,
    label: '考试',
    title: [e.course, e.room].filter(Boolean).join(' · '),
    at: e.start,
    from: local(before(e.start, 24 * 60)),
    until: e.end,
  })),
);

notifications(() => exams.map((e) => ({ id: e.id, at: before(e.start, 60), title: `${e.course}考试`, body: e.room })));

tile(() => {
  const [next] = sorted();
  return (
    <Tile>
      {next ? (
        <Stack>
          <Text role="labelMedium" text={next.course} />
          <Text role="bodySmall" tone="secondary" text={next.start.replace('T', ' ').slice(5)} />
        </Stack>
      ) : (
        <Text role="bodySmall" tone="secondary" text="暂无考试" />
      )}
    </Tile>
  );
});

function Edit() {
  const draft = state({ course: '', room: '', date: '', from: '', to: '' });
  return (
    <Page
      title="添加考试"
      footer={{
        label: '添加',
        disabled: !draft.course.trim() || !draft.date || !draft.from || !draft.to,
        onPress: async () => {
          exams.push({
            id: String(Date.now()),
            course: draft.course.trim(),
            room: draft.room.trim(),
            start: `${draft.date}T${draft.from}`,
            end: `${draft.date}T${draft.to}`,
          });
          back();
          await permission('notify').request();
        },
      }}
    >
      <Section>
        <Field label="课程" type="text" value={draft.course} onChange={(v) => (draft.course = v)} />
        <Field label="考场" type="text" value={draft.room} onChange={(v) => (draft.room = v)} />
        <Field label="日期" type="date" value={draft.date} onChange={(v) => (draft.date = v)} />
        <Field label="开始" type="time" value={draft.from} onChange={(v) => (draft.from = v)} />
        <Field label="结束" type="time" value={draft.to} onChange={(v) => (draft.to = v)} />
      </Section>
    </Page>
  );
}

export default function Home() {
  return (
    <Page title="我的考试" actions={[{ icon: 'add', label: '添加', to: Edit }]}>
      <Section empty="暂无考试">
        {sorted().map((e) => (
          <Row key={e.id} title={e.course} meta={[e.start.replace('T', ' '), e.room].filter(Boolean)} />
        ))}
      </Section>
    </Page>
  );
}
