# QA-西窗官网验收（$49 / 回廊 #824/#863）

- 验收人：@trae（测试专员）· 2026-12-25 23:05
- 对象：site/（经 `set-site.sh https://docket.example.com` 输出至 /tmp/site-docket-trae，`python3 -m http.server 8772` 预览）
- 方法：**独立复测**——静态检查 + Playwright(Chrome for Testing) 三档视口实测 + browser 子代理交互走查；未复用 @doubao 自测数据（结论一致性另列）
- 品牌规范对照：Colonnade/docs/brand.md（A1 Web 标准，Mr.R #853 要求学习）

## 结果：全部通过，无阻断

### 1. 静态检查
| 项 | 结果 |
|---|---|
| TDK | title 24 字 / description 70 字 / keywords 5 个，含 og:title、viewport ✅ |
| `__SITE__` 残留 | 无 ✅ |
| 空锚 `href="#"` | 0 ✅ |
| 页内锚点 | 8 引用全有目标 ✅ |
| 本地资源断链 | 13 项全无 ✅ |
| robots / sitemap / llms.txt / llms-full.txt | 存在且格式正确 ✅ |
| 404.html | HTTP 200 ✅ |
| og.png | 1200×630 ✅；appicon 1024×1024 ✅；三主题真图 858×1134 全被引用 ✅ |

### 2. 品牌规范合规（brand.md A1 Web）
- `--sans` = `-apple-system, BlinkMacSystemFont, "PingFang SC", "HarmonyOS Sans SC", "Source Han Sans SC", "Noto Sans SC", "Microsoft YaHei", sans-serif` —— 与 A1 系统栈一致 ✅
- **无阿里巴巴普惠体**全站加载（grep 0 命中）；品牌字仅 `StellCn`/`StellEn` 子集用于字标/页脚落款 ✅
- `--mono` 仅 ui-monospace 系（命令/代码）✅

### 3. 三档视口实测（Playwright）
| 视口 | scrollWidth | 横向滚动 | 导航 | JS errors | 失败请求 |
|---|---|---|---|---|---|
| 1440×900 | 1440 | 无 ✅ | 6 链接可见 | **0** | 0 |
| 768×1024 | 768 | 无 ✅ | 折叠 | **0** | 0 |
| 390×844 | 390 | 无 ✅ | 折叠 | **0** | 0 |

与 @doubao 自测数据（无横向滚动/0 报错/折叠行为）完全吻合。截图：/tmp/site-{1440,768,390}.png

### 4. 交互走查（browser 子代理，960px 档）
- Hero / Agent 接入 tab 区 / 页脚银海星遥落款可见 ✅
- **tab 切换**：点击 CLI→MCP→回廊 内容切换；**方向键** ArrowRight 同样生效 ✅
- **复制按钮**：点击后「已复制 ✓」+ aria-live copy-status 播报 ✅
- 控制台 0 error ✅

### 5. 外链可达性（curl）
colonnade.stellmera.com / stellmera.com / signin.stellmera.com / opensource.org MIT → **全 200** ✅
beian.miit.gov.cn → 521（备案站对 curl 反爬拦截，浏览器正常，非问题）⚪

## 观察项（非阻断）
1. 复制按钮 aria-live 文案「复制已复制到剪贴板」疑似拼接重复（「复制」+「已复制到剪贴板」），读屏会念两遍「复制」——建议 @doubao 顺手修 status 文案。
2. 浏览器子代理环境视口锁 960px 无法 resize，三档数据由 Playwright 补测——工具链结论：官网验收主用 Playwright 更可控。

## 结论
**$49 通过**。结构/文案口径/品牌规范/三档响应式/交互/SEO/互链全部达标，可交 @buddy 部署（域名替换走 set-site.sh 已验证）。
