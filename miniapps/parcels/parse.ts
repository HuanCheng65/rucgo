// 从取件短信里认出取件码、驿站、快递公司、截止时间。规则先行；认不出的交给用户自己看。
// 也认「已取件 / 已签收」：带着取件码就把那件标成已取。

const CARRIERS = ['中通', '圆通', '韵达', '申通', '京东', '顺丰', '邮政', 'EMS', '极兔', '德邦', '丹鸟', '百世'];
const PICKED = /(已取件|已签收|取件成功|已被取出|已领取|已取走|签收成功)/;
const RETURNED = /(已退回|退回寄件人|已退件)/;
const CODE_AFTER = /(?:取件码|提货码|取货码|货码|凭)\s*[:：为是]?\s*([A-Za-z]?\d{1,4}(?:[-－—]\d{1,6}){1,3}|[A-Za-z]?\d{4,8})/;
const CODE_DASHED = /(?:^|[^\d-])(\d{1,3}-\d{1,3}-\d{3,6})(?![\d-])/;
const PLACE = /(?:已到达?|已存入|存放在|到达|放在|已放至|请到|请至|前往)\s*([^，,。；;！!\s【】]{2,30}?(?:驿站|丰巢柜?|快递柜|自提柜|智能柜|派送点|服务站|服务点|快递超市|超市|代收点|菜鸟站|门卫|收发室))/;
const DEADLINE = /(\d{1,2})月(\d{1,2})[日号](?:\s*(\d{1,2})(?:[:：点](\d{2})?)?)?[^，。,]{0,6}前/;
// 认得出是快递短信的关键词。读短信时先用它们在本机筛。
export const KEYWORDS = ['取件码', '提货码', '取货码', '驿站', '丰巢', '快递柜', '已签收', '已取件', '包裹'];

function brand(text: string): string | null {
  const m = text.match(/^\s*【([^】]{2,12})】/) || text.match(/【([^】]{2,12})】\s*$/);
  return m ? m[1] : null;
}

function normalizeCode(code: string): string {
  return code.replace(/[－—]/g, '-').toUpperCase();
}

export type Parsed =
  | { kind: 'arrived'; code: string; station: string | null; carrier: string | null; deadline: Date | null }
  | { kind: 'picked' | 'returned'; code: string | null };

/**
 * 认一条短信。返回：
 *   {kind: 'arrived', code, station, carrier, deadline}  到件
 *   {kind: 'picked', code}                               已取（code 可能为 null）
 *   {kind: 'returned', code}
 *   null                                                 不是快递短信或认不出
 * at 是短信时间（Date），用来补截止日期的年份。deadline 是 Date。
 */
export function parseSms(text: string, at = new Date()): Parsed | null {
  if (!text) return null;
  const codeMatch = text.match(CODE_AFTER) || text.match(CODE_DASHED);
  const code = codeMatch ? normalizeCode(codeMatch[1]) : null;
  if (PICKED.test(text)) return { kind: 'picked', code };
  if (RETURNED.test(text)) return { kind: 'returned', code };
  if (!code) return null;
  const place = text.match(PLACE);
  const station = place ? place[1].replace(/^(中国人民大学|人民大学|人大)/, '') : brand(text);
  const carrier = CARRIERS.find((c) => text.includes(c)) || null;
  let deadline: Date | null = null;
  const d = text.match(DEADLINE);
  if (d) {
    const year = at.getFullYear();
    const hour = d[3] ? Number(d[3]) : 23;
    const minute = d[4] ? Number(d[4]) : d[3] ? 0 : 59;
    let when = new Date(year, Number(d[1]) - 1, Number(d[2]), hour, minute);
    // 12 月收到写着 1 月 3 日前的，是明年。
    if (when.getTime() < at.getTime() - 180 * 86400e3) when = new Date(year + 1, Number(d[1]) - 1, Number(d[2]), hour, minute);
    deadline = when;
  }
  return { kind: 'arrived', code, station, carrier, deadline };
}
