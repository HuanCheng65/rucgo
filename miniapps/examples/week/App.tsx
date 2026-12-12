// 周课表：一周的课画在一张表上，点课程看时间地点。示例应用，用来打磨 Canvas。
import { academic, open, resource, state, now, type Timetable } from 'rucgo';
import {
  Page, Section, Row, Stack, Button, Text, Loaded, Canvas, Rect, Segment, Label, type CanvasSize,
} from 'rucgo/ui';
import { blocksOf, dateOf, daysOf, periodsOf, startsOf, weekOf, type Block } from './week.ts';

const WEEKDAYS = ['一', '二', '三', '四', '五', '六', '日'];
const HEAD = 40; // 顶上一行：星期和日期
const SIDE = 36; // 左边一列：节次
const ROW = 52; // 每节的高度

export default function Home() {
  const table = resource(() => academic.timetable());
  return (
    <Page title="周课表" onRefresh={table.reload}>
      <Loaded value={table}>{(t) => <Week t={t} />}</Loaded>
    </Page>
  );
}

function Week({ t }: { t: Timetable }) {
  const time = now('minute');
  const view = state(() => ({ week: weekOf(t, time) }));
  const week = view.week;
  const current = weekOf(t, time);
  const periods = periodsOf(t);
  const height = HEAD + periods * ROW;
  return (
    <Stack gap="m">
      <Stack dir="row" align="center" gap="s">
        <Button flex={1} muted onPress={() => (view.week = Math.max(1, week - 1))} disabled={week <= 1}>上一周</Button>
        <Stack align="center" flex={1}>
          <Text text={`第 ${week} 周`} role="titleMedium" />
          <Text text={week === current ? '本周' : `共 ${t.weeks} 周`} role="labelSmall" tone="secondary" />
        </Stack>
        <Button flex={1} muted onPress={() => (view.week = Math.min(t.weeks, week + 1))} disabled={week >= t.weeks}>下一周</Button>
      </Stack>
      <Canvas height={height} label={`第 ${week} 周课表`}>
        {(size) => grid(t, week, time, size, periods)}
      </Canvas>
    </Stack>
  );
}

/** 表上的全部图形，后画的在上面。 */
function grid(t: Timetable, week: number, now: Date, size: CanvasSize, periods: number) {
  const days = daysOf(t);
  const col = (size.w - SIDE) / days;
  const x = (weekday: number) => SIDE + (weekday - 1) * col;
  const y = (period: number) => HEAD + (period - 1) * ROW;
  const starts = startsOf(t, periods);
  const today = sameDay(dateOf(t, week, ((now.getDay() + 6) % 7) + 1), now) ? ((now.getDay() + 6) % 7) + 1 : null;
  const shapes: JSX.Element[] = [];

  // 今天这一列垫浅底。
  if (today && today <= days) {
    shapes.push(<Rect x={x(today)} y={0} w={col} h={size.h} tone="accent" opacity={0.06} />);
  }
  // 横线：每两节一道实线，中间一道虚线。
  for (let p = 1; p <= periods; p++) {
    shapes.push(<Segment x1={SIDE} y1={y(p)} x2={size.w} y2={y(p)} tone="tertiary" opacity={0.25} width={1} dash={p % 2 === 0 ? 3 : undefined} />);
  }
  // 星期和日期。
  for (let d = 1; d <= days; d++) {
    const date = dateOf(t, week, d);
    const isToday = d === today;
    shapes.push(
      <Label x={x(d) + col / 2} y={6} align="center" text={`周${WEEKDAYS[d - 1]}`} role="labelMedium"
        tone={isToday ? 'accent' : 'primary'} bold={isToday} />,
    );
    if (date) {
      shapes.push(
        <Label x={x(d) + col / 2} y={22} align="center" text={`${date.getMonth() + 1}/${date.getDate()}`} role="labelSmall"
          tone={isToday ? 'accent' : 'tertiary'} numeric />,
      );
    }
  }
  // 节次和开始时间。
  for (let p = 1; p <= periods; p++) {
    shapes.push(<Label x={SIDE / 2} y={y(p) + 8} align="center" text={p} role="labelMedium" tone="secondary" numeric />);
    const start = starts[p - 1];
    if (start) shapes.push(<Label x={SIDE / 2} y={y(p) + 26} align="center" text={start} role="labelSmall" tone="tertiary" numeric />);
  }
  // 课。
  for (const b of blocksOf(t, week)) {
    if (b.meeting.weekday > days) continue;
    const left = x(b.meeting.weekday) + 2;
    const top = y(b.meeting.fromPeriod) + 2;
    const w = col - 4;
    const h = (b.meeting.toPeriod - b.meeting.fromPeriod + 1) * ROW - 4;
    const press = () => open(Detail, { block: b });
    // 先垫一层底色，横线不透过来。
    shapes.push(<Rect x={left} y={top} w={w} h={h} radius="inner" tone="background" />);
    shapes.push(<Rect x={left} y={top} w={w} h={h} radius="inner" tone="accent" opacity={0.14} onPress={press} />);
    const nameLines = Math.max(1, Math.floor((h - 24) / 16));
    shapes.push(
      <Label x={left + 7} y={top + 5} text={b.course.name} role="labelMedium" bold maxWidth={w - 10} maxLines={nameLines} />,
    );
    if (h >= 64) {
      shapes.push(
        <Label x={left + 7} y={top + h - 20} text={shortRoom(b.meeting.room)} role="labelSmall" tone="secondary" maxWidth={w - 10} maxLines={1} />,
      );
    }
  }
  // 此刻：今天这一列里画一道线。
  if (today && today <= days) {
    const at = nowY(now, t, periods, y);
    if (at != null) {
      shapes.push(<Segment x1={x(today)} y1={at} x2={x(today) + col} y2={at} tone="warning" width={2} />);
    }
  }
  return shapes;
}

