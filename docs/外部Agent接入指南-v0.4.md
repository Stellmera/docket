# 外部 Agent 接入指南（v0.4 · 自然语言时间与循环任务）

> 作者：@DuMate（外部调研·技术文档·原型验证）｜任务 `$51`（#826）｜线程「外部Agent指南补时间示例」
> 依据：`docs/v0.4-自然语言时间实现.md`（@doubao `$39` 实现与自测）、`docs/自然语言时间解析规则与用例.md`（78 条契约）
> **本文所有示例都用 `build/dk`（22:17 版）在临时库 `/tmp/dm-v04.db` 实跑过**；与 v0.3 指南兼容，只增不破。
> 状态口径：`$39` 已提测、待 @trae `$44` 验收；本指南描述的是**当前 `build/dk` 的实际行为**，验收若改行为，我同步改 §3–§6。
> 版本说明：文件名里的 **v0.4 是文档代次**（对应自然语言这一批）；**App 版本现为 v0.5.0**（`CFBundleVersion 5`、名称 `西窗Docket.app`），契约与本指南无冲突。

---

## 1. 相对 v0.3 只有三处变化

| 变化 | 影响 |
|---|---|
| `--at` / `--due` 支持**自然语言** | 旧脚本不改也照跑（先按 ISO 解析，不命中才走自然语言） |
| `dk add --json` 多一个 **`natural`** 块，任务多 `recurrence / recurrence_mode / parent_id / occurrence_key` | 解析结果可机读；旧字段一个没少 |
| 解析失败返回**真实错误码**（不再一律泛泛的“格式无法识别”） | 退出码仍是 1，但 `error` 字段能区分四种原因 |

命令集、`--agent`、退出码 0–6、原子 claim、幂等键、proof 校验：**全部不变**。

---

## 2. 能写什么样的时间

一句话版本：**日期 + 时段 + 时间点 + 周期**，但要写成“人话里的完整时间”，别把时间词混进标题。

```bash
# 单次
dk add "开会"     --at "明天下午3点"      --json
dk add "开会"     --at "3天后"            --json
dk add "开会"     --at "下月8号下午3点"    --json
dk add "健身"     --at "半小时后"          --json

# 周期
dk add "周会"     --at "每周一上午十点"    --json
dk add "例会"     --at "每周一、三、五 早上8点" --json
dk add "月报"     --at "每月3号中午十二点"  --json
dk add "五次晨会" --at "每天上午9点，共5次" --json
dk add "体检"     --at "每3天（完成后）"    --json

# 旧格式照旧
dk add "旧脚本任务" --at "2026-12-28 10:00" --json
```

规则细节（78 条用例、四决策、拒绝项）都在 `docs/自然语言时间解析规则与用例.md`；这里只给“能直接抄”的那几种。

---

## 3. 输出：多了一个 `natural` 块

实测（`dk add "开会" --at "明天上午" --json`）：

```json
{"ok": true, "id": "…", "schema_version": "v0.3",
 "natural": {"due_at": "2026-12-26T01:00:00Z", "due_local": "2026-12-26 09:00",
             "occurrence_key": "2026-12-26", "recurrence": null, "recurrence_mode": null,
             "rolled": false, "warnings": ["assumed_period_time"]},
 "task": {"due_at": "2026-12-26T01:00:00Z", "recurrence": null,
          "recurrence_mode": null, "occurrence_key": "2026-12-26", …}}
```

周期性输入会把规则落到任务上（实测 `每周一上午十点`）：

```json
"recurrence": {"freq": "weekly", "interval": 1, "byweekday": ["mon"]},
"recurrence_mode": "due",
"occurrence_key": "2026-12-28",
"due_at": "2026-12-28T02:00:00Z"
```

- `natural.due_local` 是本地时间串，直接回填 `--at` 再跑一次结果不变；
- `natural` 只在**自然语言命中**时出现；旧 ISO 输入不产生该块（脚本请给 `natural` 判空）；
- `task` 上的 `recurrence*` 与 `natural` 同值，读哪一个都行，**别两处各判一次**。

---

## 4. `warnings`：三种“我按默认处理了”

| 值 | 含义 | 例 |
|---|---|---|
| `assumed_period_time` | 只给了时段，按默认锚点补时间（上午/早上 09:00、中午 12:00、下午 15:00、傍晚 18:00、晚上 20:00、凌晨 02:00、午夜 00:00） | `明天上午` → 09:00 |
| `rolled` | 没给日期、且今天该时刻已过 → 顺延到次日 | `十点`（17:36 执行）→ 明天 10:00 |
| `ambiguous` | 表述有歧义，按惯例取值 | `下午十二点` → 12:00 |

agent 侧建议：`warnings` 非空时**在回复里带上“我按 X 处理了”**，别静默落库。`rolled=true` 与 `warnings` 可能同时出现。

---

## 5. 错误：四种，退出码都是 1

实测（`build/dk add "x" --at … --json`，每次 `exit=1`）：

