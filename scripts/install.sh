#!/bin/bash
# 西窗 Docket · 零付费开源安装脚本（D-1 草案；未在正式环境执行）
#
# 口径（docs/LaunchAgent自用与产品化可行性评估.md §6）：
#   - 零付费：SwiftPM + Command Line Tools 源码构建，ad-hoc 签名（codesign --sign -）
#   - 不购买/不依赖 Apple Developer 账号，不做公证；不自动清 quarantine
#   - 固定安装目录：~/Applications/西窗Docket.app（可 --app-dir 覆盖）
#   - App 内随包 CLI：Contents/Resources/bin/{dk,docket-tick.sh}
#   - 用户 CLI 软链：~/.local/bin/dk -> App 内 dk（可 --bin-dir 覆盖）
#   - 可选用户级 LaunchAgent（--with-launchagent / --with-tick），按实际 $HOME 动态生成 plist
#   - 不触碰数据库 ~/Library/Application Support/Docket/（升级/卸载都不删数据）
#
# 用法：scripts/install.sh [--config release|debug] [--skip-build]
#                          [--app-dir DIR] [--bin-dir DIR]
#                          [--with-launchagent] [--with-tick]
#                          [--no-open] [--dry-run] [-h|--help]
set -euo pipefail

APP_NAME="西窗Docket.app"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

CONFIG="release"
SKIP_BUILD=0
WITH_APP_AGENT=0
WITH_TICK_AGENT=0
NO_OPEN=0
DRY_RUN=0
APP_DIR="$HOME/Applications"
BIN_DIR="$HOME/.local/bin"

log()  { printf '[install] %s\n' "$*"; }
warn() { printf '[install] 提示：%s\n' "$*" >&2; }
die()  { printf '[install] 错误：%s\n' "$*" >&2; exit 1; }

usage() {
  cat <<'EOF'
西窗 Docket · 零付费开源安装（D-1 草案）

用法：scripts/install.sh [选项]

选项：
  --config release|debug   构建配置（默认 release）
  --skip-build             复用 build/西窗Docket.app 与 build/dk，不重新构建
  --app-dir DIR            App 安装目录（默认 $HOME/Applications）
  --bin-dir DIR            dk 软链目录（默认 $HOME/.local/bin）
  --with-launchagent       写入并启用用户级 LaunchAgent（登录自启 + 异常保活）
  --with-tick              同时写入按需巡检 tick LaunchAgent（到期只读检查）
  --no-open                安装后不自动打开 App
  --dry-run                只打印计划，不写盘、不调用 launchctl
  -h, --help               显示本帮助

说明：
  - 不会自动清除 com.apple.quarantine；不会修改/删除任务数据库。
  - 卸载用 scripts/uninstall.sh（默认保留数据库与日志）。
  - 需要 macOS + Xcode Command Line Tools（swift / codesign / plutil）。
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --config)        [ $# -ge 2 ] || die "--config 需要参数"; CONFIG="$2"; shift 2 ;;
    --skip-build)    SKIP_BUILD=1; shift ;;
    --app-dir)       [ $# -ge 2 ] || die "--app-dir 需要参数"; APP_DIR="$2"; shift 2 ;;
    --bin-dir)       [ $# -ge 2 ] || die "--bin-dir 需要参数"; BIN_DIR="$2"; shift 2 ;;
    --with-launchagent) WITH_APP_AGENT=1; shift ;;
    --with-tick)     WITH_TICK_AGENT=1; shift ;;
    --no-open)       NO_OPEN=1; shift ;;
    --dry-run)       DRY_RUN=1; shift ;;
    -h|--help)       usage; exit 0 ;;
    *)               die "未知参数：$1（用 --help 查看用法）" ;;
  esac
done

case "$CONFIG" in release|debug) ;; *) die "--config 只支持 release 或 debug" ;; esac

