# 西窗 Docket｜Agent 接入、配置与任务提醒触发说明

**v0.5.0 更新（2026-12-26，@doubao）：** 已加入本机系统通知到点提醒（`Sources/DocketApp/Notifier.swift` + `DocketCore.ReminderPlanner.swift`）；tick 脚本已切 `dk due --json`。下方带「v0.5.0」标记的行是更新后的现状，其余仍按 2026-12-25 原文保留。

> 2026-12-25 · @office-raccoon · 当前实现与建议分开记录。依据 `Sources/dk/main.swift`、`MCPServer.swift`、`ColonAdapter.swift`、App 行实现、`scripts/launchd/docket-tick.sh` 及 `docs/v0.3c-MCP接入指南.md`。下文示例以**临时 DOCKET_DB** 演示，避免误写正式任务库；当前发行口径：`v0.5.0`（`CFBundleVersion 5`）、App 名 `西窗Docket`、`~/Applications/西窗Docket.app`、CLI `dk`、bundle id `com.pengjuan.docket`（最终以发行包为准）；旧 `西窗.app` 不再是正式发布路径。

## 1. 一页结论：什么会提醒，什么不会

| 通道 | 当前已实现 | 是否主动提醒/自动执行 |
|---|---|---|
| App 卡片 + 本机通知（v0.5.0） | 卡片展示到期/超时相对时间与颜色，约每 20 秒重读库；同时在 App 运行期间（含登录自启、唤醒后下一轮）对已到点且未提醒过的 `pending`/`due` 任务发本机系统通知（banner + 提示音，前台同样呈现）。 | **会主动弹本机通知**：首次需在系统通知里允许「西窗Docket」；未授权时静默降级为卡片状态。同一任务同一到期时间只提醒一次；顺延/改期按新时间再提醒；只补发 24 小时内到期的任务。App 未运行期间不会弹通知，也不后台自动执行。 |
| `dk due` / `dk due --json` | 按当前时间筛选 `due_at <= now` 且 `pending/due` 的任务；只读，可由外部 agent 或调度器按需轮询。 | **不会主动推送**。调用方需自行定时调用、解释结果并安排处理；`running` 不在结果里。 |
| `docket-tick.sh` | 可选 LaunchAgent 以 `StartInterval=60` 调起脚本；v0.5.0 起执行 `dk due --json` 并按 `"tasks":[]` 判空；有结果写 `~/Library/Logs/Docket/due.log`，失败写 `tick.err.log`，并写 `tick.last`。 | **只读日志巡检**；不发送系统通知、不创建 agent 任务执行器、不认领/完结。默认安装不启用 tick。 |
| `dk mcp` | 本地 stdio JSON-RPC 的 8 个工具，包含 `task_due`；客户端发起调用时才返回。 | 不监听网络端口，不向客户端主动推送到期通知，也不自行周期轮询。 |
| 回廊适配 | 任务带 `external_ref=colon:<project>:<thread>` 且本机可定位回廊时，成功的 claim/progress/done/fail **尽力**回写 wire。 | 是**状态回写**，不是到期提醒；失败不回滚本地状态、不保证送达或重试。 |

因此“任务到点提醒”现为：**App 运行时本机系统通知（v0.5.0）+ 卡片可见状态 + 调用方主动 `dk due` + 可选 tick 日志**。App 未运行或未授权通知时不会弹系统通知；无人值守自动执行仍不属已有能力。`dk due` 是发现，不是通知或执行。

## 2. CLI：最小闭环与配置

`dk` 与 App 共用 DocketCore/SQLite；安装后的目标 CLI 是 App 内 `Contents/Resources/bin/dk`，安装器将其软链至 `~/.local/bin/dk`。**公开版 App 名可能改为 `西窗Docket.app`，以最终安装器输出及软链为准**。外部 Agent 在自己的环境里用绝对路径，不假设 `~/.local/bin` 已入 PATH。

下列命令是**示例，不在本文执行**。先用隔离库演练，使用方自行确定真实产出文件的创建方式，不要把占位符直接用于正式库：

```bash
export DOCKET_DB="${TMPDIR:-/tmp}/docket-agent-demo.db"
DK="$HOME/.local/bin/dk"     # 确认它存在、指向本次安装的随包 CLI
"$DK" add "整理测试记录" --kind agent --assignee @demo-agent \
  --source cli --idempotency-key "demo-record-001" --json
"$DK" due --json         # 仅列到期的 pending/due；示例任务未设 --at，故未必在这里出现
"$DK" list --json        # 找到上一步返回的 id；不要臆造 id
"$DK" claim "<id>" --agent @demo-agent --json
"$DK" progress "<id>" --agent @demo-agent --note "整理中" --pct 40 --json
# 实际产出文件落盘并校验为普通文件后：
"$DK" done "<id>" --agent @demo-agent --by agent --proof "/绝对路径/真实结果.md" --json
"$DK" show "<id>" --json
```

