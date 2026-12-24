#!/usr/bin/env bash
# 把打好的 release 包发到应用内更新的渠道（Cloudflare R2 的 rucgo-releases 桶）。
#
# 先按 docs/release.md 分 ABI 打包：
#   tool/build_release.sh --split-per-abi
# 再：
#   tool/publish_update.sh --notes notes.txt [--min-supported 0.1.0-beta.1] [--dry-run]
#
# notes.txt 一行一条更新说明（中文），空行忽略，是给旧版应用看的逐行简版。同目录下
# 同名的 .md（docs/release-notes/0.1.0-beta.3.md）是分组的完整版，有就一并写进
# 说明文件的 sections，写法见 lib/update/release_notes.dart。图文版在 assets/whats_new/，
# 版本与要发的一致时，图传到桶里的 whats-new/<版本名>/，内容写进说明文件的 whatsNew，
# 写法见 lib/update/whats_new.dart。--min-supported 给出最低仍可用的
# 版本名，低于它的版本会被强制提示更新。--dry-run 只生成说明文件、打印上传命令，
# 不上传。
#
# 正式版写 latest.json；带预发布段的（alpha、beta、rc）写 beta.json，只有打开了「接收
# 测试版更新」的应用会读。两份互不覆盖，应用与官网自己比较哪个新。
#
# 只收分 ABI 的包：通用包的版本号比同一版本的分包小（分包另加 ABI 偏移），装着
# arm64 分包的手机会把通用包当成降级拒装。
#
# 需要 Android SDK 的 aapt2（核对包里的版本）、jq、wrangler（未装时用 npx 取）。
# 说明文件的格式见 lib/update/manifest.dart。
set -euo pipefail
cd "$(dirname "$0")/.."

bucket=rucgo-releases
notes_file=
min_supported=
dry_run=false

while [[ $# -gt 0 ]]; do
  case "$1" in
    --notes) notes_file=$2; shift 2 ;;
    --min-supported) min_supported=$2; shift 2 ;;
    --dry-run) dry_run=true; shift ;;
    *) echo "不认得的参数：$1" >&2; exit 2 ;;
  esac
done

die() { echo "$*" >&2; exit 1; }

[[ -n "$notes_file" ]] || die "要用 --notes 给出更新说明文件。"
[[ -f "$notes_file" ]] || die "更新说明文件 $notes_file 不存在。"

# 与 android/app/build.gradle.kts 的 versionCodeOf 相同。
version_code_of() {
  local name=$1
  [[ "$name" =~ ^([0-9]+)\.([0-9]+)\.([0-9]+)(-(alpha|beta|rc)\.([0-9]+))?$ ]] \
    || die "版本名「$name」不是「主.次.修订」或「主.次.修订-alpha|beta|rc.N」"
  local major=$((10#${BASH_REMATCH[1]})) minor=$((10#${BASH_REMATCH[2]})) patch=$((10#${BASH_REMATCH[3]}))
  local stage=${BASH_REMATCH[5]} n=${BASH_REMATCH[6]:-0}
  n=$((10#$n))
  (( minor <= 99 && patch <= 99 )) || die "版本名「$name」的次版本、修订号超过 99"
  local slot
  case "$stage" in
    "") slot=99 ;;
    alpha) (( n >= 1 && n <= 29 )) || die "「$name」的 alpha 序号超出 1–29"; slot=$n ;;
    beta) (( n >= 1 && n <= 40 )) || die "「$name」的 beta 序号超出 1–40"; slot=$((29 + n)) ;;
    rc) (( n >= 1 && n <= 20 )) || die "「$name」的 rc 序号超出 1–20"; slot=$((69 + n)) ;;
  esac
  echo $((major * 1000000 + minor * 10000 + patch * 100 + slot))
}

version=$(sed -n 's/^version: *//p' pubspec.yaml)
[[ -n "$version" ]] || die "pubspec.yaml 里没有 version。"
version_code=$(version_code_of "$version")

if [[ -n "$min_supported" ]]; then
  min_code=$(version_code_of "$min_supported")
  (( min_code <= version_code )) || die "--min-supported $min_supported 比要发的 $version 还新。"
fi