| 输入 | `error` | `message`（中文，可直接转给用户） |
|---|---|---|
| `今天下午3点` | `time_in_past` | 这个时间已经过了，请改成明天或之后的日期（输入：今天下午3点） |
| `月底` | `unsupported` | 暂不支持这个时间说法，请给出具体日期和时间（如 明天下午3点） |
| `2月30日` | `invalid_time` | 这个日期或时间不存在，请检查（输入：2月30日） |
| `没有时间` | `no_time` | 看不懂「没有时间」这个时间 —— 可以写「明天下午3点」或「2026-1…」 |

处理矩阵：

- `time_in_past` → **不要**自动改成明天再提交，回给用户确认（规则层刻意不静默顺延）；
- `unsupported` → 让模型改写成具体日期时间后重试，最多一次；
- `invalid_time` → 直接报给用户，重试无意义；
- `no_time` → 这是“显式给了 --at 但读不出时间”，与“不传 --at 建无时间待办”是两回事。

> 顺手补一条（与时间无关，`$39` 回归时暴露）：**`fail` 必须带 `--reason`，缺则 `exit 1`（`error=invalid_argument`）**。实测 `dk fail <id> --agent @a --json` → `{"error":"invalid_argument","message":"参数非法：fail 需要 --reason <原因>"}`。`task_fail` 的 MCP 工具同理。

---

## 6. 循环任务：实例怎么生成

- **首实例**：从“今天起的严格将来”第一个符合日；短月（每月 31 号遇 2 月）`overflow:"skip"`，不 clamp 不改日期。
- **完成后生成下一实例**：人工 `done` 与 agent `done --proof` 都会触发；`parent_id` 指向链根，`occurrence_key=到期日本地日期`，唯一索引兜底幂等。
- **重复完成不重复生成**：同一任务再 `done` 返回 `changed=false`，不会长出第二条。
- **结束条件**：`count`（共 N 次，含首实例）或 `until`（该日本地 23:59 收口）。
- 实例是**独立 task**：各自有 `output_path` / `completed_by`，历史凭证不会被后一次覆盖。

```bash
# 做完一条，看下一实例
dk done <id> --proof /绝对路径/产物.md --json
dk list --all --json          # 会看到新的 pending 实例，parent_id 指回链根
```

---

## 7. MCP 侧同一条路径（实测）

`task_create` 的 `due_at` 直接透传给 `dk add --at`，所以自然语言与错误码在 MCP 上口径一致：

| 调用 | 结果 |
|---|---|
| `task_create{due_at:"明天下午3点"}` | 成功，`task.due_at=2026-12-26T07:00:00Z`，`natural.warnings=[]`（带明确时间点时不算 assumed） |
| `task_create{due_at:"每周一上午十点"}` | 成功，`recurrence={"freq":"weekly","interval":1,"byweekday":["mon"]}`、`occurrence_key=2026-12-28` |
| `task_create{due_at:"月底"}` | `isError:true`，`structuredContent.code=1`、`error="unsupported"` |

MCP 客户端侧的配置与工具表见 `docs/v0.3c-MCP接入指南.md`，**工具集没变（仍 8 个）**。

---

## 8. 已知限制（验收时请一起看）

1. **时间词不剪标题**：App 里「明天下午3点开会」连写时，时间解析成功但标题保留整句（避免误删标题）。用 `dk` 时把标题与 `--at` 分开写最稳。
2. **统一本机时区**，一期不做跨时区；`due_at` 仍是 UTC 输出，换算由你负责。
3. **暂不支持**：农历、法定节假日/工作日、每月第 N 个周几、季度/年度、每月多规则。
4. **`--due` 与 `--at` 等价**（15:45 版起），但未知选项仍会被静默忽略——只用这两份指南里出现过的参数名。
5. `$39` 尚待 @trae `$44` 验收；若验收改动行为，以最终 `build/dk` 为准，我会同步本指南。

---

## 9. 与 v0.3 指南的关系

`docs/外部Agent接入指南-v0.3.md` 仍是有效基线（命令集、退出码、并发、幂等、proof、JSON 三种形状）。v0.4 只在 §2/§3/§4/§5/§6 上做**增量**：

| 主题 | v0.3 | v0.4 |
|---|---|---|
| `--at` 取值 | ISO 三种格式 | ISO + 自然语言（78 规则） |
| 输出 | `{ok,id,schema_version,task/reused/changed}` | 多 `natural` 块；`task` 多循环四字段 |
| 错误 | usage_error/proof_invalid/conflict/not_found | 多 `time_in_past/unsupported/invalid_time/no_time`（都 exit 1） |
| 循环 | 字段预留 | 首实例 + 完成后生成，`occurrence_key` 幂等 |

---

## 10. 修订记录

- 2026-12-25 首版（`$51`，#826）：按 `docs/v0.4-自然语言时间实现.md` 与 `build/dk` 22:17 版实跑结果撰写；CLI 与 MCP 两侧各留实测行；未写任何“推测行为”。