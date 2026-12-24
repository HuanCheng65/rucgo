# 版本与打包

## 版本名

语义化版本：`主.次.修订`，预发布版在后面加 `-alpha.N`、`-beta.N` 或 `-rc.N`。

- 正式发布前用 `0.x.y`，第一个稳定版是 `1.0.0`。
- `0.x` 阶段：加功能升次版本（`0.1.0` → `0.2.0`），只修问题升修订号（`0.2.0` → `0.2.1`）。
- 预发布的三档：

| 档 | 什么时候用 |
|---|---|
| alpha | 这个版本还在加功能，有的没在真机上验证完。自己装的日常包 |
| beta | 这个版本的功能定了，只修问题。可以给别人试 |
| rc | 发布候选，没问题就原样转成正式版。暂不使用，号码已预留 |

先后与语义化版本一致：`alpha < beta < rc < 正式版`。

版本名只写在 `pubspec.yaml` 的 `version`，**不带 `+构建号`**。

## 版本号

安卓的版本号由版本名算出（`android/app/build.gradle.kts` 的 `versionCodeOf`），不另外维护：

```
版本号 = 主 × 1000000 + 次 × 10000 + 修订 × 100 + 档位
档位：alpha.N = N（1–29），beta.N = 29 + N（30–69），rc.N = 69 + N（70–89），正式版 = 99
```

| 版本名 | 版本号 |
|---|---|
| 0.1.0-alpha.1 | 10001 |
| 0.1.0-beta.1 | 10030 |
| 0.1.0-rc.1 | 10070 |
| 0.1.0 | 10099 |
| 1.0.0 | 1000099 |

安卓只允许版本号变大，装过的包会挡住比它小的号码，所以版本号只能这样算，不要在打包命令里手填。格式不对、超出档位的，构建直接失败。

## 提交号

release 包的版本名带上提交号，即语义化版本的构建信息：`0.1.0-alpha.1+3f2a1c9`。「关于」页显示的就是它，拿到一个包能对上是哪次提交。

提交号写不进 `pubspec.yaml`（文件本身就是提交的一部分），只能在打包时注入：

```sh
tool/build_release.sh                                   # 全部架构
tool/build_release.sh --target-platform android-arm64   # 只要 arm64，包小一半
```

脚本要求工作区干净，否则提交号对不上包里的内容。没传提交号的 release 构建会失败；debug 包不对外发，版本名是 `+dev`。

## 还原堆栈

release 包不带函数名与行号，日志里的 Dart 堆栈只有地址。`tool/build_release.sh` 把符号文件放在 `build/symbols/`，`ci.yml` 作为名字以 `symbols-` 开头的产物另存 14 天，发版时附在 GitHub Release 里。符号文件要与包来自同一次打包、同一架构：

```sh
flutter symbolize -d app.android-arm64.symbols -i 堆栈.txt
```

## 签名

release 包用正式证书签，证书与密码不进仓库，放在本机 `~/.android/`：

- `rucgo-release.jks`：证书。**丢了就再也发不出能覆盖安装的新版本**，要另外备份。
- `rucgo-release.properties`：证书路径（相对这个文件所在目录）、别名与两个密码，格式见 `android/app/build.gradle.kts`。

打包的机器（各个工作目录共用本机这一份；构建服务器另放一份）都要有这两个文件。没有时 release 构建在签名这一步失败，不会悄悄改用调试证书：调试证书签的包与正式包不能互相覆盖安装。

## PDFium

助手读 PDF 附件用 PDFium（`pdfium_dart` 的构建钩子在构建时从 GitHub 的 bblanchon/pdfium-binaries 下载 `chromium/8125` 版）。校内服务器连 GitHub 常常握手就断，钩子重试几次后构建失败（`Building assets for package:pdfium_dart failed`，`build.dart returned with exit code: -15`）。

钩子在目标文件已存在时不再下载。下载失败时，在能连 GitHub 的机器上下好对应平台的 `pdfium-<平台>-<架构>.tgz`，核对 SHA-256（与 `pdfium_dart` 的 `lib/src/pdfium_archive_integrity.dart` 里的一致），取出 `lib/libpdfium.so`，放到工程的

```
.dart_tool/hooks_runner/shared/pdfium_dart/build/chromium_8125/<平台>-<架构>/libpdfium.so
```

`flutter test` 要 `linux-x64`，打安卓包要 `android-arm64`（真机）与 `android-x64`（模拟器）。RUC_dev 上 `~/pdfium-cache/chromium_8125/` 已备好这三份，换了工程目录或清掉 `.dart_tool` 后照此拷过去。

## 发版

1. 改 `pubspec.yaml` 的 `version`，写好更新说明：`docs/release-notes/<版本名>.md` 是分组的完整版（`## 分组`、`- **要点** 一句说明`），0.1.0-beta.3 起的更新面板与关于页「本次更新」按组显示；`docs/release-notes/<版本名>.txt` 是逐行的简版（一行一条），留给还不认分组的旧版应用。一起单独提交（`chore(release): 0.1.0-beta.1`）。功能较多的版本再做图文版，见下面「图文版更新说明」。
2. 给这个提交打标签 `v` 加版本名（`v0.1.0-beta.1`），与 main 一起推到 GitHub（`git push origin main v0.1.0-beta.1`）。

