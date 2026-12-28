#!/bin/bash
# 西窗 Docket · 零付费开源卸载脚本（D-1 草案）
#
# 做什么：
#   1) bootout 并移除本应用的用户级 LaunchAgent（<bundle id>.app / .tick）
#   2) 停止正在运行的西窗进程
#   3) 删除 ~/.local/bin/dk 软链（仅当它指向本安装目录；否则保留并提示）
#   4) 删除 ~/Applications/西窗Docket.app（先校验 bundle id 匹配，防误删）
#   5) 默认保留数据库、凭证产出与日志；绝不删除 ~/Library/Application Support/Docket/
#
# 用法：scripts/uninstall.sh [--app-dir DIR] [--bin-dir DIR] [--dry-run] [-h|--help]
set -euo pipefail

APP_NAME="西窗Docket.app"
APP_DIR="$HOME/Applications"
BIN_DIR="$HOME/.local/bin"
DRY_RUN=0

log()  { printf '[uninstall] %s\n' "$*"; }
warn() { printf '[uninstall] 提示：%s\n' "$*" >&2; }
die()  { printf '[uninstall] 错误：%s\n' "$*" >&2; exit 1; }

usage() {
  cat <<'EOF'
西窗 Docket · 零付费开源卸载（D-1 草案）

用法：scripts/uninstall.sh [选项]

选项：
  --app-dir DIR   App 安装目录（默认 $HOME/Applications）
  --bin-dir DIR   dk 软链目录（默认 $HOME/.local/bin）
  --dry-run       只打印将执行的动作，不实际删除
  -h, --help      显示本帮助

默认不删除任何数据：
  - 保留 ~/Library/Application Support/Docket/（任务库、token 等）
  - 保留 ~/Library/Logs/Docket/（日志）
  需要清数据请自行手动删除（本脚本不提供自动清库，避免误删）。
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --app-dir) [ $# -ge 2 ] || die "--app-dir 需要参数"; APP_DIR="$2"; shift 2 ;;
    --bin-dir) [ $# -ge 2 ] || die "--bin-dir 需要参数"; BIN_DIR="$2"; shift 2 ;;
    --dry-run) DRY_RUN=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *)         die "未知参数：$1（用 --help 查看用法）" ;;
  esac
done

DEST="$APP_DIR/$APP_NAME"
INFO="$DEST/Contents/Info.plist"
LINK="$BIN_DIR/dk"
DEFAULT_BUNDLE_ID="com.pengjuan.docket"

BUNDLE_ID="$DEFAULT_BUNDLE_ID"
if [ -f "$INFO" ]; then
  PARSED="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$INFO" 2>/dev/null || true)"
  [ -n "$PARSED" ] && BUNDLE_ID="$PARSED"
fi
LABEL_APP="${BUNDLE_ID}.app"
LABEL_TICK="${BUNDLE_ID}.tick"
# v0.4 及以前 App 把 label 拼错成 `<bundle id>).app`（多一个右括号），一并清理
LABEL_LEGACY="${BUNDLE_ID}).app"
AGENT_DIR="$HOME/Library/LaunchAgents"
DOMAIN="gui/$(id -u)"

if [ "$DRY_RUN" = "1" ]; then
  log "[dry-run] 将 bootout / 移除 LaunchAgent：${LABEL_APP}、${LABEL_TICK}、${LABEL_LEGACY}"
  log "[dry-run] 将停止运行中的西窗（如存在）"
  log "[dry-run] 将移除指向 $DEST 的软链：${LINK}（如存在）"
  log "[dry-run] 将删除 App：${DEST}（仅当 bundle id 校验一致）"
  log "[dry-run] 将保留数据：$HOME/Library/Application Support/Docket/ 与 $HOME/Library/Logs/Docket/"
  exit 0
fi

# ---------- 1) LaunchAgent ----------
if command -v launchctl >/dev/null 2>&1; then
  for LABEL in "$LABEL_APP" "$LABEL_TICK" "$LABEL_LEGACY"; do
    if launchctl print "$DOMAIN/$LABEL" >/dev/null 2>&1; then
      log "停用 LaunchAgent：$LABEL"
      launchctl bootout "$DOMAIN/$LABEL" >/dev/null 2>&1 || warn "bootout $LABEL 返回非零（继续）"
    fi
    PLIST="$AGENT_DIR/$LABEL.plist"
    if [ -f "$PLIST" ]; then
      rm -f -- "$PLIST"
      log "已移除 plist：$PLIST"
    fi
  done
fi

# ---------- 2) 停止进程 ----------
if pgrep -x Docket >/dev/null 2>&1; then
  log "停止正在运行的西窗进程…"
  pkill -TERM -x Docket >/dev/null 2>&1 || true
  for _ in $(seq 1 25); do
    pgrep -x Docket >/dev/null 2>&1 || break
    sleep 0.2
  done
  if pgrep -x Docket >/dev/null 2>&1; then
    die "西窗仍在运行，请先手动退出（菜单「退出西窗」）后重试"
  fi
fi

# ---------- 3) dk 软链 ----------
if [ -L "$LINK" ]; then
  TARGET="$(readlink "$LINK" || true)"
  case "$TARGET" in
    "$APP_DIR"/*)
      rm -f -- "$LINK"
      log "已移除软链：$LINK"
      ;;
    *)
      warn "保留软链 ${LINK}（指向 ${TARGET}，不在 $APP_DIR 下）"
      ;;
  esac
elif [ -e "$LINK" ]; then
  warn "保留 ${LINK}（不是软链，非本脚本创建）"
fi

# ---------- 4) 删除 App（带校验） ----------
if [ -d "$DEST" ]; then
  if [ -f "$INFO" ]; then
    BID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$INFO" 2>/dev/null || true)"
    if [ "$BID" != "$BUNDLE_ID" ]; then
      die "拒绝删除：$DEST 的 bundle id（${BID}）与预期（${BUNDLE_ID}）不一致"
    fi
  else
    die "拒绝删除：$DEST 缺少 Info.plist，无法确认是本应用"
  fi
  rm -rf -- "$DEST"
  log "已删除 App：$DEST"
else
  log "未发现已安装的 App：$DEST"
fi

# ---------- 5) 数据保留说明 ----------
log "卸载完成。已保留："
log "  - 任务数据库：$HOME/Library/Application Support/Docket/"
log "  - 日志：$HOME/Library/Logs/Docket/"
log "  如需彻底清理，请自行手动删除以上目录（本脚本不会自动删库）。"
