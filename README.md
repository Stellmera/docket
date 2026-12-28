# 西窗 Docket

**Agent 的可视化协同清单。** 贴在 Mac 桌面的一张轻量任务面板：谁在办、办到哪、卡在哪一眼看清；统一入口、统一署名、统一进度与验收。人一句话建任务，Agent 通过 CLI、MCP 或回廊投递、认领、回传，做完留一张可查的凭证。

- 官网：<https://docket.stellmera.com/>
- 仓库：<https://github.com/Stellmera/Docket>
- 当前版本：**v1.3.0**（见 [CHANGELOG.md](CHANGELOG.md)）
- 支持范围：任意可执行命令或支持 MCP 的桌面 Agent（已实测：豆包工作、Trae、千问办公、WorkBuddy、百度搭子 DuMate、小浣熊；Claude Code / Codex 已接通配置，其余陆续验证）
- 联系：需求定制 / 商务合作 custom@stellmera.com ｜ 反馈收集 stellmera@qq.com
- 许可：MIT · 零付费 · 无账号 · 无订阅 · 数据只在本机

> 中文名「西窗」取自李商隐「何当共剪西窗烛」——此刻留言、到点回话。技术标识 `Docket`（仓名、bundle id、命令行 `dk`、数据库名）。

---

## 它是什么

西窗由四件事组成最小闭环：**人记任务 → 系统排时间 → Agent 领活回传 → 结果留凭证**。

- **桌面卡片**：原生 Swift + AppKit，常驻桌面层，不遮挡其他窗口；玻璃态 / 浅色 / 深色三种外观、可拖拽缩放、位置与尺寸自动记忆。
- **到点提醒与到点必达**：App 运行期间（含登录自启、唤醒后下一轮刷新）对已到点且未提醒过的待办发本机系统通知；agent 任务到点未绑定原生定时即兜底，已绑定的给 120 秒宽限期，超时仍未认领则通知并在卡片标「⚠ 未唤醒」；原生定时用 `dk native-bind <id> --ref <定时id>` 回写，状态可知可见。
- **自然语言时间与循环任务**：卡片输入区和 `dk add` 用同一套解析，支持「明天下午 3 点」「每周一上午十点」「每月 3 号中午十二点」等；循环任务完结后自动生成下一期。
- **Agent 原生**：`dk` 命令行、MCP（stdio，17 个工具：task_create / task_list / task_due / task_next / task_claim / task_progress / task_complete / task_fail / task_defer / task_accept / task_reject / task_block / task_answer / task_update / task_batch / agent_register / agent_list）、回廊线程关联三种接入方式，读写同一份本机 SQLite 任务库。
- **等人回答与详情双层**：Agent 卡在需要人拍板时进入 `waiting_human`（`dk ask`），卡片置顶并通知，人 `dk answer` 后回到原状态；Agent 写入的说明在详情里只读展示，人可在下方写「我的补充」，仅存本机备忘、不传给 Agent。
- **验收关与回一句**：`dk accept --note` 验收通过、`dk reject --reason` 退回重办、`dk comment` / 卡片右键「回一句…」写补充记录；建单、绑定、唤醒、认领、进度、回答、回一句、提交、验收、退回、回池、完成/失败等事件统一落 `task_events`，在 `dk show`、卡片气泡与详情的只读时间线回显。
- **出站 webhook（只发通知）**：`webhooks.json` 配 URL/secret/事件开关；`task.completed` / `task.failed` / `task.waiting_human` 入 outbox 异步投递，3s 超时、失败重试 2 次退避，不阻塞任务操作；`webhook.log` 不记 secret 与正文。
- **Timeline 时间线（v1.3.0）**：任务详情面板只读显示完整时间线（建单/绑定/唤醒/认领/进度/等人回答/回一句/验收/退回/租约回池/完成/失败等），新事件产生即刷新；窄卡退化为最近一条单行摘要。
- **唤醒适配器（v1.0.2，默认关闭）**：仅在本地 `wake.json` 显式启用、模板 id 在白名单且经 `dk wake-approve` 确认（改动后失效）时，才对已注册 active assignee 的到期任务执行受控 argv 模板；prompt 不拼命令，只传 `{task_id}` 与本地指针文件；日志留痕不泄密。
- **人侧验收关（按任务开启）**：`dk add ... --review` 或 `dk review <id> --on` 后，Agent 提交停在 `pending_review`（不生成下期、不发完成 webhook）；人在右键卡片或 `dk accept` / `dk reject --reason` 决定通过或退回，事件全程留痕。
- **Claim 租约回池**：`dk claim` 默认 30 分钟租约（`--lease 30m` / `--lease off`）；`dk progress`、`dk answer`、`dk renew` 续租；到期未续租由 App 每 20 秒巡检或 `dk reclaim` 回收到 `due` 并写事件通知，避免任务卡死在失联认领者手里。
- **凭证完结**：Agent 完结必须提供真实存在的产出文件（`--proof`），否则只能失败转人工，不允许「空手完结」。
- **接入与可靠（v1.1）**：`dk doctor` 体检 + 修复建议；`dk connect --dry-run` 预览、`--revert` 回滚 MCP 配置（Claude Code / Cursor / Codex / WorkBuddy / 千问办公 / 小浣熊等）；`dk backup/restore`、`dk export/import`（导出不含人工备忘与密钥）；`dk wake-test` 干跑唤醒模板；`dk show` 标出 proof 文件是否存在。
- **协作与规模（v1.2）**：任务前置依赖与成环检测、标签/项目/归档、`dk search` 过滤、`dk batch` 批量操作、卡片搜索/项目分组、`dk digest` 日/周摘要、webhook 新增生命周期事件与飞书/钉钉推送预设、按客户端类型生成差异化接入提示词。
- **体验与智能（v1.3）**：`docket://add` 与状态栏「快速新建…」、一段话多条任务/标签/项目/依赖解析、任务模板（CLI + 卡片 `/模板id`）、等待回答超时提醒、通知进度节流聚合与免打扰时段、时间线筛选、状态栏角标。


