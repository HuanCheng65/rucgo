#!/usr/bin/env bash
# 把模型价格表传到更新渠道（Cloudflare R2 的 rucgo-releases 桶），已装的应用一天内用上。
#
# 服务商调价时改 assets/model/prices.json：在那个模型的 since 里加一条带 from（生效时刻）的
# 价格，把 updated 改成当天（应用只用比手上那份新的），跑过 test/agent/model_usage_test.dart 再传。
#
# 需要 wrangler（未装时用 npx 取）。
set -euo pipefail
cd "$(dirname "$0")/.."

if command -v wrangler >/dev/null; then wrangler=(wrangler); else wrangler=(npx --yes wrangler); fi
"${wrangler[@]}" r2 object put rucgo-releases/model-prices.json --remote --file assets/model/prices.json \
  --content-type application/json --cache-control no-cache
