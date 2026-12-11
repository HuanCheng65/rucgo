import { test } from 'node:test';
import assert from 'node:assert/strict';
import { parseSms } from './parse.js';

const at = new Date(2026, 11, 11, 10);

test('菜鸟驿站', () => {
  assert.deepEqual(
    parseSms('【菜鸟驿站】您的中通包裹已到中国人民大学东门菜鸟驿站，请凭6-2-3017及时取件。有疑问联系18800000000', at),
    { kind: 'arrived', code: '6-2-3017', station: '东门菜鸟驿站', carrier: '中通', deadline: null });
});

test('丰巢带截止时间', () => {
  const r = parseSms('【丰巢】您的快递已存入知行楼3号丰巢柜，取件码12345678，请于12月13日18:00前取件，超时将收取保管费。', at);
  assert.equal(r.code, '12345678');
  assert.equal(r.station, '知行楼3号丰巢柜');
  assert.equal(new Date(r.deadline).getDate(), 13);
  assert.equal(new Date(r.deadline).getHours(), 18);
});

test('京东派送点、冒号写法', () => {
  const r = parseSms('【京东快递】您的订单已到达品园京东派送点，取件码：3-1-0442，营业时间9:00-21:00。', at);
  assert.equal(r.code, '3-1-0442');
  assert.equal(r.station, '品园京东派送点');
  assert.equal(r.carrier, '京东');
});

test('字母开头的码、跨年的截止日', () => {
  const r = parseSms('【妈妈驿站】取件码A12-3456，请到西区妈妈驿站领取，1月3日前有效。', at);
  assert.equal(r.code, 'A12-3456');
  assert.equal(r.station, '西区妈妈驿站');
  assert.equal(new Date(r.deadline).getFullYear(), 2027);
});

test('已取件、已签收', () => {
  assert.deepEqual(parseSms('【菜鸟驿站】您的包裹6-2-3017已取件，感谢使用。', at), { kind: 'picked', code: '6-2-3017' });
  assert.equal(parseSms('【顺丰速运】您的快件已签收，签收人：本人。', at).kind, 'picked');
});

test('不是快递短信', () => {
  assert.equal(parseSms('您的验证码是 123456，5 分钟内有效。', at), null);
  assert.equal(parseSms('【中国人民大学】明天停水通知', at), null);
});
