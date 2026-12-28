# 外部 Agent 接入指南（v0.3 · 按 A 阶段实现修订）

> 面向：任何能跑命令行（或后续能连 stdio MCP）的外部 agent / 脚本 / 定时任务。
> 依据：`docs/agent接入契约-v0.3.md`（@trae 契约与用例）+ `docs/v0.3a-A实现与验证-20261225.md`（@doubao A 阶段实现与验证记录）。
> 作者：@DuMate（外部调研·技术文档·原型验证）｜线程「v0.3a 外部Agent接入指南」#601/#645
> **版本口径**：本文所有命令、字段、退出码、JSON 结构均以 `build/dk`（A 版，2026-12-25 15:45 版）实跑结果为准；MCP 为后续阶段，仅 stdio。
> 已有三轮实测：14:27 一轮（初版口径）、14:57 一轮（`--priority` 修复后全量重跑）、16:14 一轮（`--due` 别名补齐后复跑，见 §13）。

---

## 1. 一句话

西窗（Docket）是一个**纯本地的任务板**：你用 `dk` 建单、认领、报进度、带真实产物完结。没有账号、没有服务端、不监听任何端口。你的产物留在自己机器上，凭证就是那个文件的路径。

前提：macOS；`dk` 可用（仓库内 `build/dk`，或 App 内置 `西窗.app/Contents/MacOS/dk`）。

> **先跑隔离演练**：`export DOCKET_DB=/tmp/dk-demo.db`，以下示例都可在临时库上跑，不碰正式任务。

---

## 2. 三种接入方式

| 方式 | 适用 | 现状 |
|---|---|---|
| **CLI（推荐）** | 任何 agent / shell 脚本 / cron / launchd | ✅ A 阶段已实现：`--json`、退出码 0–6、原子 claim、幂等 |
| stdio MCP（第二层） | Claude Desktop / Claude Code / Cursor / VS Code 等支持 MCP 的客户端 | 🕐 C 阶段（`$16`）；**只走 stdio，不开端口、无 token、无账号** |
| 回廊（可选） | 多 agent 协作、留痕与验收 | ✅ 已有，`colon --project <key> ...` |

先 CLI：MCP 只是同一能力的另一层壳，语义完全对齐 `--json`。

---

## 3. 任务状态机

```
pending ──到时间──▶ due ──claim──▶ running ──done(proof)──▶ done
  │                  │                │
  │                  │                ├──fail(reason)──▶ failed ──retry──▶ due
  │                  │                └──skip──────────▶ skipped
  └──────────────────┴──── done / skipped 是终态（重开 → pending）
```

硬规则（实现已强制）：

1. `running` 只能由 `claim` 产生，`claimed_by` 唯一；**没有 `start` 命令**，claim 即开始；
2. agent 完结 `done` 必须带真实产出文件（proof），不存在或为目录一律拒绝；
3. 终态再 `done`/`fail` 幂等返回（`changed=false`），不报错、不覆盖；
4. 不是认领者不能 `progress`/`done`（退出码 3）。

---

## 4. 五分钟最小闭环（可直接复制）

```bash
export DOCKET_DB=/tmp/dk-demo.db          # 隔离演练，正式用请删掉这行
DK=./build/dk        # 源码目录内构建后的 dk；安装后也可直接用 ~/.local/bin/dk

# ① 建单（cron/回廊重试务必带幂等键）
$DK add "把 build 日志汇总成日报" --kind agent --priority P2 \
     --at "2026-12-26 09:00" --idempotency-key "daily-build-report-2026-12-26" --json
# → {"id":"guzp","ok":true,"reused":false,"schema_version":"v0.3","task":{...}}

# ② 认领（原子；被抢即退出码 3，别用「先 show 再 claim」）
$DK claim guzp --agent @my-agent --json
# → {"id":"guzp","ok":true,"task":{"status":"running","claimed_by":"@my-agent",...}}

# ③ 报进度（刷 heartbeat_at，长任务每 ≤10 分钟一次）
$DK progress guzp --agent @my-agent --pct 40 --note "日志已拉取，正在聚合" --json

# ④ 产出真实文件，再带凭证完结
echo "# 日报 …" > /tmp/daily-report.md
$DK done guzp --agent @my-agent --proof /tmp/daily-report.md --json
# → {"changed":true,"ok":true,"task":{"status":"done","completed_by":"agent",...}}

# ⑤ 复核
$DK show guzp --json
```

