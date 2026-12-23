#!/usr/bin/env bash
# 打 release 包：工作区必须干净，提交号写进版本名。规则见 docs/release.md。
# 参数原样传给 flutter build apk（如 --target-platform android-arm64）。
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ -n "$(git status --porcelain)" ]]; then
  echo "工作区有未提交的改动，提交号对不上包里的内容。先提交再打包。" >&2
  git status --short >&2
  exit 1
fi

sha=$(git rev-parse --short=7 HEAD)
flutter build apk --release --android-project-arg="gitSha=$sha" "$@"

# 滑动网页掉帧的修复是打包时改引擎的一个类（android/build-logic），没改上也能打包成功，
# 所以在成品里再查一遍：没有代码调用它时，这个类会被裁掉，它的日志标签也就不在包里。
for apk in build/app/outputs/flutter-apk/app*-release.apk; do
  if ! unzip -p "$apk" 'classes*.dex' | grep -a PlatformViewFrames > /dev/null; then
    echo "$apk 里没有网页滑动的修复，见 android/build-logic" >&2
    exit 1
  fi
done