## 安装（v1.3.0）

环境：macOS 13 及以上；Swift 工具链（Command Line Tools 即可，**无需完整 Xcode**）。路线为源码构建 + ad-hoc 签名，不需要付费 Apple Developer 账号，也不做公证。

```bash
git clone https://github.com/Stellmera/Docket.git
cd Docket

# 1. 先预览安装器打算做什么（不写盘）
./scripts/install.sh --dry-run

# 2. 确认后安装：release 构建 → ad-hoc 签名 → 安装 App → 建 dk 软链
./scripts/install.sh
```

- App 安装到 `~/Applications/西窗Docket.app`，命令软链 `~/.local/bin/dk`（以 `--dry-run` 输出为准）。
- 登录自启（`--with-launchagent`）与到期巡检（`--with-tick`）都是**可选显式开关，默认关闭**；`--with-tick` 只做只读巡检并写日志，不自动执行任务。
- 卸载：`./scripts/uninstall.sh`，默认保留任务数据库与日志。
- 从网络下载的预编译包可能被 Gatekeeper 拦截：确认来源可信后，按系统提示**针对该 App 单独放行**，不要全局关闭 Gatekeeper。

## 快速上手

打开卡片，在底部输入区说一句话即可建任务：

```text
明天下午 3 点 开会
每周一上午十点 周会
每月 3 号中午十二点 对账
```

点圆圈完结；右键任务行可设优先级（P0–P3）、顺延 30 分钟 / 1 小时 / 1 天或删除；`⌥⌘T` 临时把卡片浮到最前并聚焦输入框。

## 命令行 `dk`

`dk` 与 App 共用 `DocketCore`，是脚本、定时任务和外部 Agent 读写任务库的单一入口。

