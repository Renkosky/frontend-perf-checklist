#!/usr/bin/env bash
# 统计构建产物里的 JS：文件数、小文件数、最大的几个文件、总体积（原始 / gzip）。
# 用法：./scripts/bundle-stats.sh <产物目录>，如 dist/assets、.output/public/assets、build/static/js
set -euo pipefail

dir="${1:-}"
if [[ -z "$dir" || ! -d "$dir" ]]; then
  echo "用法：$0 <构建产物目录>" >&2
  exit 1
fi

files=()
while IFS= read -r -d '' f; do files+=("$f"); done < <(find "$dir" -type f \( -name '*.js' -o -name '*.mjs' \) -print0)
total=${#files[@]}
if ((total == 0)); then
  echo "目录里没有 JS 文件：$dir" >&2
  exit 1
fi

small=0
raw_sum=0
gz_sum=0
: >"${TMPDIR:-/tmp}/bundle-stats.$$"
for f in "${files[@]}"; do
  raw=$(wc -c <"$f" | tr -d ' ')
  gz=$(gzip -c "$f" | wc -c | tr -d ' ')
  raw_sum=$((raw_sum + raw))
  gz_sum=$((gz_sum + gz))
  ((gz < 1024)) && small=$((small + 1))
  printf '%s\t%s\t%s\n' "$gz" "$raw" "${f#"$dir"/}" >>"${TMPDIR:-/tmp}/bundle-stats.$$"
done

kb() { awk "BEGIN{printf \"%.1f KB\", $1/1024}"; }

echo "目录：$dir"
echo "JS 文件：$total 个"
echo "gzip 后小于 1 KB：$small 个（$((small * 100 / total))%）"
echo "总体积：$(kb "$raw_sum")，gzip 后 $(kb "$gz_sum")"
echo
echo "gzip 后最大的 10 个："
sort -rn "${TMPDIR:-/tmp}/bundle-stats.$$" | head -10 |
  while IFS=$'\t' read -r gz raw name; do
    printf '  %10s  %10s  %s\n' "$(kb "$gz")" "（原始 $(kb "$raw")）" "$name"
  done
rm -f "${TMPDIR:-/tmp}/bundle-stats.$$"

echo
echo "提示："
echo "  · 这里统计的是全部产物，不只是首屏；首屏请求数要在 Network 面板里拖选 0 到 load 区间看"
echo "  · 小文件占比高且线上是 HTTP/1.1 时，考虑把首屏模块合成 vendor + app"
echo "  · 想知道某个大文件里装了什么，用打包可视化工具（rollup-plugin-visualizer 等）"