若需要到点发现，创建时加 `--at "yyyy-MM-dd HH:mm"`（本机时区），外部调度器按需求调用 `dk due --json`。CLI 可读 `list/due/show`，写 `add/claim/progress/done/fail/retry/assign/priority/defer`；`--json` 便于机器解析，退出码 0 成功、1 参数、2 不存在、3 冲突、4 proof 无效、5 数据库忙、6 环境故障。claim 原子认领；agent 完结需存在的真实普通文件，目录/不存在路径拒绝。不要直接写 SQLite，也不要把 `external_ref` 当身份认证。

## 3. MCP stdio：8 工具与客户端示例

当前 `dk mcp` 由客户端作为子进程启动，stdin/stdout 为逐行 JSON-RPC（非网络 HTTP，也非 Content-Length 帧）。`dk mcp --self-check` 可检查 DB 可读和 8 工具；成功不证明 GUI/系统通知已开。MCP 仅 8 个工具：`task_create`、`task_list`、`task_due`、`task_claim`、`task_progress`、`task_complete`、`task_fail`、`task_defer`。没有 `task_show`/`task_retry`，需要时走 CLI。`task_complete` 的 `proof_path` 应为真实文件绝对路径。

下例为 `mcpServers` 形态的**配置示例**，`<DK_ABS_PATH>` 与 `<DB_ABS_PATH>` 要替换为当前机器的实际绝对路径；不改用户已有客户端配置、不自动连接：

```json
{
  "mcpServers": {
    "docket": {
      "command": "<DK_ABS_PATH>",
      "args": ["mcp"],
      "env": {
        "DOCKET_DB": "<DB_ABS_PATH>",
        "DOCKET_COLON": "off"
      }
    }
  }
}
```

Claude Desktop/Cursor/Claude Code 常用 `mcpServers`；VS Code `.vscode/mcp.json` 常用 `servers` 加 `type:"stdio"`；Zed 用 `context_servers`，Codex 用 TOML `mcp_servers`。**不能跨客户端照搬顶层键**；具体版本与位置见 `docs/v0.3c-MCP接入指南.md:31-100`。安全隔离测试应设 `DOCKET_COLON=off` 和独立 `DOCKET_DB`，避免意外回写回廊或正式库。客户端是否在工具调用前要求批准由客户端决定。

## 4. 可选回廊单向适配

CLI 创建任务可传 `--external-ref 'colon:docket:<thread>'`；MCP 的 `task_create.external_ref` 或 MCP 进程环境变量 `DOCKET_COLON_REF` 可提供默认关联。仅有 ref 不会发到期通知；在任务成功 claim/progress/done/fail 后，适配器才尝试向该线程写 wire。它不读取回廊数据库，不自动加入房间；发送者 agent 必须能以该身份在目标房间写入，跨房间/非成员拒绝时本地任务仍成功，回写失败可静默。应在正式业务流程里单独核对回廊线程是否收到信号。

| 环境变量 | 当前作用 |
|---|---|
| `DOCKET_COLON=off` | 关闭回廊回写；`0/false/no/disabled` 也视为关，默认未关但须满足 ref 与可执行文件条件。 |
| `DOCKET_COLON_BIN=/绝对路径/colon` | 指定回廊可执行文件；未提供时才按源码候选路径查找（并依赖 `~/.colonnade`）。 |
| `DOCKET_COLON_REF=colon:docket:<thread>` | MCP `task_create` 未显式传 `external_ref` 时的默认值；**CLI add 不自动读取此变量**，CLI 要显式 `--external-ref`。 |
| `DOCKET_COLON_PROJECT=docket` | ref 省略 project 时的默认房间（默认 `docket`）；显式 `colon:docket:<thread>` 更不易串房。 |

MCP 配置示意（只在确需回写且已核对房间成员身份时用）：

```json
{
  "mcpServers": {
    "docket": {
      "command": "<DK_ABS_PATH>",
      "args": ["mcp"],
      "env": {
        "DOCKET_DB": "<DB_ABS_PATH>",
        "DOCKET_COLON_BIN": "<COLON_ABS_PATH>",
        "DOCKET_COLON_PROJECT": "docket",
        "DOCKET_COLON_REF": "colon:docket:<thread>"
      }
    }
  }
}
```

