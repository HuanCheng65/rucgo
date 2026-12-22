// 调课：老师临时把某一次课挪到别的时间、换教室或停课，记在这里，课表、日程、上课提醒、
// Remi 一起变。示例应用，用来试改 App 的数据（after 改课表）。
import { stored, state, resource, after, academic, open, back, type TimetableData, type CourseMeeting } from 'rucgo';
import { Page, Section, Row, Field, Button, Message, Loaded, Stack } from 'rucgo/ui';

interface Slot {
  /** YYYY-MM-DD */
  date: string;
  fromPeriod: number;
  toPeriod: number;
  room: string;
}
interface Change {
  id: string;
  course: string;
  /** 原来是哪一天的课，YYYY-MM-DD。 */
  date: string;
  /** 改到什么时候；停课是 null。 */
  to: Slot | null;
}

const changes = stored<Change[]>('changes', []);

/** 日期是第几周、星期几。 */
function place(date: string, firstMonday: string) {
  const days = Math.round((Date.parse(date + 'T00:00:00Z') - Date.parse(firstMonday + 'T00:00:00Z')) / 86400000);
  return { week: Math.floor(days / 7) + 1, weekday: (((days % 7) + 7) % 7) + 1 };
}

function apply(table: TimetableData, change: Change): TimetableData {
  if (!table.firstMonday) return table;
  const from = place(change.date, table.firstMonday);
  const at = change.to && place(change.to.date, table.firstMonday);
  const hit = (m: CourseMeeting) => m.weekday === from.weekday && m.weeks.includes(from.week);
  return {
    ...table,
    courses: table.courses.map((c) => {
      if (c.name !== change.course || !c.meetings.some(hit)) return c;
      const meetings = c.meetings
        .map((m) => (hit(m) ? { ...m, weeks: m.weeks.filter((w) => w !== from.week) } : m))
        .filter((m) => m.weeks.length > 0);
      if (change.to && at && at.week >= 1) {
        const { fromPeriod, toPeriod, room } = change.to;
        meetings.push({ weekday: at.weekday, fromPeriod, toPeriod, room, weeks: [at.week] });
      }
      return { ...c, meetings };
    }),
  };
}

after('data.timetable@1', (table) => changes.reduce(apply, table));

const day = (date: string) => {
  const d = new Date(date + 'T00:00:00');
  return `${d.getMonth() + 1}月${d.getDate()}日 周${'日一二三四五六'[d.getDay()]}`;
};
const periods = (s: Slot) => (s.fromPeriod === s.toPeriod ? `第 ${s.fromPeriod} 节` : `第 ${s.fromPeriod}-${s.toPeriod} 节`);

export default function Home() {
  return (
    <Page title="调课" actions={[{ icon: 'add', label: '添加调课', to: Add }]}>
      {changes.length === 0 && <Message kind="empty" text="暂无调课" />}
      <Section>
        {changes.map((c) => (
          <Row
            key={c.id}
            title={c.course}
            meta={[`原 ${day(c.date)}`, c.to && `改到 ${day(c.to.date)} ${periods(c.to)}`, c.to?.room]}
            value={c.to ? undefined : '停课'}
            swipe={[{ label: '删除', icon: 'delete', tone: 'accent', onPress: () => changes.splice(changes.indexOf(c), 1) }]}
          />
        ))}
      </Section>
    </Page>
  );
}

function Add() {
  const table = resource(() => academic.timetable());
  return (
    <Page title="添加调课">
      <Loaded value={table}>{(t) => <Form courses={[...new Set(t.courses.map((c) => c.name))]} />}</Loaded>
    </Page>
  );
}

function Form({ courses }: { courses: string[] }) {
  const form = state({
    course: courses[0] ?? '',
    date: '',
    kind: 'move',
    toDate: '',
    from: null as number | null,
    to: null as number | null,
    room: '',
  });
  const moving = form.kind === 'move';
  const badPeriods = form.from != null && form.to != null && form.from > form.to;
  const ready =
    form.course && form.date && (!moving || (form.toDate && form.from != null && form.to != null && !badPeriods));
  const save = () => {
    changes.push({
      id: String(Date.now()),
      course: form.course,
      date: form.date,
      to: moving ? { date: form.toDate, fromPeriod: form.from!, toPeriod: form.to!, room: form.room.trim() } : null,
    });
    back();
  };
  return (
    <Stack>
      <Section>
        <Field label="课程" type="select" options={courses} value={form.course} onChange={(v) => (form.course = v)} />
        <Field label="原上课日期" type="date" value={form.date} onChange={(v) => (form.date = v)} />
        <Field
          label="调整"
          type="select"
          options={[{ value: 'move', label: '改时间' }, { value: 'cancel', label: '停课' }]}
          value={form.kind}
          onChange={(v) => (form.kind = v)}
        />
      </Section>
      {moving && (
        <Section title="改到">
          <Field label="日期" type="date" value={form.toDate} onChange={(v) => (form.toDate = v)} />
          <Field label="开始节次" type="number" value={form.from} onChange={(v) => (form.from = v)} />
          <Field label="结束节次" type="number" value={form.to} onChange={(v) => (form.to = v)}
            error={badPeriods ? '不能早于开始节次' : null} />
          <Field label="教室" type="text" value={form.room} onChange={(v) => (form.room = v)} />
        </Section>
      )}
      <Button primary disabled={!ready} onPress={save}>保存</Button>
    </Stack>
  );
}