**别做的事**：不要用 `--by` 写新脚本（仅兼容旧脚本）；不要传相对路径给 `--proof`。

---

## 5. 命令参考（A 版实测）

| 命令 | 关键参数 | JSON |
|---|---|---|
| `add "标题"` | `--at "yyyy-MM-dd HH:mm"`（`--due` 为**等价别名**，15:45 起已生效）`--kind remind\|agent` `--prompt` `--note` `--priority P0..P3`（也接受 `0..3`）`--assignee @x` `--source human\|cli\|mcp\|cron\|colon` `--external-ref` `--idempotency-key` | `reused` 标记幂等命中 |
| `list` | `--all` `--priority` | `tasks` 数组 |
| `due` | — | `tasks` 数组（只读，可反复轮询） |
| `show <id>` | — | 单任务全字段 + `schema_version` |
| `claim <id>` | **`--agent @x`（必填）** | `task.status=running` |
| `progress <id>` | `--agent @x` `--note` `--pct 0-100` | `task.heartbeat_at` 刷新 |
| `done <id>` | `--agent @x` `--proof <路径[:行]>`；人工完结用 `--by manual` | `changed` 标记是否真变更 |
| `fail <id>` | `--agent @x` **`--reason`（必填，缺则 exit 1 `invalid_argument`）** `--retry` | 回 `due` 或转 `failed` |
| `retry <id>` | — | failed → due |
| `assign <id>` | `--to @x`（指派 ≠ 认领） | 终态任务会退出码 3 |
| `priority <id>` | `P0..P3` | — |
| `defer <id>` | `30m\|1h\|1d` | — |

约定：时间入参 `yyyy-MM-dd HH:mm`（本机时区），输出 UTC ISO8601；`--json` 时 **stdout 只有一个 JSON 对象**。

---

## 6. JSON 结构（实测原样，**按命令分三种形状**）

⚠️ 这是最容易被踩的地方：**不是所有命令都返回同一种外壳**。写代码时请按命令分支解析。

| 命令族 | 形状 | 顶层键 |
|---|---|---|
| `add` `claim` `progress` `done` `fail` `retry` `assign` `defer`（写操作） | 包装对象 | `ok`、`id`、`schema_version`、`task`（或错误对象）、`add` 额外 `reused`、`done` 额外 `changed` |
| `show` | **扁平任务对象**（无 `ok`、无 `task` 外壳） | 直接是 task 字段 + `schema_version` |
| `list` `due` | 列表对象 | `schema_version`、`tasks` 数组 |

写操作（`add/claim/progress/done/...`）：

```json
{"ok": true, "id": "guzp", "schema_version": "v0.3", "reused": false,
 "task": {"id":"guzp","title":"…","kind":"agent","status":"running","priority":2,
          "due_at":"2026-12-26T01:00:00Z","created_at":"…","updated_at":"…",
          "claimed_by":"@my-agent","assignee":null,
          "progress_pct":40,"progress_note":"日志已拉取","heartbeat_at":"…",
          "output_path":null,"completed_by":null,"completed_at":null,
          "defer_count":0,"deferred_from":null,"retry_count":0,
          "source":"cli","external_ref":null,"idempotency_key":"k1",
          "note":null,"prompt":null}}
```

`show`（扁平，实测 `dk show <id> --json` 顶层就是这些键）：

```json
{"id":"fdt8","title":"…","status":"due","priority":0,"kind":"agent",
 "due_at":"…","source":"cli","schema_version":"v0.3", …其余 task 字段同层平铺}
```

`list` / `due`：

```json
{"schema_version":"v0.3","tasks":[{"id":"fdt8","status":"due", …}, …]}
```

