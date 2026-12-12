import { test } from 'node:test';
import assert from 'node:assert';
import { blocksOf, dateOf, daysOf, periodsOf, weekOf } from './week.ts';

const t = {
  term: { code: '2026-1', name: '2026–2027 学年秋季学期' },
  firstMonday: '2026-09-07',
  weeks: 18,
  courses: [
    {
      code: 'C1', name: '机器学习', className: '1', teachers: '张老师', campus: '中关村',
      meetings: [{ weekday: 2, fromPeriod: 3, toPeriod: 4, start: '10:00', end: '11:35', room: '公教一楼 1201', weeks: [1, 2, 3] }],
    },
    {
      code: 'C2', name: '数据库', className: '1', teachers: '李老师', campus: '中关村',
      meetings: [{ weekday: 6, fromPeriod: 12, toPeriod: 14, start: '18:00', end: '20:25', room: '理工楼 101', weeks: [2] }],
    },
  ],
};

test('周次', () => {
  assert.equal(weekOf(t, new Date(2026, 8, 7)), 1);
  assert.equal(weekOf(t, new Date(2026, 8, 13, 23)), 1);
  assert.equal(weekOf(t, new Date(2026, 8, 14)), 2);
  assert.equal(weekOf(t, new Date(2026, 7, 1)), 1);
  assert.equal(weekOf(t, new Date(2027, 5, 1)), 18);
  assert.equal(weekOf({ firstMonday: null, weeks: 18 }, new Date()), 1);
});

test('日期', () => {
  assert.deepEqual(dateOf(t, 2, 3), new Date(2026, 8, 16));
});

test('每周的课', () => {
  assert.equal(blocksOf(t, 1).length, 1);
  assert.equal(blocksOf(t, 2).length, 2);
  assert.equal(periodsOf(t), 14);
  assert.equal(daysOf(t), 7);
});
