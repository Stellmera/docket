# 更新日志

本文件记录西窗 Docket 的对外版本变化。日期为北京时间。

## [1.4.0] - 2026-12-30

### 桌面交互与视觉打磨
- **个人录入与解析**：修正复合句标题被截断（如「下午处理蜡梅谷淘宝店铺登录问题，找田超」不再只剩末段）；新增裸「X号」跨月解析（「4号下午」落到最近的未来合法日期，不再误落次日），并排除「4号线/3号楼/2单元/502室」等编号干扰。个人录入任务支持改标题：双击标题直接编辑，右键菜单首项「编辑标题…」。
- **任务详情编辑浮层**：日期改为自绘月历（无系统蓝色选中块、格子与留白放大、网格对齐、弹层与字段左对齐不越界）；时间改为时钟表盘 + 下方数字时分下拉，表盘与数字双向同步；浮层跟随主窗口移动与缩放；切到其他 App 时自动收起，只读悬停预览在鼠标移出主卡后自动隐藏（含不依赖鼠标退出事件的兜底轮询）。
- **玻璃主题对齐**：编辑浮层与主卡统一玻璃配方（`.hudWindow` + 30% 墨青罩层 + 16% 高光描边 + 连续圆角）；玻璃下输入框、下拉框、文本区/备注区单独用更深一档的字段底色与描边分层，保证透壁纸时的可读性，不靠加重整块面板。
- **主列表**：右侧滚动条改为移入淡入、移出隐藏；overlay 滚动条不再占布局宽度，列表左右各补 8pt 留白。
- **版本**：统一 1.4.0（build 140，CLI/MCP 版本号同步）。

## [1.3.0] - 2026-12-28

### 2.0 之前的实现合集（v1.1–v1.3）
- **v1.1 接入与可靠**：新增 `dk doctor`、`dk self-check` 增强、`dk connect --dry-run/--revert` 与 Claude Code / Cursor / Codex / WorkBuddy / 千问办公 / 小浣熊 MCP 配置支持；新增 `dk backup/restore`、`dk export/import`（导出排除人工 `memo`、webhook secret 与唤醒批准）、`dk wake-test` 干跑、`dk show` 凭证存在性提示。
- **v1.2 协作与规模**：任务前置依赖（含间接成环检测、claim 阻塞）、标签/项目/归档、`dk search` 包含已完成与归档、`dk batch` 批量操作（需 `--yes` 或 `--dry-run`）、卡片搜索/项目分组、`dk digest` 摘要、webhook 生命周期事件与 `preset=feishu/dingtalk` 推送预设、客户端差异化提示词库与设置页下拉。
- **v1.3 体验与智能**：`docket://add` 扩展（tags/project/review/自然语言时间）、状态栏「快速新建…」与角标、一段话多条任务/标签/项目/依赖解析、任务模板（CLI + 卡片 `/模板id`）、`dk ask --deadline` 与等待超时提醒、通知进度 60 秒聚合与免打扰时段开关、时间线筛选。
- **数据**：schema v4（自动迁移新增 depends_on/tags/project/archived_at/waiting_deadline_at/waiting_reminded_at）；版本号统一 1.3.0（build 130）。
- **验证**：临时库完整跑通依赖/成环、标签项目归档、批量、备份恢复、导出导入、批量自然语言、等待超时、模板、connect 干跑与回滚、MCP 17 工具自检；App 全量编译通过，视觉与交互待真机复核。

## [1.0.3] - 2026-12-28

