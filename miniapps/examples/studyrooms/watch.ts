// 盯时段的纯逻辑：一条「盯」空没空、过没过期、按房间合并成几次查询。不碰能力，好测。
import type { Slot } from '../../sdk/rucgo.ts';

export interface Watch {
  id: string;
  room: number;
  roomName: string;
  building: string;
  /** YYYY-MM-DD */
  date: string;
  /** 时段编号，连着的几格。 */
  times: number[];
  /** HH:mm，第一格开始、最后一格结束。 */
  start: string;
  end: string;
  /** waiting 还没空；free 空出来了；booked 约到了。 */
  state: 'waiting' | 'free' | 'booked';
  /** 约到了还要交申请表。 */
  needsForm?: boolean;
  /** 要交申请表时的预约号（spaces.book 返回的 id）。 */
  formId?: number;
}

const pad = (n: number) => String(n).padStart(2, '0');
export const ymd = (d: Date) => `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}`;

/** 时段开始的那一刻（本地时间）。 */
export const startsAt = (w: Pick<Watch, 'date' | 'start'>) => {
  const [y, m, d] = w.date.split('-').map(Number);
  const [hh, mm] = w.start.split(':').map(Number);
  return new Date(y, m - 1, d, hh, mm);
};

/** 已经开始了的不用再盯。 */
export const over = (w: Pick<Watch, 'date' | 'start'>, now = new Date()) => startsAt(w) <= now;

/** 那几格是不是都能约。有一格查不到（时段表变了）算没空。 */
export function allFree(w: Pick<Watch, 'date' | 'times'>, slots: Slot[]): boolean {
  return w.times.every((t) => slots.some((s) => s.date === w.date && s.time === t && s.free));
}

/** 要查的房间，各自从哪天查起、查几天（最多 14）。 */
export function queries(watches: Watch[]): { room: number; from: string; days: number }[] {
  const byRoom = new Map<number, string[]>();
  for (const w of watches) byRoom.set(w.room, [...(byRoom.get(w.room) ?? []), w.date]);
  return [...byRoom].map(([room, dates]) => {
    dates.sort();
    const from = dates[0];
    const span = Math.round((+new Date(dates[dates.length - 1]) - +new Date(from)) / 86400e3) + 1;
    return { room, from, days: Math.min(14, span) };
  });
}

/** 选中的几格是不是连着的（中间没隔开）：一条「盯」只能是一段。 */
export function contiguous(selected: Slot[], day: Slot[]): boolean {
  if (selected.length <= 1) return true;
  const order = day.map((s) => s.time);
  const idx = selected.map((s) => order.indexOf(s.time)).sort((a, b) => a - b);
  return idx.every((v, i) => i === 0 || v === idx[i - 1] + 1);
}

/** 「12月14日 周日」「今天」「明天」。 */
export function dayLabel(date: string, now = new Date()): string {
  const [y, m, d] = date.split('-').map(Number);
  const day = new Date(y, m - 1, d);
  const today = new Date(now.getFullYear(), now.getMonth(), now.getDate());
  const n = Math.round((+day - +today) / 86400e3);
  if (n === 0) return '今天';
  if (n === 1) return '明天';
  if (n === 2) return '后天';
  return `${m}月${d}日`;
}