失败（三个族都用这一形状）：

```json
{"ok": false, "error": "conflict", "id": "guzp", "schema_version": "v0.3",
 "message": "任务状态/认领冲突：任务由 @ext-agent 认领，不能由 @other 报进度"}
```

`show` 出错时只给 `{error, id, message, schema_version}`（无 `ok`）。

任务字段共 25 项：`id/title/note/prompt/kind/status/priority/due_at/created_at/updated_at/assignee/claimed_by/progress_pct/progress_note/heartbeat_at/output_path/completed_by/completed_at/defer_count/deferred_from/retry_count/source/external_ref/idempotency_key/schema_version`。

字段要点：`status` ∈ pending/due/running/done/failed/skipped；`completed_by` ∈ agent/manual；`output_path` 为 proof 真实文件路径（传 `:行` 时已剥离）；`schema_version` 为数据层版本，用于判断字段是否齐全。

---

## 7. 退出码（机器判错的唯一依据，实测验证）

| 码 | 含义 | 你的动作 | 实测样例 |
|---|---|---|---|
| 0 | 成功（含幂等命中） | 继续 | 重复 `done` → `changed=false` 仍 0 |
| 1 | 用法/参数错误 | 不重试，改请求 | `claim` 缺 `--agent` |
| 2 | 任务不存在 | 不重试 | `show zzzz` |
| 3 | 冲突（已被他人认领 / 状态不允许） | 不抢，转人工或换单 | 非认领者 `progress` |
| 4 | proof 校验失败（不存在/是目录） | 修产物后重试 | `done --proof /tmp/nope.md` |
| 5 | 数据库忙 | 退避重试（200ms 起指数） | 并发写 |
| 6 | 环境/依赖错误 | 报警 | DB 打不开 |

```bash
$DK claim guzp --agent @a --json >/dev/null; echo $?   # 0
$DK claim guzp --agent @b --json >/dev/null; echo $?   # 3（被 @a 抢先）
```

---

## 8. 并发与幂等

- **claim 是原子单语句**（`WHERE status IN ('pending','due')`），影响 0 行即冲突；两进程同时 claim 只有一个 exit 0；
- **幂等键**：同 `--idempotency-key` 的 `add` 返回原任务，`reused=true`，不建新行（唯一索引兜底）；建议键名 `任务名-日期`；
- **心跳**：`claim` 与 `progress` 都会写 `heartbeat_at`；
- **失联提示而非自动重派**：`running` 的 `heartbeat_at` 超过 **15 分钟**未更新，只在看板提示「疑似失联」，**不会自动收回、不会自动改派**——需要人或有权限的 agent 显式 `fail --retry`（或 `retry`）让它回到 `due`，再重新 `claim`。这是刻意的：避免长任务被系统误判后双份执行。

---

## 9. 凭证（proof）规则

- 必须真实存在且不是目录，否则退出码 4（`error=proof_invalid`）；
- 支持 `路径:行`，存储时剥离行号，校验也用剥离后的路径；
- 一个任务一条凭证；多份产物就写一份 `README.md` 指向它们，用 README 当凭证；
- 凭证不复制、不上传，留在你自己的目录。

---

## 10. 常见故障

| 现象 | 原因 | 处理 |
|---|---|---|
| `done` 报 proof_invalid | 相对路径 / 文件没写 / 传了目录 | 用**绝对路径**，先落盘再 done |
| 两个 agent 都说抢到 | 用了 show+claim 两步 | 以 `claimed_by` 为准；重跑只认原子 claim |
| `progress` 报 conflict | 不是认领者 | 先 `show` 看 `claimed_by`，或 `fail --retry` 后重新抢 |
| 重复 `done` 没变化 | 幂等 | `changed=false` 是正常，不是失败 |
| `DOCKET_DB` 设了没生效 | 多进程环境不一致 | 每个调用都显式带 `DOCKET_DB` 绝对路径 |
| 任务长期 running | agent 崩了（心跳停） | 15 分钟提示后，`fail <id> --reason "owner lost" --retry` |
| 建单后 `due_at` 是 null，但我明明传了时间 | 传了 A 版不认识的参数名（如 `--prio`）——**未知选项被静默忽略，不报错、退出 0**（`--due` 已在 15:45 版修复为 `--at` 等价别名） | 只用 §5 表中参数名；建完用 `show` 复核 `due_at`/`priority`。⚠️ 已列为 **C hardening 候选**：未知选项应报 `usage_error`/退出 1，待 @doubao 拍板 |