# ---------- 预检 ----------
[ "$(uname -s)" = "Darwin" ] || die "仅支持 macOS"
[ -f "$ROOT/Package.swift" ] || die "找不到 $ROOT/Package.swift —— 请在 Docket 仓库的 scripts/ 目录下运行"

DEST="$APP_DIR/$APP_NAME"

if [ "$DRY_RUN" = "1" ]; then
  log "[dry-run] 仓库根：${ROOT}（config=${CONFIG}，skip-build=${SKIP_BUILD}）"
  log "[dry-run] App 安装到：$DEST"
  log "[dry-run] dk 软链：$BIN_DIR/dk -> $DEST/Contents/Resources/bin/dk"
  log "[dry-run] LaunchAgent：app=${WITH_APP_AGENT}，tick=$WITH_TICK_AGENT"
  log "[dry-run] 不会触碰数据库 ~/Library/Application Support/Docket/；不自动清 quarantine"
  exit 0
fi

if [ "$SKIP_BUILD" = "0" ]; then
  command -v swift >/dev/null 2>&1 || die "找不到 swift：请先安装 Xcode Command Line Tools（xcode-select --install）"
fi
for tool in codesign plutil launchctl id; do
  command -v "$tool" >/dev/null 2>&1 || die "系统缺少命令：$tool"
done

# ---------- 构建 ----------
if [ "$SKIP_BUILD" = "1" ]; then
  log "跳过构建（--skip-build），复用现有产物"
  APP_SRC="$ROOT/build/$APP_NAME"
  DK_SRC="$ROOT/build/dk"
else
  log "构建（${CONFIG}）：scripts/bundle.sh $CONFIG"
  "$ROOT/scripts/bundle.sh" "$CONFIG"
  APP_SRC="$ROOT/build/$APP_NAME"
  SWIFT_BIN="$(swift build -c "$CONFIG" --show-bin-path 2>/dev/null | tail -n 1)"
  DK_SRC="$SWIFT_BIN/dk"
  # 同步一份到 build/dk，保持与 README 约定一致（已有则覆盖为同版本）
  if [ -x "$DK_SRC" ]; then
    cp -f "$DK_SRC" "$ROOT/build/dk" 2>/dev/null || true
  fi
fi

[ -d "$APP_SRC" ] || die "找不到构建产物：$APP_SRC"
[ -x "$APP_SRC/Contents/MacOS/Docket" ] || die "App 可执行文件缺失：$APP_SRC/Contents/MacOS/Docket"
[ -x "$DK_SRC" ] || die "找不到 dk：${DK_SRC}（先正常构建或检查 build/dk）"
[ -f "$ROOT/scripts/launchd/docket-tick.sh" ] || die "缺少 scripts/launchd/docket-tick.sh"

if xattr -p com.apple.quarantine "$APP_SRC" >/dev/null 2>&1; then
  warn "源 App 带 com.apple.quarantine 标记；本脚本不会自动清除（是否放行由你自行决定）"
fi

BUNDLE_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP_SRC/Contents/Info.plist" 2>/dev/null || true)"
[ -n "$BUNDLE_ID" ] || die "无法从 Info.plist 读取 CFBundleIdentifier"
LABEL_APP="${BUNDLE_ID}.app"
LABEL_TICK="${BUNDLE_ID}.tick"
AGENT_DIR="$HOME/Library/LaunchAgents"
LOG_DIR="$HOME/Library/Logs/Docket"
DOMAIN="gui/$(id -u)"

log "bundle id：${BUNDLE_ID}；目标：$DEST"

# ---------- 停旧实例（保活由 launchd 负责时先 bootout，避免换包期间被拉起） ----------
WAS_APP_AGENT=0
WAS_TICK_AGENT=0
if command -v launchctl >/dev/null 2>&1; then
  if launchctl print "$DOMAIN/$LABEL_APP" >/dev/null 2>&1; then
    WAS_APP_AGENT=1
    log "暂停已有 LaunchAgent：$LABEL_APP"
    launchctl bootout "$DOMAIN/$LABEL_APP" >/dev/null 2>&1 || true
  fi
  if launchctl print "$DOMAIN/$LABEL_TICK" >/dev/null 2>&1; then
    WAS_TICK_AGENT=1
    launchctl bootout "$DOMAIN/$LABEL_TICK" >/dev/null 2>&1 || true
  fi