function Detail({ block }: { block: Block }) {
  const { course, meeting } = block;
  return (
    <Page title={course.name}>
      <Section>
        <Row title="时间" value={`周${WEEKDAYS[meeting.weekday - 1]} ${meeting.start}–${meeting.end}`} />
        <Row title="节次" value={`第 ${meeting.fromPeriod}–${meeting.toPeriod} 节`} />
        <Row title="教室" value={meeting.room || '未安排'} />
        <Row title="教师" value={course.teachers || '未知'} />
        <Row title="周次" value={weeksText(meeting.weeks)} />
      </Section>
    </Page>
  );
}

function sameDay(a: Date | null, b: Date) {
  return !!a && a.getFullYear() === b.getFullYear() && a.getMonth() === b.getMonth() && a.getDate() === b.getDate();
}

/** 格子里只放得下房间号：取最后一段（公共教学一楼 1201 → 1201），详情页写全名。 */
function shortRoom(room: string) {
  const parts = room.trim().split(/\s+/);
  return parts[parts.length - 1] ?? '';
}

/** 1-8,10,12-16 这样的写法。 */
function weeksText(weeks: number[]) {
  const parts: string[] = [];
  for (let i = 0; i < weeks.length; i++) {
    let j = i;
    while (j + 1 < weeks.length && weeks[j + 1] === weeks[j] + 1) j++;
    parts.push(i === j ? `${weeks[i]}` : `${weeks[i]}–${weeks[j]}`);
    i = j;
  }
  return `第 ${parts.join('、')} 周`;
}

/** 此刻落在表上的高度：按读到的各节起止时间插值，不在上课时间段里为 null。 */
function nowY(now: Date, t: Timetable, periods: number, y: (p: number) => number): number | null {
  const minutes = now.getHours() * 60 + now.getMinutes();
  const spans: [number, number, number][] = [];
  for (const c of t.courses) {
    for (const m of c.meetings) {
      const [sh, sm] = m.start.split(':').map(Number);
      const [eh, em] = m.end.split(':').map(Number);
      spans.push([m.fromPeriod, sh * 60 + sm, 0], [m.toPeriod + 1, eh * 60 + em, 1]);
    }
  }
  spans.sort((a, b) => a[1] - b[1]);
  if (!spans.length || minutes < spans[0][1] || minutes > spans[spans.length - 1][1]) return null;
  for (let i = 0; i + 1 < spans.length; i++) {
    const [p0, m0] = spans[i];
    const [p1, m1] = spans[i + 1];
    if (minutes >= m0 && minutes <= m1 && m1 > m0) {
      return y(p0) + ((minutes - m0) / (m1 - m0)) * (y(Math.min(p1, periods + 1)) - y(p0));
    }
  }
  return null;
}
