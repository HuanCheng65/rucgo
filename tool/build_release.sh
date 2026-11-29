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
