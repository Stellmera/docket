#!/usr/bin/env bash
# 西窗 Docket 官网：把 __SITE__ 占位域名替换为真实站点，并校验本地资源与空锚。
# 用法：./site/scripts/set-site.sh https://docket.example.com [输出目录]
# 默认输出到 build/site-docket（不修改 site/ 源文件，便于重复替换与回滚）。
set -euo pipefail

SITE="${1:-${SITE_URL:-}}"
if [ -z "$SITE" ]; then
  echo "用法：$0 https://你的域名 [输出目录]" >&2
  exit 1
fi
case "$SITE" in
  http://*|https://*) ;;
  *) echo "域名需带协议，例如 https://docket.example.com" >&2; exit 1 ;;
esac
SITE="${SITE%/}"

SRC="$(cd "$(dirname "$0")/.." && pwd)"
REPO="$(cd "$SRC/.." && pwd)"
OUT="${2:-$REPO/build/site-docket}"
mkdir -p "$(dirname "$OUT")"
if [ -e "$OUT" ]; then
  echo "清理旧输出：$OUT"
  rm -rf "$OUT"
fi
mkdir -p "$OUT"

# 复制站点（不含 scripts 与隐藏文件）
if command -v rsync >/dev/null 2>&1; then
  rsync -a --exclude 'scripts' --exclude '.DS_Store' "$SRC/" "$OUT/"
else
  (cd "$SRC" && tar --exclude='scripts' --exclude='.DS_Store' -cf - .) | (cd "$OUT" && tar -xf -)
fi

python3 - "$OUT" "$SITE" <<'PY'
import re, sys
from pathlib import Path

out = Path(sys.argv[1])
site = sys.argv[2]
exts = {'.html', '.xml', '.txt'}
changed = []
for p in sorted(out.rglob('*')):
    if p.is_file() and p.suffix.lower() in exts:
        text = p.read_text(encoding='utf-8')
        if '__SITE__' in text:
            p.write_text(text.replace('__SITE__', site), encoding='utf-8')
            changed.append(p.relative_to(out))
print('已替换 __SITE__：' + (', '.join(map(str, changed)) if changed else '（无）'))

# 残留占位
left = []
for p in sorted(out.rglob('*')):
    if p.is_file() and p.suffix.lower() in exts:
        if '__SITE__' in p.read_text(encoding='utf-8'):
            left.append(str(p.relative_to(out)))
if left:
    print('!! 仍有未替换的 __SITE__：' + ', '.join(left), file=sys.stderr)
    sys.exit(1)

# 本地链接 / 资源校验
errors = []
for html in sorted(out.glob('*.html')):
    text = html.read_text(encoding='utf-8')
    ids = set(re.findall(r'\bid="([^"]+)"', text))
    for attr, val in re.findall(r'\b(href|src)="([^"]*)"', text):
        if not val or val.startswith(('http://', 'https://', 'mailto:', 'tel:', 'data:', 'javascript:')):
            continue
        if val == '#':
            errors.append(f'{html.name}: 发现空锚 href="#"')
            continue
        target, _, frag = val.partition('#')
        if target:
            resolved = (html.parent / target).resolve()
            if not resolved.exists():
                errors.append(f'{html.name}: 本地路径不存在 {val}')
        if frag and (not target or target in ('index.html', './index.html')):
            target_html = html if not target else (html.parent / target).resolve()
            if target_html.exists() and target_html.suffix == '.html':
                target_ids = ids if target_html == html else set(re.findall(r'\bid="([^"]+)"', target_html.read_text(encoding='utf-8')))
                if frag not in target_ids:
                    errors.append(f'{html.name}: 锚点不存在 #{frag}')
if errors:
    print('!! 本地链接校验未通过：', file=sys.stderr)
    for e in errors:
        print(' - ' + e, file=sys.stderr)
    sys.exit(1)
print('本地链接 / 资源校验：OK')
PY

echo "输出目录：$OUT"
echo "---- 抽查 canonical / og:url / sitemap ----"
grep -h 'rel="canonical"' "$OUT/index.html" | sed 's/^ */  /' || true
grep -h 'property="og:url"' "$OUT/index.html" | sed 's/^ */  /' || true
grep -h '<loc>' "$OUT/sitemap.xml" | sed 's/^ */  /' || true
grep -h 'Sitemap:' "$OUT/robots.txt" | sed 's/^ */  /' || true
echo "OK：西窗官网已生成，域名 ${SITE}"