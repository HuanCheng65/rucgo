// 生成上线用的 dist/：把 src.html（与官网原型同一份源文件）改成可独立部署的页面。
// 字体、图标、二维码都放在站内，不连 Google Fonts 和 CDN（国内打不开）。
// 用法：node build.mjs [--site https://站点地址]
import { readFileSync, writeFileSync, mkdirSync, rmSync, cpSync } from 'node:fs';
import QRCode from 'qrcode';

const arg = (name, fallback) => {
  const i = process.argv.indexOf(name);
  return i > 0 ? process.argv[i + 1] : fallback;
};
const site = (arg('--site', process.env.SITE_URL || 'https://rucgo.pages.dev')).replace(/\/$/, '');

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
const faces = [
  `@font-face{font-family:Manrope;font-weight:200 800;font-display:swap;src:url(/fonts/manrope.woff2) format("woff2")}`,
  ...[400, 500, 600, 700].map(
    (w) => `@font-face{font-family:"Noto Sans SC";font-weight:${w};font-display:swap;src:url(/fonts/notosc-${w}.woff2) format("woff2")}`,
  ),
  `@font-face{font-family:"Material Symbols Rounded";font-weight:400;font-display:block;src:url(/fonts/symbols.woff2) format("woff2")}`,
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
swap('<a class="btn w" href="#download"><span class="ms">download</span>下载 Android 测试版</a>\n  </div>',
  '<a class="btn w" href="/download"><span class="ms">download</span>下载 Android 测试版</a>\n  </div>');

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
<link rel="preload" href="/fonts/symbols.woff2" as="font" type="font/woff2" crossorigin>
`;
s = `${head}${s.replace(/^\s+/, '').replace(/<\/style>\n/, '</style>\n</head>\n<body>\n', 1)}\n</body>\n</html>\n`;

rmSync('dist', { recursive: true, force: true });
mkdirSync('dist');
writeFileSync('dist/index.html', s);
cpSync('fonts', 'dist/fonts', { recursive: true });
cpSync('favicon.svg', 'dist/favicon.svg');
writeFileSync('dist/_headers', '/fonts/*\n  Cache-Control: public, max-age=31536000, immutable\n');
console.log(`dist/ 已生成，二维码指向 ${site}/download`);
