// /download：读发布渠道（R2 桶 rucgo-releases）里的 latest.json，跳到最新的安装包。
// 默认给 arm64-v8a，?abi=x86_64 之类可以取别的架构。
const text = (body, status) =>
  new Response(body, { status, headers: { 'content-type': 'text/plain; charset=utf-8', 'cache-control': 'no-store' } });

export async function onRequestGet({ env, request }) {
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
  const base = (env.DOWNLOAD_BASE || 'https://rucgo.huanchengfly.top').replace(/\/$/, '');
  return new Response(null, { status: 302, headers: { location: `${base}/${apk.path}`, 'cache-control': 'no-store' } });
}
