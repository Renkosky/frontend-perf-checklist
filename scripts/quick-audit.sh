#!/usr/bin/env bash
# 对一个线上地址做快速自查：协议、重定向、TTFB、压缩、缓存头、安全头、首屏脚本。
# 用法：./scripts/quick-audit.sh https://example.com/
# 只发 GET / HEAD 请求，不改动任何东西。
set -euo pipefail

url="${1:-}"
if [[ -z "$url" ]]; then
  echo "用法：$0 <页面地址>" >&2
  exit 1
fi

UA="Mozilla/5.0 (perf-checklist quick-audit)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

ok() { printf '  \033[32m✓\033[0m %s\n' "$1"; }
warn() { printf '  \033[33m!\033[0m %s\n' "$1"; }
info() { printf '  · %s\n' "$1"; }
section() { printf '\n\033[1m%s\033[0m\n' "$1"; }

header_of() { { grep -i "^$2:" "$1" || true; } | tail -1 | cut -d: -f2- | tr -d '\r' | sed 's/^ *//'; }

# ---------- HTML ----------
section "1. HTML 文档"
# 正文用 curl 能解的编码取；压缩方式另发一次带 br 的请求看响应头（部分 curl 不支持解 br）
curl -sSL --http2 -A "$UA" -H 'Accept-Encoding: br, gzip' \
  -D "$tmp/html.h" -o /dev/null "$url"
curl -sSL --compressed --http2 -A "$UA" -o "$tmp/page.html" \
  -w '%{http_version} %{num_redirects} %{time_starttransfer} %{http_code}\n' \
  "$url" >"$tmp/meta"
read -r ver redirects ttfb code <"$tmp/meta"

info "状态码 $code"
case "$ver" in
  2 | 3) ok "协议 HTTP/$ver" ;;
  *) warn "协议 HTTP/$ver：同一域名最多 6 个并发连接，需要控制首屏请求数，或者开启 HTTP/2" ;;
esac
if ((redirects > 1)); then warn "重定向 $redirects 次（建议最多 1 次）"; else ok "重定向 $redirects 次"; fi
ttfb_ms=$(awk "BEGIN{printf \"%d\", $ttfb*1000}")
if ((ttfb_ms > 800)); then warn "TTFB ${ttfb_ms} ms（标准 ≤ 800 ms，含网络延迟）"; else ok "TTFB ${ttfb_ms} ms"; fi

enc=$(header_of "$tmp/html.h" content-encoding)
if [[ -n "$enc" ]]; then ok "压缩 $enc"; else warn "HTML 没有压缩（content-encoding 为空）"; fi

cc=$(header_of "$tmp/html.h" cache-control)
if [[ "$cc" =~ max-age=([0-9]+) ]] && ((BASH_REMATCH[1] > 600)) && [[ ! "$cc" =~ no-cache ]]; then
  warn "HTML cache-control: $cc（缓存过久，用户可能拿不到新版本）"
else
  ok "HTML cache-control: ${cc:-（未设置）}"
fi

# ---------- 安全头 ----------
section "2. 安全响应头"
for h in x-content-type-options content-security-policy x-frame-options referrer-policy strict-transport-security; do
  v=$(header_of "$tmp/html.h" "$h")
  if [[ -n "$v" ]]; then ok "$h: $v"; else warn "缺少 $h"; fi
done

# ---------- 首屏脚本 ----------
section "3. HTML 里直接引用的资源"
origin=$(printf '%s' "$url" | sed -E 's#^(https?://[^/]+).*#\1#')
grep -oE '<script[^>]+src="[^"]+"' "$tmp/page.html" | sed -E 's/.*src="([^"]+)".*/\1/' >"$tmp/scripts" || true
grep -oE '<link[^>]+rel="(modulepreload|preload)"[^>]*>' "$tmp/page.html" >"$tmp/preloads" || true
n_script=$(wc -l <"$tmp/scripts" | tr -d ' ')
n_preload=$(wc -l <"$tmp/preloads" | tr -d ' ')
info "<script src> $n_script 个，preload / modulepreload $n_preload 个"
info "注意：只统计服务端返回的 HTML；纯客户端渲染的项目要在 Network 面板里看"
html_kb=$(awk "BEGIN{printf \"%.1f\", $(wc -c <"$tmp/page.html")/1024}")
info "HTML 解压后 ${html_kb} KB"
if grep -qiE '<script[^>]+src=' "$tmp/page.html" && grep -oE '<head.*</head>' "$tmp/page.html" 2>/dev/null |
  grep -oE '<script[^>]*src="[^"]+"[^>]*>' | grep -viE 'defer|async|type="module"' >/dev/null; then
  warn "<head> 里有阻塞渲染的 <script>（没有 defer / async / type=module）"
