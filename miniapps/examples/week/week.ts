// 周次与日期的推算，和界面分开，便于测试。
import type { Timetable } from 'rucgo';

export type Course = Timetable['courses'][number];
export type Meeting = Course['meetings'][number];

const DAY = 86400000;

function parse(ymd: string): Date {
  const [y, m, d] = ymd.split('-').map(Number);
  return new Date(y, m - 1, d);
}

/** today 落在第几周；不在学期内时取最近的一端。推不出第一周时为 1。 */
export function weekOf(t: Pick<Timetable, 'firstMonday' | 'weeks'>, today: Date): number {
  if (!t.firstMonday) return 1;
  const start = parse(t.firstMonday);
  const days = Math.floor((new Date(today.getFullYear(), today.getMonth(), today.getDate()).getTime() - start.getTime()) / DAY);
  const week = Math.floor(days / 7) + 1;
  return Math.min(Math.max(week, 1), Math.max(t.weeks, 1));
}

/** 第 week 周星期 weekday（1–7）的日期；推不出时为 null。 */
export function dateOf(t: Pick<Timetable, 'firstMonday'>, week: number, weekday: number): Date | null {
  if (!t.firstMonday) return null;
  const d = parse(t.firstMonday);
  d.setDate(d.getDate() + (week - 1) * 7 + weekday - 1);
  return d;
}

export interface Block {
  course: Course;
  meeting: Meeting;
}

/** 第 week 周有课的每一段。 */
export function blocksOf(t: Timetable, week: number): Block[] {
  const out: Block[] = [];
  for (const course of t.courses) {
    for (const meeting of course.meetings) {
      if (meeting.weeks.includes(week)) out.push({ course, meeting });
    }
  }
  return out;
}

/** 表上画几节：至少 12 节，有更晚的课就画到那一节。 */
export function periodsOf(t: Timetable): number {
  let last = 12;
  for (const c of t.courses) for (const m of c.meetings) last = Math.max(last, m.toPeriod);
  return last;
}

/** 周末有课才画七列，否则五列。 */
export function daysOf(t: Timetable): number {
  return t.courses.some((c) => c.meetings.some((m) => m.weekday > 5)) ? 7 : 5;
}

/** 各节的开始时间（从课里读到的），没读到的节为 null。 */
export function startsOf(t: Timetable, periods: number): (string | null)[] {
  const out: (string | null)[] = Array.from({ length: periods }, () => null);
  for (const c of t.courses) {
    for (const m of c.meetings) if (m.fromPeriod >= 1 && m.fromPeriod <= periods) out[m.fromPeriod - 1] ??= m.start;
  }
  return out;
}
