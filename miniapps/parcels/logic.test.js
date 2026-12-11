import { test } from 'node:test';
import assert from 'node:assert/strict';
import { archiveStale, pinActions, applyAction } from './logic.js';

const now = new Date(2026, 11, 11, 12);
const day = 86400e3;
const iso = (t) => new Date(t).toISOString();

test('过期一天、放了 7 天的收进历史，其余不动', () => {
  const list = [
    { id: 'a', status: 'todo', deadline: iso(now - 2 * day), arrivedAt: iso(now - 3 * day) },
    { id: 'b', status: 'todo', deadline: iso(now - day / 2), arrivedAt: iso(now - 3 * day) },
    { id: 'c', status: 'todo', deadline: null, arrivedAt: iso(now - 8 * day) },
    { id: 'd', status: 'todo', deadline: null, arrivedAt: iso(now - 6 * day) },
    { id: 'e', status: 'done', deadline: null, arrivedAt: iso(now - 30 * day) },
  ];
  const out = archiveStale(list, now);
  assert.deepEqual(out.map((p) => p.status), ['stale', 'todo', 'stale', 'todo', 'done']);
  assert.equal(archiveStale(out, now), out);
});

test('通知按钮：一件给「已取」，几件给「都取了」', () => {
  assert.deepEqual(pinActions([{ id: 'x' }]), [{ id: 'done:x', label: '已取' }]);
  assert.deepEqual(pinActions([{ id: 'x' }, { id: 'y' }]), [{ id: 'done:all', label: '都取了' }]);
});

test('按按钮改清单', () => {
  const list = [{ id: 'x', status: 'todo' }, { id: 'y', status: 'todo' }, { id: 'z', status: 'stale' }];
  assert.deepEqual(applyAction(list, 'done:y', now).map((p) => p.status), ['todo', 'done', 'stale']);
  assert.deepEqual(applyAction(list, 'done:all', now).map((p) => p.status), ['done', 'done', 'stale']);
  assert.equal(applyAction(list, 'other', now), list);
});