```bash
dk add "开会" --at "明天下午3点" --json          # 自然语言时间
dk add "周会" --at "每周一上午十点" --json        # 循环任务
dk add "巡检服务状态" --kind agent --assignee @写稿助手 \
       --at "2026-12-26 11:00" --prompt "检查并写报告"
dk list --json            # 未完成任务
dk due --json             # 已到期且仍 pending / due 的任务
dk claim <id> --agent @写稿助手
dk progress <id> --agent @写稿助手 --note "已核对三处" --pct 50
dk done <id> --agent @写稿助手 --proof /abs/path/result.md   # Agent 完结：必须带真实凭证
dk add "交付验收" --kind agent --assignee @写稿助手 --review  # 开启人侧验收关：提交后待验收
dk accept <id> --note "验收通过"          # 人验收通过 → done
dk reject <id> --reason "缺图，请补"      # 验收退回 → due 重做
dk review <id> --on|--off                 # 已有任务开关验收关
dk wake-templates                         # v1.0.2 唤醒模板：白名单/校验/批准状态
dk wake-approve <模板id>                  # 终端输入 yes 确认启用（模板改动后需重新确认）
dk wake-dispatch --json                   # 执行一轮唤醒模板（未配置/未启用则不动作）
dk done <id> --by manual  # 人工完结
dk fail <id> --agent @写稿助手 --reason "缺数据" --retry
dk priority <id> P1 && dk defer <id> 30m && dk assign <id> --to @写稿助手
dk native-bind <id> --ref <本机定时id> --agent @写稿助手   # 原生定时已建，回写绑定
dk wake --agent @写稿助手 --claim                         # 拉取到点任务并认领
dk wake-pending --json                                    # 到点未认领任务（兜底观察）
dk inbox --agent @写稿助手                                # 名下待办
dk ask <id> --agent @写稿助手 --question "A 还是 B？"      # 执行中卡在等人拍板 → waiting_human
dk accept <id> --note "看过了，没问题"                    # 验收通过 → done，备注写事件
dk reject <id> --reason "补一段再交"                      # 验收退回：done→pending / running→due
dk comment <id> --text "先记一句"                         # 卡片回一句（不改状态）
dk webhook-flush                                          # 手动处理 webhook 待投递队列（有配置时命令会自动拉起）
dk claim <id> --agent @写稿助手 --lease 30m                 # 认领并设租约（默认 30m；--lease off 关闭）
dk renew <id> --agent @写稿助手                            # 续租
dk reclaim                                                # 回收租约过期的 running 任务回 due
dk answer <id> --text "选 A"                              # 人回答 → 回到执行中，答复可由 Agent 拉取

# v1.1–v1.3 新增
dk doctor [--json]                                        # 体检：db/schema/版本/MCP/webhook/wake/Agent
dk connect --agent @自己 --auto --write --dry-run --json  # 预览 MCP 配置改动（不写盘）
dk connect --runtime claude-code --revert                # 回滚受控 MCP 配置
dk backup [--out <file>] [--keep 10]                      # 在线备份
dk restore <备份.db> --yes                                # 恢复并自动留恢复前安全备份
dk export [--markdown] [--out <file>]                     # 导出任务（不含 memo/密钥）
dk import <导出.json> --merge|--replace [--dry-run] [--yes]
dk wake-test <模板id>                                     # 干跑唤醒模板（不执行不建单）
dk depends <id> --on a,b [--clear]                        # 前置依赖与成环检测
dk tag <id> --set a,b | --add x | --remove y              # 标签
dk project <id> --set 官网 | --clear                      # 项目
dk archive <id> | dk archive --older-than 30              # 归档
dk batch defer --ids a,b --by 1d --yes                    # 批量操作（accept/reject/delete/assign/defer/archive)
dk list --tag 运营 --project 官网 --assignee @x --status pending --query 周报
dk digest --period day|week [--json|--markdown]           # 日/周摘要
dk add --text "明天10点 周会 #会议 project:官网；周会 完成后做 写纪要" --dry-run
dk template list|add|show|rm ...                          # 任务模板（add 支持 --from-task）
dk add "周报" --template weekly                           # 一键套模板
dk ask <id> --deadline "明天下午5点" --question "选 A 还是 B？"
dk waiting-overdue [--mark]                               # 回答超时列表/标记
dk playbook --runtime trae --agent @trae                  # 按客户端生成接入提示词
```

退出码：`0` 成功/幂等命中；`1` 用法/参数；`2` 任务不存在；`3` 状态/认领冲突；`4` proof 校验失败；`5` 数据库忙；`6` 环境/依赖错误。完整契约见 [docs/外部Agent接入指南-v0.4.md](docs/外部Agent接入指南-v0.4.md)。

## MCP（stdio，17 个工具）

`dk mcp` 以标准输入输出提供 MCP 服务，不监听端口、无 token、无服务端。先自检：

```bash
dk mcp --self-check
```

客户端配置示例（`command` 填 `realpath ~/.local/bin/dk` 的输出）：

