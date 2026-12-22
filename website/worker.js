// 官网 Worker：静态页面由 assets 直接返回（dist/），只有找不到的路径才进这里。
// /latest.json：发布渠道里的版本信息，更新日志页用它显示最新一版。
// /download：读发布渠道（R2 桶 rucgo-releases）里的 latest.json，跳到最新的安装包。
// 默认给 arm64-v8a，?abi=x86_64 之类可以取别的架构。
const text = (body, status) =>
  new Response(body, { status, headers: { 'content-type': 'text/plain; charset=utf-8', 'cache-control': 'no-store' } });

async function download(request, env) {
  const obj = await env.RELEASES.get('latest.json');
  if (!obj) return text('暂时取不到安装包，请稍后再试。', 503);
  let manifest;
  try {
    manifest = await obj.json();
  } catch {
    return text('发布信息格式有误，请稍后再试。', 503);
  }
  const abi = new URL(request.url).searchParams.get('abi') || 'arm64-v8a';
  const apk = manifest.apk?.[abi] ?? manifest.apk?.['arm64-v8a'];
  if (!apk?.path || apk.path.includes('..') || apk.path.startsWith('/')) return text('暂时取不到安装包，请稍后再试。', 503);
  const base = (env.DOWNLOAD_BASE || 'https://dl.rucgo.rion.moe').replace(/\/$/, '');
  return new Response(null, { status: 302, headers: { location: `${base}/${apk.path}`, 'cache-control': 'no-store' } });
}

export default {
  async fetch(request, env) {
    const { pathname } = new URL(request.url);
    if (pathname === '/latest.json') {
      const obj = await env.RELEASES.get('latest.json');
      if (!obj) return text('暂时取不到发布信息。', 503);
      return new Response(obj.body, { headers: { 'content-type': 'application/json; charset=utf-8', 'cache-control': 'no-cache' } });
    }
    if (pathname === '/download' || pathname === '/download/') {
      if (request.method !== 'GET' && request.method !== 'HEAD') return text('不支持的请求。', 405);
      return download(request, env);
    }
    return env.ASSETS.fetch(request);
  },
};
