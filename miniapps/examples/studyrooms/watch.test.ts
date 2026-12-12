import { test } from 'node:test';
import assert from 'node:assert/strict';
import { allFree, contiguous, dayLabel, over, queries, type Watch } from './watch.ts';

const slot = (date: string, time: number, free: boolean) => ({ date, time, start: '', end: '', free, left: free ? 1 : 0 });
const watch = (p: Partial<Watch>): Watch => ({
  id: 'w', room: 1, roomName: '', building: '', date: '2026-12-14', times: [3], start: '14:00', end: '15:00',
  state: 'waiting', ...p,
});

test('几格都能约才算空', () => {
  const slots = [slot('2026-12-14', 3, true), slot('2026-12-14', 4, false), slot('2026-12-15', 4, true)];
  assert.equal(allFree(watch({ times: [3] }), slots), true);
  assert.equal(allFree(watch({ times: [3, 4] }), slots), false);
  assert.equal(allFree(watch({ times: [9] }), slots), false);
});

test('同一间房合成一次查询，跨度按日期算', () => {
  const q = queries([
    watch({ room: 1, date: '2026-12-16' }),
    watch({ room: 2, date: '2026-12-14' }),
    watch({ room: 1, date: '2026-12-14' }),
  ]);
  assert.deepEqual(q, [
    { room: 1, from: '2026-12-14', days: 3 },
    { room: 2, from: '2026-12-14', days: 1 },
  ]);
});

test('开始了就算过了', () => {
  assert.equal(over(watch({}), new Date(2026, 11, 14, 13, 59)), false);
  assert.equal(over(watch({}), new Date(2026, 11, 14, 14, 0)), true);
});

test('选的几格要连着', () => {
  const day = [1, 2, 3, 4].map((t) => slot('d', t, true));
  assert.equal(contiguous([day[1], day[2]], day), true);
  assert.equal(contiguous([day[0], day[2]], day), false);
});

test('日期写法', () => {
  const now = new Date(2026, 11, 11, 20);
  assert.equal(dayLabel('2026-12-11', now), '今天');
  assert.equal(dayLabel('2026-12-12', now), '明天');
  assert.equal(dayLabel('2026-12-20', now), '12月20日');
});