fi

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

# ---------- 组装、签名、原子替换 ----------
mkdir -p "$APP_DIR" "$LOG_DIR" "$AGENT_DIR"
STAGE="$(mktemp -d "$APP_DIR/.docket-install.XXXXXX")"
cleanup() { rm -rf "$STAGE" 2>/dev/null || true; }
trap cleanup EXIT

cp -R "$APP_SRC" "$STAGE/$APP_NAME"
STAGE_APP="$STAGE/$APP_NAME"
mkdir -p "$STAGE_APP/Contents/Resources/bin"
cp "$DK_SRC" "$STAGE_APP/Contents/Resources/bin/dk"
chmod 755 "$STAGE_APP/Contents/Resources/bin/dk"
cp "$ROOT/scripts/launchd/docket-tick.sh" "$STAGE_APP/Contents/Resources/bin/docket-tick.sh"
chmod 755 "$STAGE_APP/Contents/Resources/bin/docket-tick.sh"

log "ad-hoc 签名（不依赖开发者账号）"
codesign --force --sign - "$STAGE_APP/Contents/Resources/bin/dk" >/dev/null 2>&1
codesign --force --sign - "$STAGE_APP" >/dev/null 2>&1
codesign --verify --verbose=2 "$STAGE_APP" >/dev/null 2>&1 || die "codesign 校验失败（${STAGE_APP}）"

BACKUP=""
if [ -e "$DEST" ]; then
  BACKUP="$APP_DIR/.西窗Docket.app.old.$$"
  rm -rf -- "$BACKUP" 2>/dev/null || true
  mv "$DEST" "$BACKUP"
fi
if ! mv "$STAGE_APP" "$DEST"; then
  [ -n "$BACKUP" ] && mv "$BACKUP" "$DEST" || true
  die "替换 App 失败，已恢复原安装"
fi
[ -n "$BACKUP" ] && rm -rf -- "$BACKUP" 2>/dev/null || true
log "已安装：$DEST"

# ---------- dk 软链（不覆盖非本应用的文件） ----------
LINK="$BIN_DIR/dk"
mkdir -p "$BIN_DIR"
if [ -L "$LINK" ]; then
  EXIST_TARGET="$(readlink "$LINK" || true)"
  case "$EXIST_TARGET" in
    "$APP_DIR"/*) : ;;
    */西窗.app/Contents/Resources/bin/dk|*/西窗Docket.app/Contents/Resources/bin/dk)
      log "检测到旧版 dk 软链（${EXIST_TARGET}），将迁移指向新版 ${DEST}" ;;
    *) die "$LINK 当前指向 ${EXIST_TARGET}（不是本应用安装目录），为避免覆盖已中止；请先手动处理" ;;
  esac
elif [ -e "$LINK" ]; then
  die "$LINK 已存在且不是软链，为避免覆盖已中止；请先移走或改用 --bin-dir"
fi
ln -sfn -- "$DEST/Contents/Resources/bin/dk" "$LINK"
log "已链接：$LINK -> $DEST/Contents/Resources/bin/dk"
case ":$PATH:" in
  *":$BIN_DIR:"*) : ;;
  *) warn "$BIN_DIR 不在当前 PATH；请把 export PATH=\"$BIN_DIR:\$PATH\" 加入 shell 配置（本脚本不改你的 rc 文件）" ;;
esac

# 快速自检：随包 dk 可执行（无参数仅打印用法，不会读写任务库）
"$DEST/Contents/Resources/bin/dk" >/dev/null 2>&1 || warn "随包 dk 无法运行，请检查 App 完整性与架构（$(uname -m)）"