fi

# ---------- 静态资源 ----------
section "4. 静态资源（取第一个大于 2 KB 的 JS）"
# 很小的文件（< 1 KB）服务器通常不压缩，拿它判断会误报，所以从候选里挑一个够大的
{
  cat "$tmp/scripts"
  { grep -oE 'href="[^"]+\.js"' "$tmp/preloads" || true; } | sed -E 's/href="([^"]+)"/\1/'
} >"$tmp/all_candidates"
# 同源（相对路径或同一 origin）排前面，第三方脚本的缓存策略不归你管
{
  grep -E "^(/[^/]|${origin})" "$tmp/all_candidates" || true
  grep -vE "^(/[^/]|${origin})" "$tmp/all_candidates" || true
} >"$tmp/candidates"
to_url() {
  case "$1" in
    http*) echo "$1" ;;
    //*) echo "https:$1" ;;
    /*) echo "$origin$1" ;;
    *) echo "${url%/}/$1" ;;
  esac
}
asset_url=""
fallback_url=""
while IFS= read -r candidate && [[ -z "$asset_url" ]]; do
  [[ -z "$candidate" ]] && continue
  u=$(to_url "$candidate")
  [[ -z "$fallback_url" ]] && fallback_url="$u"
  size=$(curl -sS --http2 -A "$UA" -o /dev/null -w '%{size_download}' "$u" || echo 0)
  ((size > 2048)) && asset_url="$u"
done < <(head -8 "$tmp/candidates")
asset_url="${asset_url:-$fallback_url}"
if [[ -z "$asset_url" ]]; then
  info "HTML 里没找到 JS 引用，跳过"
else
  info "$asset_url"
  curl -sS --http2 -A "$UA" -H 'Accept-Encoding: br, gzip' -D "$tmp/js.h" -o /dev/null "$asset_url"
  a_enc=$(header_of "$tmp/js.h" content-encoding)
  a_cc=$(header_of "$tmp/js.h" cache-control)
  if [[ -n "$a_enc" ]]; then ok "压缩 $a_enc"; else warn "JS 没有压缩"; fi
  if [[ "$a_cc" =~ immutable ]] || [[ "$a_cc" =~ max-age=([0-9]+) && ${BASH_REMATCH[1]} -ge 2592000 ]]; then
    ok "cache-control: $a_cc"
  else
    warn "cache-control: ${a_cc:-（未设置）}（文件名带 hash 的资源建议 max-age=31536000, immutable）"
  fi

  # 不存在的资源会不会被长缓存
  dir="${asset_url%/*}"
  missing="$dir/__perf_checklist_missing_$$.js"
  curl -sS --http2 -A "$UA" -D "$tmp/404.h" -o /dev/null "$missing" || true
  m_code=$(head -1 "$tmp/404.h" | awk '{print $2}')
  m_cc=$(header_of "$tmp/404.h" cache-control)
  if [[ "$m_cc" =~ immutable ]] || [[ "$m_cc" =~ max-age=([0-9]+) && ${BASH_REMATCH[1]} -gt 600 ]]; then
    warn "不存在的资源返回 $m_code 且带长缓存（$m_cc）：发版期间的 404 会被缓存"
  else
    ok "不存在的资源返回 $m_code，cache-control: ${m_cc:-（未设置）}"
  fi
fi

section "完成"
info "这里只覆盖服务器配置层面；分包、LCP、长任务等还要用 DevTools 和 Lighthouse 看，见 README"
