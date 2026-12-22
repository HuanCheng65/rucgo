// 重新取字体子集：思源黑体只取 src.html 里出现的字，Material Symbols 只取 ICONS 里的图标。
// 需要能访问 fonts.googleapis.com。用法：node subset-fonts.mjs
import { readFileSync, writeFileSync, readdirSync } from 'node:fs';

const ICONS = ["account_balance", "add", "apps", "arrow_back", "arrow_downward", "arrow_outward", "assignment", "auto_awesome", "badge", "bar_chart", "battery_full", "bolt", "build", "calendar_today", "campaign", "chat", "check", "chevron_left", "chevron_right", "credit_card", "directions_bike", "directions_walk", "donut_large", "download", "edit_calendar", "event_note", "event_seat", "expand_more", "extension", "fitness_center", "forum", "grading", "grid_view", "groups", "history", "key", "local_activity", "local_grocery_store", "manage_search", "map", "meeting_room", "navigation", "near_me", "newspaper", "notifications", "open_in_browser", "package_2", "payments", "qr_code_2", "qr_code_scanner", "rate_review", "receipt_long", "restaurant", "schedule", "signal_cellular_alt", "smartphone", "sms", "sports_tennis", "travel_explore", "tune", "verified_user", "view_week", "water_drop", "wifi"];
const UA = 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120 Safari/537.36';

async function grab(css, out) {
  const text = await (await fetch(css, { headers: { 'user-agent': UA } })).text();
  const urls = [...text.matchAll(/url\((https:[^)]+)\)/g)].map((m) => m[1]);
  if (urls.length !== 1) throw new Error(`预期一个字体文件，得到 ${urls.length} 个：${css}`);
  const buf = Buffer.from(await (await fetch(urls[0])).arrayBuffer());
  writeFileSync(out, buf);
  console.log(out, buf.length);
}

const notes = readdirSync('../docs/release-notes').filter((f) => /^\d+\.\d+\.\d+\.md$/.test(f))
  .map((f) => readFileSync(`../docs/release-notes/${f}`, 'utf8')).join('');
const src = readFileSync('src.html', 'utf8') + readFileSync('releases.src.html', 'utf8') + notes;
const chars = [...new Set([...src].filter((c) => c.codePointAt(0) > 0x2000))].join('') + '，。、：；「」（）·—–';
for (const w of [400, 500, 600, 700]) {
  await grab(`https://fonts.googleapis.com/css2?family=Noto+Sans+SC:wght@${w}&text=${encodeURIComponent(chars)}`, `fonts/notosc-${w}.woff2`);
}
await grab(
  `https://fonts.googleapis.com/css2?family=Material+Symbols+Rounded:opsz,wght,FILL,GRAD@24,400,0,0&icon_names=${[...ICONS].sort().join(',')}&display=block`,
  'fonts/symbols.woff2',
);