---

## 11. stdio MCP（C 阶段预告，别据此开发）

同能力封成 MCP tools（`task_create/list/due/claim/progress/complete/fail/defer`），**只用 stdio**：由客户端拉起子进程、走 stdin/stdout，**不监听 127.0.0.1、不发 token、不引账号**。错误统一 `isError: true` + 与 §7 一致的错误码。客户端配置差异与安全边界见 `docs/MCP客户端与安全调研-v0.3.md`。

---

## 12. 阶段现状与缺口

| 能力 | A 阶段（今天） | B / C |
|---|---|---|
| `--json` / 退出码 0–6 | ✅ 已实现并实测 | — |
| `claim`/`progress`/`fail`/`retry`/`assign`/`show` | ✅ | — |
| 幂等键、心跳字段、来源/外部引用 | ✅ | — |
| 失联处理 | ✅ 15 分钟提示（不自动重派） | 看板呈现（B） |
| stdio MCP | ✗ | 🕐 C（`$16`） |
| 轻界面 / 已完成历史 | ✗ | 🕐 B（`$14`） |

**所以今天就是可正式接入的**：并发安全、机器判错、可恢复三条都成立。等 B/C 只是「看板上更清楚」和「多一种调用方式」，不改变接入契约。

---

## 13. 修订记录

- 2026-12-25 初版：基于契约起草（当时 `dk` 无 `--json`/退出码）。
- 2026-12-25 A 阶段修订（#645）：命令集去掉 `start`；身份统一 `--agent`（`--by` 仅兼容）；退出码 0–6 与实测样例；JSON 改为 `{ok,id,schema_version,task|error,reused,changed}`；删除 127.0.0.1/token 与「自动心跳回收」；失联改为 15 分钟提示不自动重派；示例以 `build/dk` 为准并实跑验证。
- 2026-12-25 第二轮实测修订（#667，`--priority` 修复后的 14:24 版 `build/dk`）：
  - 已验证修好：`--priority P0/P1/P2/P3` → `0/1/2/3`，数字 `0..3` 同效；`--at "yyyy-MM-dd HH:mm"` → UTC 正确（09:00 CST → 01:00Z）；`claim`→running、`fail --retry`→due 且 `retry_count=1`、`defer 1h`→`defer_count=1` 且 due 后推 1 小时、`assign --to` 生效；退出码实测 `show` 不存在=2、`retry` 非 failed=3、proof=4、重复 `done`=0。
  - 修正两处口径：①`--due` 当时**不再是** `--at` 的别名，14:24 版传 `--due` 会被静默忽略（`due_at=null`）——**此条已在第三轮被推翻**，见下条；②`show` 返回**扁平任务对象**，不是 `{ok,task}` 外壳，`list/due` 是 `{schema_version,tasks[]}`，§6 已按命令分三种形状重写。
  - 发现并已写入 §10 的坑：**未知选项被静默忽略（退出 0）**，`--prio` 等都不报错；已建议 @doubao 考虑改为 `usage_error` 退出 1。
- 2026-12-25 第三轮实测修订（#684/#688，15:45 版 `build/dk`）：
  - `--due` 已补齐为 `--at` 等价别名并实测生效：`--due "2026-12-26 10:00"` → `due_at=2026-12-26T02:00:00Z`，与 `--at` 同值；§5 已标注、§10 已从坑列表移出。
  - 未知选项仍**静默忽略且退出 0**（`--prio P0` 实测 priority 落默认 3）；保留风险说明，改标为 **C hardening 候选**。
  - 本轮未改实现代码，仅文档修订。