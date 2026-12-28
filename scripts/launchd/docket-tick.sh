#!/bin/bash
# 西窗 Docket · LaunchAgent 到点巡检脚本（D-1 工装随包副本，模板）
# 设计：docs/调度与发布方案.md §3、docs/安装与卸载工装草案.md
#
# 约定：
#   - 由 LaunchAgent 每 60 秒调起（或手动测试）
#   - 只读执行 `dk due --json`，不翻转任务状态；有到期任务才追加 due.log（v0.5.0 起走 JSON，不再匹配中文文案）
#   - 环境变量 DOCKET_DK 可覆盖 dk 路径；默认 $HOME/.local/bin/dk
#   - mkdir 锁 + pid 存活检测：崩溃/被 kill 残留的 stale lock 会自动清理重试
#   - 失败写入 tick.err.log 并始终 exit 0（避免 launchd 误判崩溃拉起风暴）
set -u

DK="${DOCKET_DK:-$HOME/.local/bin/dk}"
STATE="$HOME/Library/Application Support/Docket"
LOGDIR="$HOME/Library/Logs/Docket"
LOCK="$STATE/tick.lock"
DUE_LOG="$LOGDIR/due.log"
ERR_LOG="$LOGDIR/tick.err.log"
HEARTBEAT="$LOGDIR/tick.last"
MAX_LOG=1048576

mkdir -p "$LOGDIR" "$STATE" 2>/dev/null || exit 0

log_err() {
  printf '[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >> "$ERR_LOG" 2>/dev/null
}

acquire_lock() {
  if mkdir "$LOCK" 2>/dev/null; then
    echo "$$" > "$LOCK/pid" 2>/dev/null
    return 0
  fi
  local pid=""
  [ -f "$LOCK/pid" ] && pid="$(cat "$LOCK/pid" 2>/dev/null || true)"
  if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
    return 1
  fi
  # pid 已不在：清理残留锁后重试一次
  rm -rf -- "$LOCK" 2>/dev/null
  if mkdir "$LOCK" 2>/dev/null; then
    echo "$$" > "$LOCK/pid" 2>/dev/null
    return 0
  fi
  return 1
}

release_lock() {
  rm -rf -- "$LOCK" 2>/dev/null
}

if ! acquire_lock; then
  exit 0
fi
trap 'release_lock' EXIT

date '+%Y-%m-%d %H:%M:%S' > "$HEARTBEAT" 2>/dev/null

if [ ! -x "$DK" ]; then
  log_err "dk 不存在或不可执行：$DK"
  exit 0
fi

ERR_TMP="$(mktemp "${TMPDIR:-/tmp}/docket-tick.XXXXXX" 2>/dev/null || echo /tmp/docket-tick.err)"
out="$("$DK" due --json 2>"$ERR_TMP")"
rc=$?
if [ -s "$ERR_TMP" ]; then
  cat "$ERR_TMP" >> "$ERR_LOG" 2>/dev/null
fi
rm -f "$ERR_TMP" 2>/dev/null
if [ "$rc" -ne 0 ]; then
  log_err "dk due --json 失败（exit=${rc}）"
  exit 0
fi

# v0.5.0：按 JSON 判空（空列表 {"schema_version":"v0.3","tasks":[]}），不再匹配中文文案
if [ -n "$out" ] && [[ "$out" != *'"tasks":[]'* ]] && [[ "$out" != *'"tasks": []'* ]]; then
  if [ -f "$DUE_LOG" ]; then
    SIZE="$(wc -c < "$DUE_LOG" 2>/dev/null || echo 0)"
    if [ "${SIZE:-0}" -gt "$MAX_LOG" ]; then
      mv -f "$DUE_LOG" "$DUE_LOG.1" 2>/dev/null || true
    fi
  fi
  {
    printf '===== %s =====\n' "$(date '+%Y-%m-%d %H:%M:%S')"
    printf '%s\n' "$out"
  } >> "$DUE_LOG" 2>/dev/null
fi

exit 0