### Timeline 时间线面板（只读、轻量）
- 生命周期事件补全：`created`（建单）、`native_bind` / `native_unbind`（绑定/解绑原生定时）、`wake`（到点兜底唤醒或唤醒模板启动）、`claim`（认领）、`progress`（进度，含百分比与说明）、`done`（完成；Agent 直完带凭证文件名、人工完成 actor=human）、`failed`（失败原因，含待重试）、`retry`（重新排队重试）、`reopen`（重新打开）；连同既有 ask / answer / comment / submit / accept / reject / lease_expired 全部落 `task_events`。
- 详情面板（右键「查看任务详情…」）：新增「时间线（只读）」滚动区，按事件发生顺序显示 `MM-dd HH:mm 类型 · actor` 与正文；最多展示最近 100 条；打开即加载、卡片每次刷新（含 20 秒定时刷新与新事件写入）自动重载，不丢历史；不做搜索。
- 卡片摘要：宽档保留既有事件气泡（comment / accept / reject / ask / answer / lease_expired / submit），不把建单/认领/进度等生命周期事件挤进气泡；窄卡详情退化为最近一条时间线单行摘要（最多 18 字，带类型 emoji），不再整行隐藏。
- 数据兼容：不改表结构（继续复用 `task_events`）；旧任务无新事件时显示「暂无事件」；`dk show` JSON 的 `events` 与文本最近 10 条同步可见这些事件。
- 验收（临时库）：全流程 `created → native_bind → native_unbind → claim → progress → ask → answer → comment → submit → reject → claim → submit → accept` 按序落库；`failed → retry`、`lease_expired`、直接完成 `created → claim → done`、人工完成 `created → done` 均验证；App 端编译、启动与详情面板刷新接线完成（弹窗视觉未做自动化点击）。

## [1.0.2] - 2026-12-28

### 唤醒适配器（受控本地模板，默认关闭）
- 配置文件 `~/Library/Application Support/Docket/wake.json`（可用 `DOCKET_WAKE_CONFIG` 覆盖）：`{"enabled": false, "allowed_template_ids": ["id"], "templates": [{"id":"id","agent":"@x","argv":["/abs/bin","{task_id}","{prompt_file}"],"timeout_seconds":15}]}`；读入自动收紧 600。不配置或 `enabled` 非 true 时完全不动作，不开启任何自动拉起。
- 双重门禁：模板 id 必须在 `allowed_template_ids` 白名单，且经 `dk wake-approve <id>` 在终端输入 `yes` 确认；批准记录绑定模板指纹（id/agent/timeout/argv 的 SHA-256），模板任何改动后批准自动失效，需重新确认。
- 安全约束：`argv` 以数组直接 exec，不走 shell；`argv[0]` 必须为绝对路径且不可含占位符；仅允许 `{task_id}` / `{prompt_file}` 两个占位符，prompt 不拼入命令，只写本地指针文件 `wake-prompts/<task_id>.md`（600）并通过参数与环境变量传入。
- 执行范围：仅 `kind=agent`、`pending/due` 且已到期的任务；仅对已注册且 `status=active` 的 assignee；原生定时已绑定的任务跳过；同一到期周期只尝试一次（`wake_mode=wake_cmd`、`last_wake_at`），写 `wake` 事件；`dk wake-templates` 查看状态，`dk wake-dispatch [--json]` 执行一轮，App 每 20 秒刷新时调用（无配置时为空操作）。
- 执行与日志：默认超时 15 秒（可设 1–300 秒），超时先 terminate 后强杀；日志 `wake.log`（600）JSON 行只记时间、task_id、agent、模板 id、状态（launched/ok/failed/timeout/error）、退出码、耗时毫秒、错误摘要；不记 argv、prompt、指针路径与子进程输出。

## [1.0.1] - 2026-12-28

