// 缺勤记录：课程详情里加一行「缺勤」，点开记录或删除；日程页的课程块里标出缺过几次。
// 示例应用，用来试往课程块与详情里加东西，和放进 App 页面里的按钮打开应用自己的页面。
import { stored, wrap, open, confirm, format, type CourseDetail } from 'rucgo';
import { Page, Section, Row, Text, Button } from 'rucgo/ui';

interface Absence {
  id: string;
  /** 课的编号；课表里对不上的课没有，用课名。 */
  course: string;
  name: string;
  /** YYYY-MM-DD */
  date: string;
}

const absences = stored<Absence[]>('absences', []);

const keyOf = (c: { course?: string; name: string }) => c.course ?? c.name;
const of = (course: string) => absences.filter((a) => a.course === course);

wrap('agenda.lesson@1', (lesson, Original) => {
  const count = of(keyOf(lesson)).length;
  return (
    <Original>
      <Original.BelowInfo>{count > 0 && <Text>{`缺 ${count} 次`}</Text>}</Original.BelowInfo>
    </Original>
  );
});

wrap('agenda.lesson.detail@1', (c, Original) => (
  <Original>
    <Row title="缺勤" value={`${of(keyOf(c)).length} 次`} onPress={() => open(Records, { detail: c })} />
  </Original>
));

function add(c: CourseDetail, date: string) {
  absences.push({ id: `${keyOf(c)} ${date}`, course: keyOf(c), name: c.name, date });
}

async function remove(a: Absence) {
  if (!(await confirm({ title: '删除缺勤记录', message: `${a.name}，${format.date(a.date)}`, action: '删除' }))) return;
  absences.splice(absences.indexOf(a), 1);
}

function Records({ detail }: { detail: CourseDetail }) {
  const list = of(keyOf(detail)).sort((a, b) => b.date.localeCompare(a.date));
  const { date } = detail;
  return (
    <Page title={detail.name}>
      <Section title="缺勤记录" empty="暂无缺勤记录">
        {list.map((a) => (
          <Row key={a.id} title={format.date(a.date)} onPress={() => remove(a)} swipe={[{ label: '删除', onPress: () => remove(a) }]} />
        ))}
      </Section>
      {date && !list.some((a) => a.date === date) && (
        <Button primary onPress={() => add(detail, date)}>{`记录 ${format.date(date)} 缺勤`}</Button>
      )}
    </Page>
  );
}

export default function Home() {
  const courses = [...new Set(absences.map((a) => a.course))];
  return (
    <Page title="缺勤记录">
      <Section empty="暂无缺勤记录，可在日程页点开一节课添加">
        {courses.map((c) => (
          <Row key={c} title={of(c)[0].name} value={`${of(c).length} 次`} />
        ))}
      </Section>
    </Page>
  );
}
