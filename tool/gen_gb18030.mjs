// 生成 lib/net/gb18030_table.dart：GB18030（含 GBK）的两字节索引与四字节区间表。
// 用 Node 自带的 ICU 解码器（与浏览器一致）逐个码位解出来，不手抄表。
//   node tool/gen_gb18030.mjs > lib/net/gb18030_table.dart
const dec = new TextDecoder('gb18030');

// 两字节：lead 0x81–0xFE，trail 0x40–0x7E、0x80–0xFE，指针 = (lead-0x81)*190 + (trail - (trail<0x7F?0x40:0x41))。
let index = '';
for (let pointer = 0; pointer < 126 * 190; pointer++) {
  const lead = 0x81 + Math.floor(pointer / 190);
  const t = pointer % 190;
  const trail = t + (t < 0x3f ? 0x40 : 0x41);
  const s = dec.decode(new Uint8Array([lead, trail]));
  index += [...s].length === 1 ? s : '�';
}

// 四字节（BMP 部分）：指针 0–39419 连续段压成 [起点指针, 起点码位]。
function fourByte(pointer) {
  const b1 = Math.floor(pointer / 12600), r1 = pointer % 12600;
  const b2 = Math.floor(r1 / 1260), r2 = r1 % 1260;
  const b3 = Math.floor(r2 / 10), b4 = r2 % 10;
  return dec.decode(new Uint8Array([0x81 + b1, 0x30 + b2, 0x81 + b3, 0x30 + b4]));
}
const ranges = [];
let prev = null;
for (let p = 0; p <= 39419; p++) {
  const s = fourByte(p);
  const cp = s.length === 1 ? s.charCodeAt(0) : null;
  if (cp === null || cp === 0xfffd) { prev = null; continue; }
  if (prev === null || cp !== prev + 1) ranges.push([p, cp]);
  prev = cp;
}

const esc = (s) => {
  let out = '';
  for (const ch of s) {
    const c = ch.codePointAt(0);
    if (ch === '\\' || ch === "'" || ch === '$') out += '\\' + ch;
    else if (c < 0x20 || (c >= 0x7f && c <= 0x9f) || c === 0x2028 || c === 0x2029 || (c >= 0xd800 && c <= 0xdfff)) out += '\\u{' + c.toString(16) + '}';
    else out += ch;
  }
  return out;
};

const lines = [];
lines.push('// 由 tool/gen_gb18030.mjs 生成，不要手改。');
lines.push('// ignore_for_file: lines_longer_than_80_chars');
lines.push('');
lines.push('/// GB18030 两字节索引：第 (lead-0x81)*190 + (trail - (trail<0x7F?0x40:0x41)) 个字符，没有的是 U+FFFD。');
lines.push('const gb18030Index =');
for (let i = 0; i < index.length; i += 100) lines.push("    '" + esc(index.slice(i, i + 100)) + "'" + (i + 100 >= index.length ? ';' : ''));
lines.push('');
lines.push('/// GB18030 四字节区间：[起点指针, 起点码位]，按指针升序。');
lines.push('const gb18030Ranges = <int>[');
for (let i = 0; i < ranges.length; i += 8) lines.push('  ' + ranges.slice(i, i + 8).map(([p, c]) => `${p}, 0x${c.toString(16)}`).join(', ') + ',');
lines.push('];');
process.stdout.write(lines.join('\n') + '\n');