### 人侧验收关（按任务开启）
- 任务新增 `review_required`（SQLite 自动迁移，默认 0，不改变现有行为）与状态 `pending_review`；`dk add ... --review` 或在已有任务上 `dk review <id> --on|--off` 开启/关闭。
- 开启验收关后，Agent `dk done --agent @x --proof ...`（含 MCP `task_complete`）提交后停在 `pending_review` 并写 `submit` 事件：不生成下期循环、不发 `task.completed` webhook；提交时清空租约。
- 人验收：`dk accept <id> [--note]`（或 MCP `task_accept`）→ `done` 并写 `accept` 事件，此时才生成循环下期并发 `task.completed`；`dk reject <id> --reason`（或 MCP `task_reject`）→ 回到 `due`、清空认领与提交标记、原因写入 `progress_note` 并写 `reject` 事件，可重新认领修改再提交。
- 桌面卡片：待验收任务紧随「等人回答」之后置顶，图标为警示色对勾环，时间行「待验收 · @x 已提交」，详情行提示「右键可验收或退回」并显示凭证文件名；右键菜单新增「验收通过」「退回重做…」（退回需填原因）；提交时发本机通知「西窗 · 待验收」（每次提交一次）。
- 事件气泡新增 `submit`（「📝 提交：…」）；`pending_review` 不进入 `dk due` / `dk wake` / inbox；`dk show` 文本显示验收关状态；progress / renew 对待验收任务返回冲突（退出码 3）。

## [1.0.0] - 2026-12-28

### Claim 租约回池
- 任务新增 `lease_expires_at` / `lease_seconds`（SQLite 自动迁移）：`dk claim` 默认写入 30 分钟租约，`--lease 30m/1h/30s` 可改，`--lease off` 关闭单次租约（老 running 任务无租约不回池）。
- 续租：`dk progress` 报进度自动续租；新增 `dk renew <id> --agent @x [--lease 30m]`；`dk answer` 恢复到 running 时自动续租；`heartbeat_at` 同步刷新。
- 回池：新增 `dk reclaim [--json]`，App 每 20 秒刷新时自动调用：租约过期的 running 任务原子回 `due`、清空认领、写 `lease_expired` 事件（卡片气泡「♻️ 回池：…」）并发本机通知「西窗 · 租约回池」；`retry_count` 不增加。
- 完成/失败/重试/重开/人工完结均清理租约；`dk show` 文本与 JSON 输出 `lease_expires_at` / `lease_seconds`；MCP instructions 补充租约与续租指引。

## [0.9.3] - 2026-12-27

### 出站 webhook（只发通知，不执行任务）
- 本地配置 `~/Library/Application Support/Docket/webhooks.json`（可用 `DOCKET_WEBHOOKS` 覆盖）：支持 `{"webhooks":[...]}` 或顶层数组，字段 `url` / `secret`（可选 HMAC-SHA256 签名）/ `events`（省略=全部）/ `enabled`；读取时自动收紧文件权限为 600。
- 三类事件：`task.completed`（agent 或人工完结、`dk accept`）、`task.failed`（`dk fail` 终态）、`task.waiting_human`（`dk ask`）；事件发生时只写入本机 `webhook_outbox`，不发起网络请求。
- 异步投递：`dk` 在有配置时拉起独立子进程 `dk webhook-flush`，App 每 5 秒后台队列处理；单次 POST 超时 3 秒，失败按 5s / 20s 退避重试 2 次（共 3 次），仍失败记 `last_error` 不再调度；不阻塞任务命令（实测命令耗时约 0.04s）。
- 请求头：`X-Docket-Event`、`X-Docket-Delivery`，配置 secret 时附 `X-Docket-Signature: sha256=<hex>`；`webhook.log` 仅记录时间/事件/task_id/outbox/attempt/主机/状态码或错误，不记 secret、不记完整请求正文；payload 不含 `memo`。

## [0.9.2] - 2026-12-27

### 验收关与卡片回一句
- 新增 `task_events` 最小事件表（SQLite 自动迁移，不改 tasks 列）：记录 ask / answer / accept / reject / comment 五类事件（task_id、kind、actor、text、created_at）。
- CLI 新增 `dk accept <id> [--note "..."]`（验收通过 → done，备注写 accept 事件）、`dk reject <id> --reason "..."`（验收退回：done/skipped → pending，running → due 重试，其它状态冲突退出码 3，原因写 reject 事件）、`dk comment <id> --text "..."`（卡片/人回一句，写 comment 事件，不改任务状态）。
- `dk show` JSON 新增 `events` 数组，文本输出回显最近 10 条事件；`dk ask` / `dk answer` 自动写入 ask / answer 事件。
- MCP `task_accept`（支持 `note`）改走 `dk accept`，`task_reject`（`reason`）改走 `dk reject`，备注与退回原因落事件并可在 `dk show` 回显。
- 桌面卡片：显示最近一条事件气泡（accept / reject / ask / answer / comment；窄卡隐藏）；右键新增「回一句…」，弹窗输入一句话写入 `task_events(comment, human)`，只作补充记录，不改状态、不发给 Agent。