推到 main 触发 `.github/workflows/ci.yml`：跑静态分析与测试，同时三台机器各打一个架构的包（`tool/build_release.sh --split-per-abi --target-platform …`），留作产物 14 天。

推标签触发 `.github/workflows/release.yml`，不再另打一遍包：

1. 核对标签与版本名一致、更新说明文件在、R2 的机密齐全。
2. 等 `ci.yml` 为同一提交的运行结束，必须成功；取它打的三个包，逐个核对签名证书是正式那张。
3. 用 `tool/publish_update.sh` 把三个包传到 R2 的 `rucgo-releases` 桶（逐个核对包里的版本名、提交号与版本号），最后传说明文件：正式版是 `latest.json`，带预发布段的是 `beta.json`。传完已装的应用检查更新就能看到新版。模型价格表 `assets/model/prices.json` 也一起传；服务商调价时改这个文件（加一条带 `from` 的价格，并改 `updated`），用 `tool/publish_prices.sh` 单独传，不用发版。
4. 核对 `https://dl.rucgo.rion.moe/` 下的这份说明文件已是新版本，再建一个同名的 GitHub Release 存档（附三个包与说明文件），版本名带预发布段的标成预发布。

`ci.yml` 没为这个提交运行（提交没推到 main，或只改了 `docs/`、`*.md`），或运行失败、被同分支后来的推送取消时，发版直接失败：在 Actions 里对这个提交重跑或手动运行 `ci`，成功后删掉标签重推。所以发版提交推上去以后，等它的 `ci` 跑完再往 main 推别的。

任何一步不过就停：检查不过不打包，打包或核对不过不上传。

发版的包必须分 ABI 打：版本号另加架构偏移（arm64 +2000，armeabi-v7a +1000，x86_64 +4000），与此前发给测试者的包一致。`ci.yml` 日常打的包同样分 ABI（`0.1.0-beta.1` 的 arm64 包是 12030），能直接覆盖装在发版包上。本机打包也要加 `--split-per-abi`：只给 `--target-platform` 时版本号没有偏移（装不上），插件自带的原生库还会三种架构全带。

本机打包照旧用 `tool/build_release.sh`，自己装或临时给人时用；本机发到更新渠道见 `tool/publish_update.sh` 开头的说明。

### 图文版更新说明

更新面板与关于页「本次更新」优先显示图文版：主要的几项功能一项一块磁贴，点开是大图和几条短说明，其余的归在「其他更新」。没做的版本显示分组的文字版，再旧的应用显示逐行简版，所以 `.md` 与 `.txt` 照旧要写。

内容写在 `assets/whats_new/whats_new.json`（格式见 `lib/update/whats_new.dart`），图放在同一个文件夹。只留要发的这一版：换新版时把旧图删掉，`version` 改成要发的版本名，对不上的不会显示。

- 磁贴按顺序排，一行是一个 `wide`，或一个 `tall` 加两个 `small`，或两个 `small`。排不满时整份不生效，`test/update/whats_new_test.dart` 会报。
- 图是 webp，按 3 倍出：`wide` 1050×348，`tall` 513×624，`small` 513×300，大图 1050×600。浅色、深色各一套，全部加起来控制在 500 KB 左右。
- 图里放真实的界面截图，用示例数据，不能出现真实的姓名、学号、宿舍楼号。磁贴左上角留出 40 高写名字，图里已经有字标时把 `titled` 设为 `false`。
- `open` 是装好以后从关于页能直接去的功能（`lib/ui/entries.dart` 里的 id，Remi 的设置写 `remi`）。

更新面板由用户手机上的旧版应用画，图随 `latest.json` 下发：`publish_update.sh` 把图传到桶里的 `whats-new/<版本名>/`，再把内容写进说明文件。

### 正式版与测试版

两个渠道各一份说明文件，发版只写自己那份，互不覆盖：

- `latest.json`：最新正式版。应用默认只读它，官网首页的下载按钮与二维码也只给它。
- `beta.json`：最新的预发布版（alpha、beta、rc）。没发过时不存在。

在「关于」页打开「接收测试版更新」的应用两份都读，取版本号大的：`0.3.0-beta.1` 之后先出了修订版 `0.2.1`，仍留在 `0.3.0-beta.1`；出了 `0.3.0` 就更新到正式版。官网的更新日志页同理，只在测试版比正式版新时列出。

0.2.0 及以前的应用没有这个开关，只读 `latest.json`，收不到测试版。

### 仓库机密

CI 上没有 `~/.android/`，证书与密码从仓库的 Actions 机密现写出来：

| 机密 | 内容 |
|---|---|
| `RELEASE_KEYSTORE_BASE64` | `base64 -i ~/.android/rucgo-release.jks` 的输出 |
| `RELEASE_STORE_PASSWORD` | 证书库密码 |
| `RELEASE_KEY_PASSWORD` | 密钥密码 |

别名固定是 `rucgo`。缺一项时工作流在放证书这一步就报出缺哪项。换了证书要同步改工作流里核对用的 SHA-256。

Flutter 版本写在工作流里，与构建服务器保持一致；服务器升级了这里一起改。

R2 上传用的两项：

| 机密 | 内容 |
|---|---|
| `CLOUDFLARE_API_TOKEN` | Cloudflare 的 API 令牌，权限 Account → Workers R2 Storage → Edit |
| `CLOUDFLARE_ACCOUNT_ID` | Cloudflare 账户 ID（控制台 R2 概览页右侧） |