notes_json=$(grep -v '^[[:space:]]*$' "$notes_file" | jq -R . | jq -s .)
[[ $(jq length <<<"$notes_json") -gt 0 ]] || die "更新说明文件 $notes_file 是空的。"

# 分组的完整版：与 lib/update/release_notes.dart 的 parseMarkdown 读法相同。
sections_json='[]'
sections_file=${notes_file%.*}.md
if [[ -f "$sections_file" ]]; then
  sections_json=$(jq -R -s '
    reduce (split("\n")[] | gsub("^\\s+|\\s+$"; "")) as $line ([];
      if ($line | startswith("## ")) then
        . + [{title: ($line[3:] | gsub("^\\s+|\\s+$"; "")), items: []}]
      elif ($line | startswith("- ")) and length > 0 then
        ($line[2:] | gsub("^\\s+"; "")) as $rest
        | (($rest | capture("^\\*\\*(?<t>.+?)\\*\\*\\s*(?<b>.*)$")) // null) as $m
        | if $m then .[-1].items += [{title: ($m.t | gsub("^\\s+|\\s+$"; "")), body: $m.b}]
          elif $rest != "" then .[-1].items += [{body: $rest}]
          else . end
      else . end)
    | map(select(.items | length > 0))' "$sections_file")
  [[ $(jq length <<<"$sections_json") -gt 0 ]] || die "$sections_file 里一组也没读出来。"
  echo "分组的更新说明：$sections_file"
fi

# 图文版：图换成桶里的路径。旧的那份还没换掉时不带它，面板显示文字版。
whats_new_dir=assets/whats_new
whats_new_file=$whats_new_dir/whats_new.json
whats_new_json=null
whats_new_images=()
if [[ -f "$whats_new_file" && $(jq -r .version "$whats_new_file") == "$version" ]]; then
  while IFS= read -r image; do
    [[ "$image" =~ ^[A-Za-z0-9._-]+\.webp$ ]] || die "$whats_new_file 里的图「$image」不是同文件夹里的 webp。"
    [[ -f "$whats_new_dir/$image" ]] || die "没有 $whats_new_dir/$image，$whats_new_file 用到了它。"
    whats_new_images+=("$image")
  done < <(jq -r '[.features[] | (.light, .dark) | (.tile, .hero)] | unique[]' "$whats_new_file")
  (( ${#whats_new_images[@]} > 0 )) || die "$whats_new_file 里一张图也没有。"
  whats_new_json=$(jq --arg dir "whats-new/$version/" \
    'del(.version) | .features[] |= ((.light, .dark) |= (.tile |= $dir + . | .hero |= $dir + .))' "$whats_new_file")
  echo "图文版的更新说明：$whats_new_file，${#whats_new_images[@]} 张图"
else
  echo "没有 $version 的图文版更新说明，更新面板显示文字版。"
fi

aapt2=
for dir in "${ANDROID_HOME:-}" "${ANDROID_SDK_ROOT:-}" "$HOME/Library/Android/sdk" "$HOME/android-sdk"; do
  [[ -n "$dir" && -d "$dir/build-tools" ]] || continue
  candidate=$(ls -d "$dir"/build-tools/*/aapt2 2>/dev/null | sort -V | tail -1 || true)
  if [[ -n "$candidate" ]]; then aapt2=$candidate; break; fi
done
[[ -n "$aapt2" ]] || die "找不到 aapt2（Android SDK 的 build-tools）。设好 ANDROID_HOME 再运行。"

# 包里版本名的提交号要与当前提交一致；服务器上的构建副本没有可用的 git，就不核对。
head_sha=$(git rev-parse --short=7 HEAD 2>/dev/null || true)

# Flutter 分 ABI 打包时给版本号加的偏移（abi 码 × 1000）。不用关联数组：macOS 自带
# 的 bash 是 3.2。
abi_offset() {
  case "$1" in
    armeabi-v7a) echo 1000 ;;
    arm64-v8a) echo 2000 ;;
    x86_64) echo 4000 ;;
  esac
}

apks_json='{}'
uploads=()
for abi in arm64-v8a armeabi-v7a x86_64; do
  apk=build/app/outputs/flutter-apk/app-$abi-release.apk
  if [[ ! -f "$apk" ]]; then
    [[ "$abi" != arm64-v8a ]] || die "没有 $apk。先运行 tool/build_release.sh --split-per-abi。"
    continue
  fi

  badging=$("$aapt2" dump badging "$apk" | awk '/^package:/')  # 读完全部输出：head 提前关管道，pipefail 下 aapt2 收 SIGPIPE 会算失败
  apk_name=$(sed -n "s/.*versionName='\([^']*\)'.*/\1/p" <<<"$badging")
  apk_code=$(sed -n "s/.*versionCode='\([^']*\)'.*/\1/p" <<<"$badging")
  [[ "$apk_name" == "$version+"* ]] \
    || die "$apk 的版本名是 $apk_name，与 pubspec.yaml 的 $version 不符。重新打包。"
  [[ "$apk_name" != *+dev ]] || die "$apk 是 debug 包。"
  if [[ -n "$head_sha" && "$apk_name" != "$version+$head_sha" ]]; then
    die "$apk 的版本名是 $apk_name，当前提交是 $head_sha。重新打包。"
  fi
  expected_code=$((version_code + $(abi_offset "$abi")))
  (( apk_code == expected_code )) \
    || die "$apk 的版本号是 $apk_code，应为 $expected_code。不是分 ABI 打的包？"

  key=apk/$version/rucgo-$version-$abi.apk
  size=$(wc -c <"$apk" | tr -d ' ')
  if command -v sha256sum >/dev/null; then
    digest=$(sha256sum "$apk" | cut -d' ' -f1)
  else
    digest=$(shasum -a 256 "$apk" | cut -d' ' -f1)
  fi
  apks_json=$(jq --arg abi "$abi" --arg path "$key" --argjson size "$size" --arg sha "$digest" \
    '. + {($abi): {path: $path, size: $size, sha256: $sha}}' <<<"$apks_json")
  uploads+=("$apk" "$key")
done

mkdir -p build/update
case "$version" in
  *-*) manifest_key=beta.json ;;
  *) manifest_key=latest.json ;;
esac
manifest=build/update/$manifest_key
jq -n \
  --arg versionName "$version" \
  --argjson versionCode "$version_code" \
  --arg publishedAt "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
  --arg minSupported "$min_supported" \
  --argjson notes "$notes_json" \
  --argjson sections "$sections_json" \
  --argjson whatsNew "$whats_new_json" \
  --argjson apk "$apks_json" \
  '{versionName: $versionName, versionCode: $versionCode, publishedAt: $publishedAt}
   + (if $minSupported == "" then {} else {minSupported: $minSupported} end)
   + {notes: $notes}
   + (if ($sections | length) == 0 then {} else {sections: $sections} end)
   + (if $whatsNew == null then {} else {whatsNew: $whatsNew} end)
   + {apk: $apk}' >"$manifest"
echo "已生成 $manifest："
cat "$manifest"

if command -v wrangler >/dev/null; then
  wrangler=(wrangler)
else
  wrangler=(npx --yes wrangler)
fi

put() {
  local file=$1 key=$2 type=$3 cache=$4
  local cmd=("${wrangler[@]}" r2 object put "$bucket/$key" --remote --file "$file" \
    --content-type "$type" --cache-control "$cache")
  if $dry_run; then
    printf '（试运行）'; printf '%q ' "${cmd[@]}"; echo
  else
    "${cmd[@]}"
  fi
}

# 先传安装包和图，最后传说明文件：它指向的东西必须已经在桶里。
for ((i = 0; i < ${#uploads[@]}; i += 2)); do
  put "${uploads[i]}" "${uploads[i + 1]}" application/vnd.android.package-archive \
    'public, max-age=31536000, immutable'
done
if [[ "$whats_new_json" != null ]]; then
  for image in "${whats_new_images[@]}"; do
    put "$whats_new_dir/$image" "whats-new/$version/$image" image/webp 'public, max-age=31536000, immutable'
  done
fi
# 各模型的价格，应用每天取一次。只改了价格时用 tool/publish_prices.sh 单独传。
put assets/model/prices.json model-prices.json application/json no-cache
put "$manifest" "$manifest_key" application/json no-cache