## [0.9.1] - 2026-12-27

### 等人回答 waiting_human
- 新状态 `waiting_human`：Agent 执行中卡在需要人拍板，`dk ask <id> --agent @x --question "..."` 进入等人回答，记录 `waiting_from`、`waiting_by`、`waiting_at`、`waiting_question`；`dk answer <id> --text "..."` 人答复后恢复到原状态（默认 running），答复落 `waiting_answer` 供 Agent 拉取。
- MCP 新增 `task_block`（等人回答）与 `task_answer`（人工回答），工具总数 13 → 15；`task_list` / `dk show` / `dk inbox` 均带 waiting 字段，`dk inbox` 现包含 running / waiting_human 未完成任务。
- 卡片：等人回答任务置顶、问号环 + 警示色、文案「等人回答 · @x 等你拍板」与问题摘要；系统通知「西窗 · 等人回答」，每次提问一次；到点兜底/拉取跳过 waiting_human，不重复打扰。

### 任务详情双层（Agent 写入只读 + 人工备忘）
- Agent / 外部命令写入的任务（source != human）：详情面板上方只读展示 Agent 说明（`prompt` 优先，其次 `note`），不再可改；下方新增「我的补充」仅本机 `memo` 列，鼠标移出自动保存。
- 人工补充明确标注「仅本机备忘，不会传给 Agent」；`memo` 不进入 `taskJSON` / MCP / `dk show` / `dk list` / `dk inbox` / `native_sync_prompt`，仅 App 详情与悬浮预览可见。
- 人手建单（source=human）的详细描述保持原可编辑行为；Agent 写单悬浮预览同时显示 Agent 说明与本机补充。

## [0.9.0] - 2026-12-27

### 到点必达最小闭环

### 新增
- 任务字段：`native_bound` / `native_ref` / `native_bound_by` / `native_bound_at` / `wake_mode` / `wake_attempts` / `last_wake_at`（SQLite 自动迁移；`dk list/show/add --json` 输出 `needs_native_sync` / `needs_wake`）。
- CLI：`dk native-bind` / `dk native-unbind` / `dk wake-mode` / `dk wake --agent @x [--claim]` / `dk wake-pending` / `dk inbox --agent @x`。
- App 本机兜底：agent 任务到点未绑定即兜底唤醒；已绑定原生定时给 120 秒宽限期，超时仍未认领再兜底；每任务一次，系统通知「到点未认领 ⚠」+ 卡片「⚠ 未唤醒」/「原生定时：已绑定」。
- `native_sync_prompt` 按 kind 拆分两套：agent 执行契约（含 `dk native-bind` 指引）与 remind 人到点提醒，不再混用。
- 已由 @trae 独立实测通过（`docs/测试回执-v0.9-到点必达.md`）；App 真机兜底、宽限期与旧库迁移由 @doubao 真机验证（`docs/实现记录-v0.9-到点必达最小闭环.md`）。

## [0.8.2] - 2026-12-27