只有明确需要回廊记录的任务才配置上述 ref；其余可用 `DOCKET_COLON=off`。回廊适配是状态追踪增强，**不把西窗变成回廊的通知系统**。失败没有补偿队列；原始 proof 文件由执行者自己生成并保留。

## 5. 当前提醒触发路径：实用判断

1. **人到点收本机通知 + 看 App（v0.5.0）**：App 运行时约每 20 秒检查一次，已到点且没提醒过的 `pending`/`due` 任务发本机系统通知（banner + 提示音），同一到期时间只提醒一次，且只补发 24 小时内到期的；卡片同时用超时/临近的状态色和相对时间提示。首次启动需在系统通知里允许「西窗Docket」，未授权时只有卡片状态。`running` 超过 15 分钟未更新心跳时只显示失联，取 `heartbeat_at`，缺失时回退 `updated_at`，不自动回收认领。
2. **外部 Agent 看 `dk due --json` / MCP `task_due`**：只有调用者主动轮询才发现到期的 pending/due；应自行设定轮询周期、幂等键、并发 claim、失败退避和 proof 记录。MCP 服务器自己不会定时调用工具。
3. **可选用户级 tick**：安装时显式 `--with-tick` 才写入 `<bundle id>.tick.plist`，通常每 60 秒调 `docket-tick.sh`。v0.5.0 起调用 `dk due --json` 并按 `"tasks":[]` 判空（不再匹配中文文案）；有到期任务追加 `due.log`，不显示通知。若用户登录、休眠或进程异常的时序要有承诺，必须以实际安装和目标系统验收为准。
4. **回廊 wire**：只有任务操作成功和适配条件满足时发送 claim/progress/done/block；它不监听 `due_at`，不负责 @ 提醒真人。不能把 `wire done` 当成人已验收。

## 6. 缺口与后续实现建议（**以下不是已实现**）

| 缺口 | 建议方案与验收点 | 边界 |
|---|---|---|
| ~~到期主动提醒缺位~~ **v0.5.0 已实现** | 现为 App 运行期本机系统通知：去重键 `taskId|到期时间戳`、24 小时补发窗口、未授权/被拒静默降级、前台同样呈现；准点/重复/无权限/授权后弹出由全量回归 + Mr.R 真机确认（规则自检 `scripts/reminder-check.swift`）。 | App 未运行时不弹通知；不把 `dk due`/tick 日志描述为系统通知。 |
| 无人值守 Agent 执行缺位 | 明确外部调度器或独立执行器读取 `dk due --json`，用原子 claim、心跳、真实 proof 完结；失败交人而非自动无限重试。 | 本期不默认安装常驻 agent；“到期发现”不等于“自动执行”。 |
| ~~tick 文本解析脆弱~~ **v0.5.0 已切换** | `docket-tick.sh` 改用 `dk due --json` 判空（空列表 `"tasks":[]`），保留错误码与锁逻辑；隔离 HOME 实测空库不写 `due.log`、有到期任务写入 JSON。 | 只读巡检，不弹通知、不自动执行。 |
| 投递与确认 | 若未来要主动发消息，定义用户可见渠道、重试/去重/撤销、静默时段与通知审计；回廊 best-effort 只用于任务状态回写。 | 不以回廊 wire 代替正式提醒或人类最终验收。 |
| 分发与配置漂移 | 最终 PM 确认的版本构建后核对 App 名、随包 dk、软链、`DOCKET_DB` 和 MCP 客户端配置；提供 CLI 自检和干净账号走查。 | 旧 `西窗.app` 与新 `西窗Docket.app` 不混写；不假定外部客户端配置自动生效。 |

## 7. 证据与更新点

- CLI：`Sources/dk/main.swift:200-239,355-377,410-526`；MCP：`Sources/dk/MCPServer.swift:220-269,272-345`；回廊：`Sources/dk/ColonAdapter.swift:4-60,70-120`。
- App：`Sources/DocketApp/CardViewController.swift:123-135`、`Sources/DocketApp/TaskRowView.swift:42-92`；tick：`scripts/launchd/docket-tick.sh:5-11,57-90`；用户级安装参数见 `scripts/install.sh`。
- 项目参考：`docs/v0.3c-MCP接入指南.md`、`docs/方向-v0.3-轻量与多Agent协同.md`。后续如最终发行包、tick 或提醒实现变化，先核对源码与实际构建，再更新本文件；本文件不替代运行验收。
