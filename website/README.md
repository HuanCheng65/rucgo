# RUCGo 官网

单页官网，部署为 Cloudflare Worker（静态资源 + 一个 /download 接口；Pages 已并入 Workers）。`src.html` 与 claude.ai 上的官网原型是同一份源文件；`build.mjs` 把它改成可以独立部署的页面，输出到 `dist/`。

## 为什么这样构建

- 国内打不开 Google Fonts 和多数 CDN，所以字体、图标、二维码都放在站内：
  - `fonts/manrope.woff2`：数字字体（拉丁字符，可变字重）。
  - `fonts/notosc-*.woff2`：思源黑体，只含页面用到的汉字（约 480 字，每个字重约 70 KB）。
  - `fonts/symbols.woff2`：Material Symbols，只含页面用到的约 60 个图标。
- 二维码在构建时画成 SVG，指向 `站点地址/download`。
- `/download` 由 `worker.js` 处理，其余路径直接返回 `dist/` 里的静态文件。`/download`：通过 R2 绑定读 `rucgo-releases` 桶里的 `latest.json`，302 跳到最新的 arm64 安装包（`?abi=x86_64` 可取其他架构，`?channel=beta` 读 `beta.json` 取测试版）。发新版只要照常传 R2，官网不用重新部署。

## 部署

```sh
cd website
npm install
npx wrangler login              # 第一次需要
npm run deploy                  # = node build.mjs && wrangler deploy
```

第一次部署会新建 Worker `rucgo`，并按 `wrangler.toml` 里的 `routes` 把自定义域名 `rucgo.rion.moe` 绑上（rion.moe 需在同一个 Cloudflare 账号下）。

二维码默认指向 `https://rucgo.rion.moe/download`。换域名时用新地址重新构建：

```sh
node build.mjs --site https://新地址 && npx wrangler deploy
```

R2 绑定写在 `wrangler.toml`，部署时会一起生效；安装包的公开地址是 `DOWNLOAD_BASE`（https://dl.rucgo.rion.moe）。

## 改了页面文字之后

`notosc-*.woff2` 只含当时页面里的汉字。新增了汉字就要重新取字体子集（需要能访问 Google Fonts）：

```sh
node subset-fonts.mjs
```

图标同理：新用了图标，要把名字加进 `subset-fonts.mjs` 的 `ICONS` 再运行一次。

## 更新日志页（/releases）

- 历史版本在构建时取自 `docs/release-notes/<版本>.md`（只收正式版），日期取 `v<版本>` 标签的提交日期，所以要在完整的仓库里构建。
- 最新一版由页面读 `/latest.json`（Worker 从 R2 转出）补上；三个架构的下载按钮和安装包大小也从这里来。发新版后不重新部署也能看到，只是字体子集里可能缺新说明里的生僻字，下次部署前跑一遍 `node subset-fonts.mjs` 即可。