### 新增
- `dk connect --list [--json]`：只读列出已入驻 Agent 与本机探测到的桌面客户端（runtime / 证据路径 / 建议署名 / 是否已接入）。
- `dk connect --all [--auto] [--write] [--json]`：对探测到的客户端批量幂等接入（复用已有同 runtime 署名；默认不写长期记忆）。
- MCP 新增 5 个工具：`task_next`（拉下一条最该做的待办）、`agent_register`、`agent_list`、`task_accept`（验收通过）、`task_reject`（退回重做）；MCP 工具总数 8 → 13。
- CLI 新增 `dk reopen <id>`：重新打开已完成任务回 pending。
- 设置中心「关于」版本号同步显示 v0.8.2。
- 任务字段升级：`dk add` / MCP `task_create` 新增 `--links`（输入链接列表）、`--attachments`（附件绝对路径列表）、`--acceptance`（验收口径）；SQLite 自动迁移三列；`--json` 输出 `input_links` / `attachments` / `acceptance`；任务卡优先显示「验收：…」行。
- `docket://add?title=…&kind=agent&assignee=@x&at=…&priority=P2&acceptance=…&links=…&attachments=…&prompt=…&note=…`：外部链接直接建单；非法参数弹窗提示。
- `dk mcp-http [--port 47321]`：本机 127.0.0.1 loopback HTTP MCP 网关（手动前台启动），`POST /mcp` 复用 13 工具 JSON-RPC，`GET /health`；校验 Host/Origin，仅回环可访问。

## [0.5.0] - 2026-12-26

### 新增
- **到点提醒（本机系统通知）**：App 运行期间（含登录自启、睡眠唤醒后定时器恢复的下一轮，约每 20 秒）对 `pending` / `due` 且已到点、未提醒过的任务发本机通知（banner + 提示音）；前台同样呈现。首次启动需在系统通知里允许「西窗Docket」，未授权时静默降级为卡片状态高亮。
- 去重与窗口：同一任务同一到期时间只提醒一次（`taskId|到期时间戳`）；顺延 / 改期 / 循环下一期按新时间再提醒；只补发 24 小时内到期的任务。规则沉淀在 `DocketCore.ReminderPlanner`（自检 `scripts/reminder-check.swift`，17 项断言）。
### 修复
- **登录自启 LaunchAgent label 拼写错误**：v0.1–v0.4 把 label 拼成 `com.pengjuan.docket).app`（bundle id 后多一个右括号）。v0.5.0 统一为 `com.pengjuan.docket.app`（口径在 `DocketCore.LoginAgentLabel`）；启动时若发现旧 label 的 plist / 已加载服务，会自动按新 label 写 plist 并 bootstrap 接管，再 bootout 并删除旧 plist，保留原本「已开启自启」状态。`scripts/uninstall.sh` 同步清理旧 label。
- **升级时旧 `dk` 软链迁移**：`scripts/install.sh` 遇到 `~/.local/bin/dk` 仍指向旧 `西窗.app` / `西窗Docket.app` 内的 `dk` 时，自动把软链指向新版；指向其它位置的软链或普通文件仍拒绝覆盖。
### 变更
- 发布口径统一：`CFBundleDisplayName` / `CFBundleName` = 西窗Docket，`CFBundleShortVersionString` = 0.5.0、`CFBundleVersion` = 5；`scripts/bundle.sh` / `install.sh` / `uninstall.sh` 的 App 名统一为 `西窗Docket.app`（旧 `~/Applications/西窗.app` 不自动删除）。
- `scripts/launchd/docket-tick.sh`：改用 `dk due --json` 判空（空列表 `"tasks":[]`），不再匹配中文「暂无到期任务」文案；日志与锁逻辑不变。
- 官网 / llms / README 同步 v0.5.0 与到点提醒口径。

## [0.4.0] - 2026-12-25

首发公开版本（仓库首推）。在 v0.3 桌面卡片、CLI、MCP 与零付费安装的基础上，加入自然语言时间解析与循环任务。

### 新增