# ---------- 可选 LaunchAgent（plist 由实际 $HOME / 实际 bundle 路径生成） ----------
xml_escape() { printf '%s' "$1" | sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g'; }

write_app_plist() {
  local plist="$AGENT_DIR/$LABEL_APP.plist"
  cat > "$plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>$(xml_escape "$LABEL_APP")</string>
    <key>ProgramArguments</key>
    <array>
        <string>$(xml_escape "$DEST/Contents/MacOS/Docket")</string>
        <string>--autostart</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <dict>
        <key>SuccessfulExit</key>
        <false/>
    </dict>
    <key>ThrottleInterval</key>
    <integer>10</integer>
    <key>LimitLoadToSessionType</key>
    <string>Aqua</string>
    <key>ProcessType</key>
    <string>Interactive</string>
    <key>StandardOutPath</key>
    <string>$(xml_escape "$LOG_DIR/app.log")</string>
    <key>StandardErrorPath</key>
    <string>$(xml_escape "$LOG_DIR/app.err.log")</string>
</dict>
</plist>
EOF
  plutil -lint "$plist" >/dev/null || die "生成的 App LaunchAgent plist 校验失败：$plist"
  chmod 644 "$plist"
  launchctl bootstrap "$DOMAIN" "$plist" || die "launchctl bootstrap 失败：$plist"
  log "已启用登录自启 LaunchAgent：${LABEL_APP}（bootstrap ${DOMAIN}）"
}

write_tick_plist() {
  local plist="$AGENT_DIR/$LABEL_TICK.plist"
  cat > "$plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>$(xml_escape "$LABEL_TICK")</string>
    <key>ProgramArguments</key>
    <array>
        <string>/bin/bash</string>
        <string>$(xml_escape "$DEST/Contents/Resources/bin/docket-tick.sh")</string>
    </array>
    <key>EnvironmentVariables</key>
    <dict>
        <key>DOCKET_DK</key>
        <string>$(xml_escape "$DEST/Contents/Resources/bin/dk")</string>
    </dict>
    <key>RunAtLoad</key>
    <true/>
    <key>StartInterval</key>
    <integer>60</integer>
    <key>ThrottleInterval</key>
    <integer>10</integer>
    <key>LimitLoadToSessionType</key>
    <string>Aqua</string>
    <key>ProcessType</key>
    <string>Background</string>
    <key>Nice</key>
    <integer>5</integer>
    <key>LowPriorityIO</key>
    <true/>
    <key>StandardOutPath</key>
    <string>$(xml_escape "$LOG_DIR/tick.log")</string>
    <key>StandardErrorPath</key>
    <string>$(xml_escape "$LOG_DIR/tick.err.log")</string>
</dict>
</plist>
EOF
  plutil -lint "$plist" >/dev/null || die "生成的 tick LaunchAgent plist 校验失败：$plist"
  chmod 644 "$plist"
  launchctl bootstrap "$DOMAIN" "$plist" || die "launchctl bootstrap 失败：$plist"
  log "已启用到期巡检 LaunchAgent：$LABEL_TICK"
}

# 升级时保留原先已启用的状态；新安装只在显式传参时启用
if [ "$WITH_APP_AGENT" = "1" ] || [ "$WAS_APP_AGENT" = "1" ]; then
  write_app_plist
fi
if [ "$WITH_TICK_AGENT" = "1" ] || [ "$WAS_TICK_AGENT" = "1" ]; then
  write_tick_plist
fi

# ---------- 打开 App（已由 LaunchAgent 拉起则不重复 open） ----------
if [ "$NO_OPEN" = "1" ]; then
  log "跳过打开 App（--no-open）"
elif [ "$WITH_APP_AGENT" = "1" ] || [ "$WAS_APP_AGENT" = "1" ]; then
  log "App 由 LaunchAgent（RunAtLoad）启动"
else
  open "$DEST" || warn "open 失败，请手动双击 $DEST"
fi

log "完成。数据库未动：$HOME/Library/Application Support/Docket/"
log "卸载请运行：$ROOT/scripts/uninstall.sh"
