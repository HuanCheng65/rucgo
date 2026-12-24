// 生成上线用的 dist/：把 src.html（与官网原型同一份源文件）改成可独立部署的页面。
// 字体、图标、二维码都放在站内，不连 Google Fonts 和 CDN（国内打不开）。
// 用法：node build.mjs [--site https://站点地址]
import { readFileSync, writeFileSync, mkdirSync, rmSync, cpSync, readdirSync, existsSync } from 'node:fs';
import { execFileSync } from 'node:child_process';
import QRCode from 'qrcode';
import { createHash } from 'node:crypto';

const arg = (name, fallback) => {
  const i = process.argv.indexOf(name);
  return i > 0 ? process.argv[i + 1] : fallback;
};
const site = (arg('--site', process.env.SITE_URL || 'https://rucgo.rion.moe')).replace(/\/$/, '');

let s = readFileSync('src.html', 'utf8');
const swap = (from, to) => {
  if (!s.includes(from)) throw new Error(`src.html 里找不到：${from.slice(0, 60)}`);
  s = s.replace(from, to);
};

s = s.replace('%%MARK%%', readFileSync('mark.txt', 'utf8').trim());

// 外链字体换成站内字体。
swap('<meta name="claude:viewport-fit-sides" content="cover">\n', '');
s = s.replace(/<link rel="preconnect" href="https:\/\/fonts\.googleapis\.com">\n/, '');
s = s.replace(/<link href="https:\/\/fonts\.googleapis\.com[^>]*>\n/g, '');
// 字体文件名带内容哈希：字体设了长期缓存，换了子集要换名字，旧访客才会重新下载。
const fontFiles = {};
const font = (name) => {
  if (!fontFiles[name]) {
    const h = createHash('sha256').update(readFileSync(`fonts/${name}.woff2`)).digest('hex').slice(0, 8);
    fontFiles[name] = `${name}-${h}.woff2`;
  }
  return `/fonts/${fontFiles[name]}`;
};
// 中文用 MiSans（与海报一致）。直接用 npm 包 misans 里按小米官方切片范围分好的 woff2，
// 原样放在站内、不改字形；浏览器按 unicode-range 只下载用到的切片。官方要求注明使用了 MiSans，见页脚。
const MISANS = 'node_modules/misans/lib/Normal';
const misansFiles = [];
const misansFaces = [[400, 'Regular'], [500, 'Medium'], [600, 'Semibold'], [700, 'Bold']].map(([w, name]) => {
  const css = readFileSync(`${MISANS}/MiSans-${name}.min.css`, 'utf8');
  return css.replace(/\/\*\[\d+\]\*\//g, '')
    .replace(/font-weight:\d+/g, `font-weight:${w}`)
    .replace(/url\('([^']+\.woff2)'\)/g, (m, f) => { misansFiles.push(f); return `url(/fonts/misans/${f})`; });
}).join('\n');
const faces = [
  `@font-face{font-family:Manrope;font-weight:200 800;font-display:swap;src:url(${font('manrope')}) format("woff2")}`,
  misansFaces,
  `@font-face{font-family:"Material Symbols Rounded";font-weight:400;font-display:block;src:url(${font('symbols')}) format("woff2")}`,
].join('\n');
swap('<style>', `<style>\n${faces}`);

// 二维码在构建时画好，指向 /download。
const qr = await QRCode.toString(`${site}/download`, {
  type: 'svg', margin: 0, errorCorrectionLevel: 'M', color: { dark: '#161413', light: '#ffffff' },
});
swap('<div id="qr"></div>', `<div id="qr">${qr.replace('<svg ', '<svg width="148" height="148" style="display:block;margin-bottom:8px" ')}</div>`);
s = s.replace(/<script src="https:\/\/cdnjs[^>]*><\/script>\n/, '');
s = s.replace(/\/\* -+ QR -+ \*\/\n[\s\S]*?catch\(e\)\{\}\n/, '');
if (s.includes('QRCode')) throw new Error('二维码脚本没删干净');

// 收尾那屏的按钮直接下载；顶栏和开场的按钮仍滚到下载那屏（电脑上扫码）。
swap('<a class="btn w" href="#download"><span class="ms">download</span>下载 Android 版</a>\n    <a class="rlk"',
  '<a class="btn w" href="/download"><span class="ms">download</span>下载 Android 版</a>\n    <a class="rlk"');

if (/fonts\.googleapis|cdnjs|rucgo\.example/.test(s)) throw new Error('还有外链没换掉');

const title = s.match(/<title>.*<\/title>\n/)[0];
s = s.replace(title, '');
const desc = '人大的日常，触手可及。课表、校园卡、预约与办事，加上懂学校的助手 Remi。';
const head = `<!doctype html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
<title>RUCGo</title>
<meta name="description" content="${desc}">
<meta property="og:title" content="RUCGo">
<meta property="og:description" content="${desc}">
<meta name="theme-color" content="#8C1D24">
<link rel="icon" href="/favicon.svg" type="image/svg+xml">
<link rel="preload" href="${font('symbols')}" as="font" type="font/woff2" crossorigin>
`;
s = `${head}${s.replace(/^\s+/, '').replace(/<\/style>\n/, '</style>\n</head>\n<body>\n', 1)}\n</body>\n</html>\n`;

// 更新日志页：历史版本取自 docs/release-notes/<版本>.md（只收正式版），日期取版本标签的提交日期。
// 最新一版另由页面读 /latest.json 补上，发新版不用重新部署。
const notesDir = '../docs/release-notes';
const vkey = (v) => v.split('.').map(Number);
const versions = (existsSync(notesDir) ? readdirSync(notesDir) : [])
  .map((f) => f.match(/^(\d+\.\d+\.\d+)\.md$/)?.[1]).filter(Boolean)
  .sort((a, b) => { const x = vkey(a), y = vkey(b); return y[0] - x[0] || y[1] - x[1] || y[2] - x[2]; });
if (!versions.length) throw new Error('docs/release-notes 里没有正式版的更新说明');
const esc = (t) => t.replace(/[&<>"]/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' }[c]));
const dateOf = (v) => {
  try {
    const d = execFileSync('git', ['log', '-1', '--format=%cI', `v${v}`], { encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'] }).trim();
    return d ? new Date(d).toLocaleDateString('zh-CN', { timeZone: 'Asia/Shanghai', year: 'numeric', month: 'long', day: 'numeric' }) : '';
  } catch { return ''; }
};
const entry = (v) => {
  const sections = [];
  for (const raw of readFileSync(`${notesDir}/${v}.md`, 'utf8').split('\n')) {
    const line = raw.trim();
    if (line.startsWith('## ')) sections.push({ title: line.slice(3).trim(), items: [] });
    else if (line.startsWith('- ') && sections.length) {
      const rest = line.slice(2).trim();
      const m = rest.match(/^\*\*(.+?)\*\*\s*(.*)$/);
      sections.at(-1).items.push(m ? `<li><b>${esc(m[1].trim())}</b>${esc(m[2])}</li>` : `<li>${esc(rest)}</li>`);
    }
  }
  const body = sections.filter((x) => x.items.length)
    .map((x) => `<section><h3>${esc(x.title)}</h3><ul>${x.items.join('')}</ul></section>`).join('');
  const d = dateOf(v);
  return `<article class="rel" data-v="${v}"><header><h2>${v}</h2>${d ? `<time>${d}</time>` : ''}</header><div>${body}</div></article>`;
};
let r = readFileSync('releases.src.html', 'utf8')
  .replace('%%FACES%%', faces)
  .replace('%%MARK%%', readFileSync('mark.txt', 'utf8').trim())
  .replace('%%LATEST%%', versions[0])
  .replace('%%LATEST_DATE%%', dateOf(versions[0]))
  .replace('%%ENTRIES%%', versions.map(entry).join('\n'));
if (/%%[A-Z_]+%%/.test(r)) throw new Error('更新日志页还有没替换的占位');

rmSync('dist', { recursive: true, force: true });
mkdirSync('dist');
writeFileSync('dist/index.html', s);
writeFileSync('dist/releases.html', r);
mkdirSync('dist/fonts');
for (const [name, file] of Object.entries(fontFiles)) cpSync(`fonts/${name}.woff2`, `dist/fonts/${file}`);
mkdirSync('dist/fonts/misans');
for (const f of new Set(misansFiles)) cpSync(`${MISANS}/${f}`, `dist/fonts/misans/${f}`);
cpSync('favicon.svg', 'dist/favicon.svg');
writeFileSync('dist/_headers', '/fonts/*\n  Cache-Control: public, max-age=31536000, immutable\n');
console.log(`dist/ 已生成，二维码指向 ${site}/download`);