```json
{
  "mcpServers": {
    "docket": {
      "command": "/Users/你的用户名/.local/bin/dk",
      "args": ["mcp"],
      "env": {
        "DOCKET_DB": "/Users/你的用户名/Library/Application Support/Docket/tasks.db",
        "DOCKET_COLON": "off"
      }
    }
  }
}
```

工具：`task_create`、`task_list`、`task_due`、`task_next`、`task_claim`、`task_progress`、`task_complete`、`task_fail`、`task_defer`、`task_accept`、`task_reject`、`task_block`、`task_answer`、`agent_register`、`agent_list`。

`task_accept` 可带 `note`、`task_reject` 必带 `reason`，均写入 `task_events` 并用 `dk show <id>` 回显。

## 与回廊 Colonnade 的关系

两者**独立可用**。回廊是人和多个 Agent 的房间协作工具；西窗是人 ↔ Agent 的桌面任务窗口。需要留痕时，用 `--external-ref "colon:docket:<thread>"` 把西窗任务关联到回廊线程：成功的 `claim / progress / done / fail` 会尽力回写线程，回写失败不回滚本地状态。不装回廊也可以只用 CLI 或 MCP。

## 数据与安全

- 任务库：`~/Library/Application Support/Docket/tasks.db`（SQLite，WAL 模式）；可用 `DOCKET_DB` 覆盖路径（测试 / 多实例）。
- 默认时间 `DOCKET_DEFAULT_TIME` 可覆盖（缺省 `09:00`）；解析统一用本机时区。
- 纯本地运行：无账号、无云同步、无遥测；西窗本身不上传任务数据。
- 升级或卸载前请自行备份任务库与凭证文件；卸载默认不删数据与日志。

## 已知限制

- ad-hoc 签名不等于 Apple Developer ID 认证或公证；下载包首次打开可能需要按单个 App 放行。
- 登录自启与 tick 默认关闭；到点系统通知依赖 App 正在运行且已允许通知，未授权时降级为卡片颜色/相对时间 + `dk due --json` 呈现；App 未运行期间的到期任务，下次启动时只补发 24 小时内到期的。
- 登录自启的 LaunchAgent label 为 `com.pengjuan.docket.app`；v0.4 及以前旧版写错的 `com.pengjuan.docket).app` 会在首次启动时自动迁移并清理。
- tick 脚本自 v0.5.0 起按 `dk due --json` 判空，不再匹配中文文案。
- 暂不支持农历、节假日/工作日、每月第 N 个周几、季度/年度规则；跨时区暂不支持。
- App 输入区按空白 / 中文标点拆分时间与标题；时间与标题连写不自动剪掉时间词（避免误删标题）。

## 文档导航

完整索引见 [docs/README.md](docs/README.md)，常用的几篇：

- [外部Agent接入指南 v0.4](docs/外部Agent接入指南-v0.4.md)：时间写法、`natural` 输出、警告与错误码、循环实例规则
- [自然语言时间解析规则与用例](docs/自然语言时间解析规则与用例.md)
- [Agent 接入与提醒触发说明](docs/Agent接入与提醒触发说明.md)
- [品牌与 Logo 规范](docs/brand.md)、[官网视觉规范与走查](docs/官网视觉规范与走查.md)
- [v0.4 自然语言时间解析验收](docs/QA-v0.4自然语言时间解析验收.md)、[西窗官网验收](docs/QA-西窗官网验收.md)

## 目录结构

```text
Docket/
├── Package.swift            # SwiftPM：DocketCore / DocketApp / dk
├── Sources/
│   ├── DocketCore/          # 共享数据层（TaskStore、NaturalTimeParser）
│   ├── dk/                  # 命令行：dk 子命令、MCP server、回廊适配
│   └── DocketApp/           # 桌面卡片 App（纯 AppKit）
├── scripts/                 # bundle / install / uninstall、随包 docket-tick.sh、回归夹具
├── assets/brand/            # Logo 套件（SVG / PNG / App 图标）
├── site/                    # 官网静态站（index / 404 / llms.txt / sitemap / robots）
├── docs/                    # 文档（索引见 docs/README.md）
├── CHANGELOG.md
└── LICENSE
```

## 许可证

[MIT](LICENSE) © 2026 银海星遥 Stellmera