- **自然语言时间解析**：App 快速输入区与 `dk add --at/--due` 使用同一套解析（`Sources/DocketCore/NaturalTimeParser.swift`）。支持今天 / 明天 / 后天、下周 X / 周 X、X 月 X 日、N 天后、半小时后、上午 / 下午 / 晚上时段与 12 / 24 小时制；旧 ISO 写法（`2026-12-28 10:00`）照旧兼容。
- **解析错误与警告不静默**：`time_in_past` / `unsupported` / `invalid_time` / `no_time` 四种错误返回真实错误码（退出码 1）；只说时间没说日期当天已过会顺延到次日并给出提示；App 在输入区下方行内提示并保留原文。
- **循环任务**：每天、每 N 天、每周 X、每月 X 号（含每月多日期），支持「共 N 次」「到某天」与完成后模式。完结当前实例后自动生成下一期，`parent_id` 指向链根、`occurrence_key=到期日本地日期` 防重复生成；短月（如 2 月 31 日）按跳过处理并给出提示。
- **`natural` 输出块**：`dk add --json` 新增 `natural`（`due_local`、`due_at`、`recurrence`、`recurrence_mode`、`warnings`、`rolled`、`occurrence_key`）；任务新增 `recurrence` / `recurrence_mode` / `parent_id` / `occurrence_key` 字段。

### 变更

- `dk add` 的 `--at` 先按旧格式解析，不命中再走自然语言；解析失败按真实错误码退出，不静默写错。
- 默认时间可用 `DOCKET_DEFAULT_TIME` 覆盖（缺省 `09:00`）；解析统一用本机时区。

### 已知限制

- 自然语言暂不支持农历、节假日/工作日、每月第 N 个周几、季度/年度规则。
- App 输入区按空白 / 中文标点拆分时间片段；时间与标题无分隔连写（如「明天下午3点开会」）时标题会保留整句，不自动剪掉时间词。
- ad-hoc 签名不等于 Apple Developer ID 认证或公证；下载包首次打开可能触发 Gatekeeper，需按单个 App 放行，不建议全局关闭保护。
- 登录自启（`--with-launchagent`）与到期巡检（`--with-tick`）默认关闭，均需显式开启；`--with-tick` 只做只读到期检查并落日志，不自动执行任务。
- 系统通知仅在 App 运行且用户已授权时弹出；App 未运行时只有卡片状态与 `dk due --json`（`dk due` 只负责发现，不是通知）。
- 纯本地运行，无账号、云同步或多端；任务库与日志留在用户目录，升级与卸载不自动备份，也不默认删除。

### 验证与证据

- 78 例解析回归（`scripts/nl-cases.json` + `scripts/nl-check.swift`）：77/78 通过、无实现 bug、独立验收通过（#67「下月31号」为基准敏感等价分支）；记录见 `docs/QA-v0.4自然语言时间解析验收.md`。
- 实现说明与边界：`docs/v0.4-自然语言时间实现.md`。

## [0.3.0] - 2026-12-25

首个公开版本之前的自用闭环：桌面任务卡、`dk` CLI、MCP 与零付费安装工装。

### 新增

- 本地任务卡：快速添加、认领、进度与凭证完结；已完成区展示最近 10 条与「查看全部」临时视图，终态统一含 done 与 skipped。
- 命令行 `dk`：稳定幂等键、退出码 0–6、`--agent` 身份参数（兼容 `--by`）；`claim` 为唯一认领入口，无自动心跳回收。
- 标准输入/输出 MCP（stdio）：8 个工具，无监听端口、无 token，按客户端配置接入。
- 历史与状态：已完成按完成时间倒序，重开清空完成时间、认领人与凭证路径；心跳超过 15 分钟仅提示「失联」，不自动重派。
- 零付费开源安装工装：`scripts/install.sh` / `scripts/uninstall.sh` 与随包 `dk`、`docket-tick.sh`；ad-hoc 签名，不依赖 Apple Developer 账号，不自动清除 `com.apple.quarantine`。
- 用户级 LaunchAgent 支持：登录自启与到期巡检均为可选显式开关，默认关闭；App 菜单与安装脚本共用 label 与 plist 路径，并含单实例保护与 `--autostart` 静默语义。

## 证据与文档索引

- v0.4 解析回归与独立验收：`docs/QA-v0.4自然语言时间解析验收.md`
- 官网验收与本地自测：`docs/QA-西窗官网验收.md`、`docs/QA-西窗官网-本地预览-20261225.md`
- 公开仓库收录的文档清单：`docs/README.md`