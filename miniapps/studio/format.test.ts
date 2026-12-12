// SDK 的 format 与 days.due：写出来的字合 docs/design.md 第七章（空格、¥、千分位）。
import { test } from 'node:test';
import assert from 'node:assert/strict';

// SDK 载入时会调运行时（建响应式对象等），这里只测纯函数：给一个什么都接住的假运行时。
(globalThis as any).rucgo = new Proxy({}, {
  get: (_, name) => (x?: unknown) => (name === 'reactive' ? x : Promise.resolve(undefined)),
});
const { format, days } = await import('../sdk/rucgo.ts');

test('金额', () => {
  assert.equal(format.money(12.5), '¥12.50');
  assert.equal(format.money(1234), '¥1,234.00');
  assert.equal(format.money(-16.8), '-¥16.80');
  assert.equal(format.money(2, { sign: true }), '+¥2.00');
  assert.equal(format.money(0, { sign: true }), '¥0.00');
  assert.equal(format.money(1234567.891), '¥1,234,567.89');
});

test('数与百分数', () => {
  assert.equal(format.number(1234.5), '1,234.5');
  assert.equal(format.number(1234.504), '1,234.5');
  assert.equal(format.number(3), '3');
  assert.equal(format.number(100), '100');
  assert.equal(format.number(2.0, 1), '2');
  assert.equal(format.number(-1234.25), '-1,234.25');
  assert.equal(format.number(-0.001), '0');
  assert.equal(format.number(3.14159, 1), '3.1');
  assert.equal(format.percent(0.62), '62%');
  assert.equal(format.percent(0.625, 1), '62.5%');
});

test('日期与钟点', () => {
  const now = new Date(2026, 11, 12, 20, 0);
  assert.equal(format.date(new Date(2026, 11, 13), now), '12月13日');
  assert.equal(format.date(new Date(2025, 0, 3), now), '2025年1月3日');
  assert.equal(format.time(new Date(2026, 11, 12, 18, 5), now), '今天 18:05');
  assert.equal(format.time(new Date(2026, 11, 13, 8, 30), now), '明天 08:30');
  assert.equal(format.time(new Date(2026, 11, 11, 21, 10), now), '昨天 21:10');
  assert.equal(format.time(new Date(2026, 11, 20, 9, 0), now), '12月20日 09:00');
  assert.equal(format.time('2026-12-20T09:00:00', now), '12月20日 09:00');
  assert.equal(format.clock(new Date(2026, 11, 12, 7, 3)), '07:03');
  assert.equal(format.weekday(new Date(2026, 11, 16)), '周三');
});

test('截止时间：数字和「前」之间有空格', () => {
  const now = new Date(2026, 11, 12, 9, 0);
  assert.equal(days.due(new Date(2026, 11, 12, 18, 0), now), '今天 18:00 前');
  assert.equal(days.due(new Date(2026, 11, 13, 23, 59), now), '明天前');
  assert.equal(days.due(new Date(2026, 11, 20, 18, 0), now), '12月20日前');
  assert.equal(days.due(new Date(2026, 11, 11, 18, 0), now), '已过期');
});
