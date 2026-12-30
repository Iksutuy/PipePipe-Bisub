# 双语字幕任务中心：校对可靠性、通知栏与跨视频任务 实现计划

> **面向 AI 代理的工作者：** 必需子技能：使用 `subagent-driven-development`（推荐）或 `executing-plans` 逐任务实现此计划；步骤使用 `- [ ]` 复选框跟踪进度。当前状态：**仅计划，已过独立 review，等待用户审阅；未改产品代码、未发布**。
>
> **前置依赖：** 上一版已发布实现见 [2026-12-29-bisub-proofread-display-modes.md](2026-12-29-bisub-proofread-display-modes.md)；本计划在该实现之上做增量修复与功能重做，不推翻已发布的 `bypipe-5`。

**目标：** 解决真机反馈的「全文校对进度约 20% 后失败、只提示失败无原因」，并把翻译/校对重做成可跨视频排队/并行、通知栏可见进度与结果、按钮可见进度与「已/未校对」状态的任务中心。

**架构：** 保留现有翻译批次/校对窗口算法和原子提交语义；新增 Android-free 的失败模型与任务队列，证明文解析增加容错+修复提示+超时/截断/解析失败二分重试与按完成顺序的行进度；`BisubManager` 用任务队列替代零散 `IN_FLIGHT` 调度并统一进度/失败/已校对状态；`BisubTaskService` 前台服务 + `BisubTaskNotifications` 承载通知栏；详情页按钮/控制器消费统一状态与失败原因。

**技术栈：** Android（targetSdk 36 / minSdk 24）、Java 25、Kotlin（仅播放器已有代码不动）、OkHttp、AndroidX `NotificationCompat` / `ServiceCompat`、现有 `ExecutorService`；不新增第三方依赖，不新增 Activity，不改 `patches-extractor/`。

**规格：** 本计划 §1–§4 是本次实现的规格；上一版计划 §4.4–§4.7 的译注/校对/显示模式约束继续有效，本计划只覆盖其中被显式修改的部分。

## 全局约束

- 只允许改动 `org.schabi.newpipe.bisub`、详情页/通知/设置相关文件、两套 `strings.xml`、`bisub_settings.xml`、`settings_keys.xml`、`AndroidManifest.xml`、两份 `fragment_video_detail.xml`、测试与文档；不新增 Activity；不写 `caption_user_set_key`（A9 既有例外保留）。
- 校对仍是 LLM-only、自动校对仍默认关闭；译文缓存/`.reviewed` 的原子提交顺序保持 `.vtt → .meta → .reviewed → .done`；**任何校对失败绝不删除/改写旧译文与旧 `.reviewed`**。
- 不改变 `CACHE_VERSION`，不改变缓存键；`.reviewed` 保持空文件语义（存在=完整校对），本计划不引入部分校对的 `.reviewed` 状态。
- 新增可见文案全部默认英文 + `values-zh-rCN`；新增 `settings_keys.xml` key/arrays；`formatted="false"` 用于含非位置 `%` 的文案；所有 `getString` 参数个数与资源匹配。
- 纯逻辑（失败模型、任务队列、按钮状态、解析器、进度百分比/超时公式）必须 Android-free，可在 JVM 单测中加载；不得让测试触碰 `BisubManager` 的 `Handler/Looper` 静态初始化。
- 所有用户可见状态必须能在 `onDestroy`/旋转/切换视频后通过 `attach` 重放恢复；旧 attach 的排队回调必须被 generation 丢弃。
- 未获用户另行发布授权前不合并 `main`、不发布 `bypipe-6`；本计划只做到功能分支 + CI 验证产物。

## 审查重点（Review Focus）

1. **真实 LLM 校对鲁棒性**：长视频（约 300–600 行、5–10 窗）下，模型返回带 prose/代码围栏、别名键、`i` 为数字字符串、`src` 空白/引号/破折号规范化、含空/原样 `r` 的响应时，必须能安全解析或走修复/二分；不能让整轮在 20% 无声回滚。若仍失败，必须给出窗号+原因，且原译文/旧 `.reviewed` 完好。
2. **进度真实性与通知栏**：后台/锁屏时进度/结果通知持续更新；进度按「已完成成功行数」推进，不能因某个慢/失败窗口按提交顺序阻塞；失败通知/Toast 不得显示 100% 成功语义；通知权限拒绝、Android 13–16 FGS 限制下任务仍能完成且不崩溃。
3. **跨视频并发/串行**：并行模式两个视频各自进度/结果通知；串行模式 B 显示「排队中」并在 A 结束后自动开始；同一视频的翻译/校对永不并发；排队/校对中删除缓存或重译必须被拒绝且不破坏文件。
4. **按钮状态与已校对**：`双语/译文` 在未校对/已校对时清晰可辨；翻译中/校对中/排队中均带明确文字与百分比；attach/旋转不误触发完成副作用、不弹重放 Toast；校对失败保留失败前的已校对状态（已校对的仍是已校对，未校对的仍未校对）。
5. **失败可诊断且不泄密**：超时、429/5xx、400 配置拒绝、截断、空响应、解析失败、`src` 不匹配、缓存 IO 在 Toast/通知/调试日志中可区分；调试日志有窗号、尝试次数、HTTP 码与脱敏后的响应片段，但不含 API key/prompt 全文/Authorization。

---

## 1. 背景、证据与根因

### 1.1 真机反馈（2026-12-30）

- 设备截图：视频《Understanding Harmonic Drives》（24:24），详情页「双语」按钮显示为「译文」（只显示译文模式）；点击校对后进度走到约 20%，最终 Toast「全文校对失败，已保留当前译文。」，无失败位置/原因；连续尝试两次均失败。
- 用户要求：①核对/重做校对流程，找出为什么失败；②译文与校对在通知栏显示进度与结果；③不同视频的字幕可以并行或串行翻译/校对，结果进通知栏；④Toast 给出失败原因，不能只报失败；⑤按钮里显示进度和是否已校对。

### 1.2 已确认的代码层流程缺陷（非猜测）

| # | 问题 | 现有代码证据（bypipe-5 / 81 patches） | 直接后果 |
|---|---|---|---|
| 1 | 单个窗口最终失败 → 整轮校对失败并丢弃全部成功窗口 | `BisubManager.runProofread`：任一 `result.success=false` 即 `complete=false`；`proofreadTarget` 只有 `outcome.complete` 才提交；无「只重试失败窗口」 | 5 窗中 1 窗坏 → 其余成功白跑；用户看到部分进度后整轮回滚 |
| 2 | 严格解析器「一项不合规就整窗失败」，且第二次尝试只是重复同一请求 | `SubtitleTranslator.parseProofreadChanges`：`src.trim()` 精确匹配、缺 `src`/`i` 非整数/空 `r`/围栏后文本/prose/别名全部抛 `JSONException`；`ReviewJob` 第二次尝试用同一 prompt；不区分解析/网络失败 | 模型省略 `src`、改写空白/引号、带一句解释、返回空 `r`、或把 `i` 写成字符串 → 该窗必失败；两次后整轮失败 |
| 3 | 校对并发/超时/失败重试与真实负载不匹配 | 校对窗口并发 = `target.cfg.concurrency`（默认 12，与翻译共用）；60 行窗口读超时 `max(60, 60×2)=120s`；`ReviewJob` 对普通 `IOException`/超时只重试一次，不拆窗；`TranslationConfigException` 直接 abort 全部窗口 | 长视频多窗同时请求 → 429/5xx/超时/输出截断概率高；一个窗口超时拖到 120s×2，用户长时间停在部分进度后失败 |
| 4 | 进度按提交顺序阻塞推进，且以窗口数为粒度 | `runProofread` 用 `futures.get(index).get()` 顺序消费；`notifyProofreadProgress(done, futures.size())` 按窗口计数。窗口 0 慢/失败时，后面已完成窗口不推进进度 | 进度可长时间停在 20%；随后整轮失败；用户误以为只跑了 20% 就崩 |
| 5 | 失败不可诊断、不持久化 | 校对 worker 只 `BisubLog.e(...)` 进内存环形日志，不调用 `persistLastFailure`；controller 固定 `bisub_toast_proofread_failed`；`BisubFailure` 不存在，无窗号/尝试/HTTP 码/解析原因/响应片段 | 用户和开发者都无法知道失败原因；两次失败无法定位 |
| 6 | 无任务中心/通知；按钮缺状态 | `IN_FLIGHT`/`REVIEW_IN_FLIGHT` + `WORKER` 2 线程 + 每任务自建 pool；无 Service/Notification；`ButtonListener` 无排队/失败原因；`bisub_button_*` 无已校对/未校对；进度只显示裸百分比 | 切换视频/后台后看不到全局进度；多视频不能显式排队/并行；按钮无法区分「已校对/未校对」 |

### 1.3 根因判断与待确认点

- **无法仅凭截图锁定唯一触发点**：`bypipe-5` 没有持久化校对失败细节；20% 与「整轮失败」可由 #2（解析失败）+ #1（整轮回滚）造成，也可由 #3（超时/限流/截断）+ #4（进度阻塞）造成，或二者叠加。
- **本计划不依赖猜测单点**：先让每次失败可诊断（Task 2/3），同时逐项修复 #1–#6；Task 6 的发布门禁要求用触发失败的真实视频/真实 LLM 复测成功，否则按新日志回到 Task 2 修复，不盲目发版。
- **用户可提供的旧证据**：设置 → 双语字幕 → 调试日志；若旧失败仍在本次进程内，`BisubLog.snapshot()` 可能保留 `Proofread:` 记录；若进程已重启则已丢失。新实现会在失败时持久化 `bisub/logs/last-failure.txt` 并在通知/Toast 给出原因。
- **执行前证据收集（不阻塞）**：Task 1 开始前先请用户导出一次调试日志（若仍保留）；若有，优先用它确认旧失败属于解析/超时/限流/配置哪类并记录到执行记录；若无，按本计划修复+新诊断日志推进，最终以 Task 6「失败视频真实 LLM 复测成功且失败注入能报出原因」闭环。

### 1.4 目标与非目标

**目标**

1. 校对在真实 LLM 下显著更可靠：容错解析 + 修复提示 + 超时/截断/解析失败二分 + 失败窗口单独重试 + 更低并发/更长超时；仍保持原子提交与旧缓存回退。
2. 失败原因可读：Toast 短原因、通知完整原因、调试日志/`last-failure.txt` 详细证据；按窗号/阶段/HTTP 码/解析原因分类。
3. 通知栏任务中心：翻译/校对进行中、排队中、成功/失败结果，进度条与文本，失败原因；Android 13+ 权限引导；前台服务保证切后台/锁屏继续。
4. 跨视频任务：不同视频可并行（1/2/3 个任务）或串行（1 个），同视频/同缓存键任务严格串行；排队可见、自动接力；结果通知保留。
5. 按钮：翻译中/校对中/排队中显示明确文字+百分比；完成态显示 `已校对/未校对`；失败保留可重试；attach/旋转/切视频状态正确。

**非目标（本计划不做）**

- 不做运行中**翻译/自动校对**的取消；不做通知栏「开始校对」快捷动作；不做进程被杀后的任务恢复/持久队列（前台服务降低被杀概率，但系统强杀/重启后任务不续跑，用户可重试）。排队任务与运行中**手动校对**可取消（通知动作 + 按钮点击确认；见 §2.1/§2.2）。
- 不做部分窗口成功就提交的「部分校对」状态；不改变 `.reviewed` 空文件语义；不引入全局术语表或跨窗首次出现保证。
- 不重写翻译批次算法/提示词/Provider；不改播放器选轨与显示模式渲染（除非按钮文案/控制器接线所需）；不改 `patches-extractor/`。
- 不新增独立任务历史页面；不做通知分组的手动清理策略/通知历史。

---

## 2. 用户场景与 UX 规格

### 2.1 详情页按钮状态、文案与进度

按钮是 5 个等宽操作位之一（`detail_control_width=80dp` + `layout_weight=1`，面板左右 padding 6dp；360dp 屏实际每格约 **69.6dp**，320dp 屏约 **61.6dp**；高 55dp，图标 24dp + 上下 padding 6dp + 12sp 文本仅余约 4dp，**不能做两行**）。两份布局（`layout/fragment_video_detail.xml`、`layout-large-land/fragment_video_detail.xml`）统一使用 AppCompat 属性（minSdk 24，不能用仅 API 26+ 的 `android:autoSize*`）：`app:autoSizeTextType="uniform"`、`app:autoSizeMinTextSize="9sp"`、`app:autoSizeMaxTextSize="12sp"`、`android:maxLines="1"`、`android:ellipsize="end"`；文案按 320dp + 130% 字体缩放验证不裁剪（见 §4.2 smoke 14）。

| 状态 | 中文按钮 | 英文按钮 | 可点击 | 说明 |
|---|---|---|---|---|
| HIDDEN | 隐藏 | 隐藏 | 否 | 不可用/无字幕/配置不完整 |
| IDLE（双语或只显示译文） | `翻译` | `Translate` | 是 | **动作文案**，与完成态区分；无译文；点击选服务；显示模式由菜单/设置决定 |
| QUEUED（翻译） | `翻译排队…` | `Trans. wait` | 是（点击取消确认） | 串行/同视频等待；通知写明视频标题与阻塞任务；点击弹取消排队确认 |
| QUEUED（校对） | `校对排队…` | `Proof wait` | 是（点击取消确认） | 同上 |
| TRANSLATING（无进度） | `翻译中…` | `Trans. …` | 否 | 刚开始/重连未拿到进度 |
| TRANSLATING（有进度） | `翻译 30%` | `Trans. 30%` | 否 | 行进度 `translated/total` |
| PROOFREADING（手动，无进度/有进度） | `校对中…` / `校对 20%` | `Proof…` / `Proof 20%` | 是（点击取消确认） | 仅手动校对可取消；点击弹取消校对确认；进度为已成功校对行/总行，重试不回退 |
| PROOFREADING（自动，无进度/有进度） | `校对中…` / `校对 20%` | `Proof…` / `Proof 20%` | 否 | 自动校对属于翻译任务，不可取消；按钮禁用 |
| PROOFREADING（失败窗口重试中） | `校对重试…` | `Retrying…` | 否 | `fallbackRetry=true`；不显示旧百分比卡住；点通知取消仍可协作取消 |
| DONE_BILINGUAL（未校对） | `双语·未校` | `Bilingual` | 是 | 点击四项菜单；菜单/通知/描述明确未校对 |
| DONE_BILINGUAL（已校对） | `双语·已校` | `Bilingual ✓` | 是 | ✓ 仅表示**已校对**；contentDescription/菜单/通知写全 |
| DONE_TRANSLATION_ONLY（未校对） | `译文·未校` | `Trans.` | 是 | 同上；短标签保证 320dp+130% 不裁剪，contentDescription/菜单/通知写全 Translation |
| DONE_TRANSLATION_ONLY（已校对） | `译文·已校` | `Trans. ✓` | 是 | 同上；✓ 仅表示已校对 |
| FAILED | `重试` | `Retry` | 是 | 上次翻译失败；点击重新选服务；原因见 Toast/通知/菜单失败项 |

- **IDLE 与 DONE 必须可区分**：IDLE 用动作词 `翻译/Translate`，DONE 用模式词 `双语/Bilingual`、`译文/Trans.`；已校对才带 `✓`（未校对不带），`contentDescription` 明确写 `已校对/未校对`（`Proofread/Not proofread`），菜单/通知/日志也写明。中文用 `已校/未校`（5 字内，320dp 屏 130% 仍可容纳）；英文在 autoSize 9sp + 130% 字体（≈11.7sp 等效）下必须 ≤61.6dp：`Bilingual ✓`≈56dp、`Trans. ✓`≈44dp、`Trans. wait`≈59dp、`Proof wait`≈55dp、`Proof 20%`≈55dp、`Trans. 30%`≈59dp、`Retrying…`≈52dp；不使用 `Translation ✓`/`Trans. queued`/`Proof queued`（都会超宽）。
- **菜单当前项标记改为 `• %1$s`**（`bisub_option_current_format` 从 `✓ %1$s` 改为 `• %1$s`），避免与「已校对 ✓」语义冲突；上一版计划中「当前模式前缀 ✓」按本计划修改，测试/文档同步。
- 进度语义：翻译 `done/total` 为行（沿用现有批次进度上报；本计划不重写翻译批次的合并/落盘顺序，只把按钮文案明确为 `翻译 xx%` 并把进度接入通知）；校对 `done/total` 为**已成功校对的行**（不是窗口数/段数）。百分比统一 `percent(done,total)`，`total<=0` 返回 0，夹在 0–100。通知/按钮不显示「窗」这类开发术语；段数只进调试日志。
- 按钮只在 `attach`、`onQueued`、状态/进度/重试/终态回调时重绘；进度回调不得在主线程读/解析整份 VTT（沿用 `hasTranslation`/`reviewed` 缓存字段或任务快照）。
- 自动校对期间：翻译完成但校对中，按钮显示 `校对 xx%`（覆盖 DONE）；自动校对成功 → `已校`；自动校对失败 → `未校` + auto-failed Toast/通知，翻译仍成功。
- Toast 只在 `alive && uiVisible`（Fragment `isResumed()`，由构造器注入 `BooleanSupplier`）时弹出；应用在后台时只发通知，避免在其他应用上弹 Toast。attach/旋转重放不弹 Toast。

### 2.2 通知栏

- **渠道**（由 `BisubTaskNotifications.ensureChannels(context)` 懒创建，不改 `App.initNotificationChannels`）：
  - `bisub_tasks_progress`，`IMPORTANCE_LOW`，名称「字幕任务进度」/“Subtitle task progress”，无声音；进行中/排队中/摘要通知。
  - `bisub_tasks_result`，`IMPORTANCE_DEFAULT`，名称「字幕任务结果」/“Subtitle task results”，完成/失败结果通知。
- **分组**：`group = bisub_tasks`；摘要通知固定 `SUMMARY_ID = 0x4200`，**放在 progress/LOW 渠道**，`setOnlyAlertOnce(true)`、`setGroupSummary(true)`；子通知与摘要都使用 **`GROUP_ALERT_CHILDREN`**（摘要渠道为 LOW 且自身不响铃，避免 `GROUP_ALERT_SUMMARY` 让结果也静音）；`InboxStyle` 最多 5 条（活跃/排队/最近结果）；有 active/queued 时 `setOngoing(true)`，全部结束/取消后重建为 `setOngoing(false)`、`setAutoCancel(true)`（或所有子通知被清除时取消摘要）；子通知 `setGroup("bisub_tasks")`；**成功结果 `setSilent(true)`**（只展示不响铃），**失败结果默认提醒一次**；两个失败几乎同时完成最多响两次属可接受（成功不响）。
- **进行中通知**（每任务一条；通知 ID 由 `BisubTaskNotifications` 维护持久化映射 `taskId → int`（`bisub_notification_ids` JSON/SharedPreferences，从 `0x4201` 递增、循环复用前检查冲突），避免 hashCode 冲突；同任务排队→运行→结果复用同一 ID；任务终态后从 **active** ID 集合 `bisub_active_notification_ids` 移除，但映射保留给结果通知，直到通知被清除/进程清理）：
  - 翻译：标题 `翻译中 · <标题>`；文本 `12/40 行 · 30%`；进度条 `(12, 40, false)`；`setOngoing(true)`、`setOnlyAlertOnce(true)`、`setCategory(CATEGORY_PROGRESS)`。
  - 校对：标题 `校对中 · <标题>`；文本 `60/300 行 · 20%`（不显示窗/段数；段数进日志）；进度条 `(60, 300, false)`；重试中文本 `正在重试 1 个段…（60/300 行 · 20%）`；重试不改变进度条值。
  - 排队：标题 `排队中 · 翻译 · <标题>` / `排队中 · 校对 · <标题>`；文本 `等待「<阻塞视频标题>」完成 · 第 <n> 位`（阻塞标题未知时 `等待前一个字幕任务完成`；位置由队列快照计算）；**不显示不确定进度条**（避免看起来在运行）；`setOngoing(true)`。
  - 自动校对阶段：同一翻译任务通知标题切 `校对中 · <标题>`，文本显示校对进度；**不新建任务/不新增通知**。
  - 进度更新节流：同一通知进度文本变化 ≥1% 或 ≥500ms 才 notify；状态切换（排队→运行→校对→重试→结果）立即更新；节流/摘要更新在 `BisubTaskNotifications` 内同步，避免多 worker 并发 notify 乱序。
  - 标题/原因截断：视频标题 ≤60 字符（超出 `…`）；用户可见原因 ≤120 字符；raw 只进日志。
- **结果通知**（复用任务 ID；成功 `setOngoing(false)`、`setAutoCancel(true)`、`setSilent(true)`；**失败 `setAutoCancel(false)`、不静音**保留到用户点击/清除；均移除进度条、`BigTextStyle` 显示完整原因）：
  - 翻译成功未校对（LLM）：`翻译完成 · <标题>` / `未校对 · 可进入详情手动全文校对`；传统/免费引擎：`翻译完成 · <标题>` / `未校对（当前服务不支持全文校对）`。
  - 翻译成功已校对（自动校对成功）：`翻译完成 · <标题>` / `已校对`；**不单独发校对完成通知**。
  - 翻译成功但自动校对失败：`翻译完成 · 自动校对失败 · <标题>` / `自动校对失败：<原因>；已保留译文，未校对`；触发一次 auto-failed Toast（带原因，仅前台可见）；**不单独发校对失败通知**。
  - 翻译失败：`翻译失败 · <标题>` / `<原因 + 下一步>`；点击打开详情重试。
  - 手动校对成功：`校对完成 · <标题>` / `已校对 · 修改 N 行`（0 行：`已校对 · 无改动`）。
  - 手动校对失败：`校对失败 · <标题>` / `<原因 + 下一步>` / 副文本 `本次已完成的段不会保存；当前译文<仍未校对/仍为已校对>；详情见调试日志`；点击打开详情。
  - 校对已取消：`已取消 · <标题>` / `未保存本次校对；当前译文<仍未校对/仍为已校对>`；`setAutoCancel(true)`。
- **点击**：打开该视频详情页。显式 `Intent(Intent.ACTION_VIEW, Uri.parse(videoUrl)).setClass(context, RouterActivity.class)` + `PendingIntent.getActivity(..., FLAG_UPDATE_CURRENT | FLAG_IMMUTABLE)`；`videoUrl` 为空回退启动 `MainActivity`；同一 taskId 复用 requestCode。
- **取消入口**：通知 `addAction`（`PendingIntent.getBroadcast` → `BisubTaskActionReceiver`，`exported=false`）+ 详情页按钮点击确认（通知权限被拒绝时仍可取消）：
  - `BisubManager.canCancelTask(info)`：返回 queued 任务或运行中**手动校对**为 true；翻译/自动校对运行中 false；controller 将 QUEUED 与手动 PROOFREADING 按钮设为可点击，点击弹 `取消排队中的<翻译/校对>任务？` / `取消本次校对？已完成的段不会保存；当前译文保留。` 确认框，确认后调 `manager.cancelTask(taskId)`；自动校对/翻译运行中按钮仍禁用。
  - 排队中任务：`取消` → 从队列移除、取消该通知/摘要、若当前详情页为该视频则按钮回到 `翻译` 或 `DONE`；不写盘。
  - 运行中的**手动校对**：`取消` → 通知文本 `正在取消…`，协作式取消（ReviewJob 在尝试/窗口间检查，`runProofread` 停止合并/提交，`pool.shutdownNow`；在途窗口最多等到本次超时）；结果 `已取消`；旧译文/旧 `.reviewed` 不动；不产生部分提交。
  - 运行中的翻译/自动校对**不提供取消**（翻译批次无协作取消；在队列中可取消；非目标中说明）；避免 UI 出现「点了没反应」。
- **生命周期**：摘要随任务状态刷新；子通知被点/被清除通过 `deleteIntent`（同一 Receiver）通知 manager 更新摘要/移除；摘要无子通知时取消；新进程启动/服务首次启动时根据 `SharedPreferences` 中记录的 active 通知 ID 清理上次被杀进程遗留的 `校对中/排队中` 通知（`bisub_active_notification_ids`）；结果通知保留。
- **权限**：Android 13+ 首次启动翻译/校对/重译前由 `VideoDetailFragment` 的 `ActivityResultLauncher<String>` 请求 `POST_NOTIFICATIONS`；通过 `NotificationPermissionGate` 注入 controller：
  - 已授权/低于 Android 13：直接执行动作。
  - 未授权且未询问：请求权限，回调后**无论允许/拒绝都执行原动作**；拒绝时前台 Toast 一次 `通知权限未开启，任务仍会运行，可在对应视频详情页查看状态`；记录 `bisub_notification_permission_asked`，本进程/后续不再反复弹；系统设置关闭通知时也走此路径；通知发送用 `NotificationManagerCompat.areNotificationsEnabled` 检查，关闭时跳过 notify 不抛异常。
  - 权限被永久拒绝：不阻塞任务；设置页「字幕任务并发」summary 下方可提示到系统设置开启通知（可选，不改设置 UI 结构）。
- **前台服务**：`BisubTaskService`（`android:exported="false"`、`android:foregroundServiceType="dataSync"`；manifest 已有 `FOREGROUND_SERVICE`/`FOREGROUND_SERVICE_DATA_SYNC`/`POST_NOTIFICATIONS`）：
  - 摘要放 `bisub_tasks_progress`（LOW）渠道，`setOnlyAlertOnce(true)`、`GROUP_ALERT_CHILDREN`；有 active/queued 时 `setOngoing(true)`，全部结束/取消后重建为 `setOngoing(false)` + `setAutoCancel(true)`（无子通知时取消），`deleteIntent` 经 `BisubTaskActionReceiver` 刷新摘要；失败结果 `setAutoCancel(false)`、成功结果 `setAutoCancel(true)` + `setSilent(true)`；子通知清除/点击后摘要刷新；`bisub_active_notification_ids`（SharedPreferences string set）**只记录 QUEUED/RUNNING 通知 ID**，终态移除；manager 初始化/服务首次启动时只取消该集合中上次进程遗留的 ID（结果通知不在内，不误清）；`bisub_notification_ids` 保留 taskId→ID 映射。
  - 仅当从「无 active/queued 任务」转为有任务（或服务未运行）时调用 `ContextCompat.startForegroundService`，**不要**在排队任务接力/自动校对阶段再次 start（避免应用在后台时触发 Android 12+ 后台启动 FGS 限制）；服务运行期间由 manager 直接更新通知。`onStartCommand` 立即 `startForeground(SUMMARY_ID, buildSummary())`；之后 manager 每次状态变化用同 ID 更新摘要/子通知；队列与活跃任务清空后 `stopForeground(STOP_FOREGROUND_DETACH)` + `stopSelf()`，结果通知与摘要保留；service 用静态 `volatile boolean running` 标记（`onCreate=true`/`onDestroy=false`）供 ensureStarted 判重。
  - **降级保护**：`startForegroundService`/`startForeground` 可能因系统限制/权限/厂商策略抛异常；service 与 manager 的启动调用必须 catch `Exception` 并 `BisubLog.w`，任务继续在当前进程运行；通知发送失败也 catch，不能让任务因通知失败而失败。Android 14+ 用 `ServiceCompat.startForeground(..., FOREGROUND_SERVICE_TYPE_DATA_SYNC)`；dataSync 单次 6 小时上限远高于任务 10–20 分钟预算。
- **多视频**：每任务独立通知（独立 taskId/ID/标题）；摘要按状态排序（校对中→翻译中→排队→最近结果）；并行时同时显示多条进度；串行时只有一条运行中，其余 `排队中` 并自动接力；同一视频的翻译/自动校对占同一任务槽，不额外占位（设置 summary 明示）。

### 2.3 失败提示与诊断

- **两层文案**：用户层只讲「发生了什么 + 下一步」，不暴露 `finish_reason=length`/`missing t`/`HTTP 429` 等开发术语；开发详情放通知 BigText 的第二行（可选简短技术码）与调试日志/`last-failure.txt`。用户层用「段」而非「窗」。
- **短原因 + 下一步**（`BisubFailureFormatter.formatShort(Context, BisubFailure)`，Toast/通知标题下正文/菜单失败项共用；英文/中文最终值示例见下）：
  - `TIMEOUT`：`请求超时，可稍后重试` / `Request timed out; retry later`
  - `RATE_LIMITED`：`服务繁忙/限流，请稍后重试` / `Service busy or rate-limited; retry later`
  - `SERVER_ERROR`：`翻译服务暂时不可用，请稍后重试` / `Translation service unavailable; retry later`
  - `CONFIG_REJECTED`：`翻译服务拒绝了请求，请检查 API Key/模型/额度` / `Service rejected the request; check API key, model and quota`
  - `TRUNCATED`：`模型回复被截断，可重试` / `Model reply was truncated; retry`
  - `EMPTY_RESPONSE`：`模型返回空内容，可重试` / `Model returned an empty reply; retry`
  - `PARSE_ERROR`：`模型回复格式无法识别，可重试` / `Model reply format not recognized; retry`
  - `SRC_MISMATCH`：`模型回传的原文不匹配，可重试` / `Model echoed the wrong source; retry`
  - `CACHE_IO`：`保存字幕文件失败，请检查存储空间` / `Could not save the subtitle file; check storage`
  - `NETWORK_ERROR`：`网络异常，请检查网络后重试` / `Network error; check connection and retry`
  - `CANCELLED`：`已取消，未保存本次结果` / `Cancelled; nothing was saved`
  - `UNKNOWN`：`校对失败，可重试` / `Proofread failed; retry`（翻译则为 `翻译失败，可重试` / `Translation failed; retry`）
- **Toast（仅前台可见 `isResumed()` 且 live observed；不用于 attach 重放）**：Android 12+ Toast 仅约 2 行，文案必须短，原因+保留状态在前：
  - 校对失败：`全文校对失败：<短原因>；<已保留当前译文（未校/已校）>`；CONFIG 直接 `请检查翻译服务配置`。
  - 翻译失败：`翻译失败：<短原因>`。
  - 自动校对失败：`自动校对失败：<短原因>；已保留译文，未校`。
  - 取消：`已取消，未保存`（校对/排队任务；不当作失败）。
  - 若 Toast 仍可能被系统截断，完整原因在**通知 BigText**与**菜单失败项**，不让用户只靠 Toast。
- **持久失败入口**（背景/通知被清/权限拒绝也能看到原因）：
  - 任务记录保留最近失败（`RESULT_LIMIT`）；详情页四项菜单追加（仅当该视频存在最近失败）：
    * 非点击摘要项 `上次校对失败：<短原因>` / `上次翻译失败：<短原因>`（`Last proofread failed: ...`）；
    * 可点击项 `查看调试日志` → 打开 `BisubLogDialog`（从 `BisubSettingsFragment` 抽取的可复用只读日志对话框，含复制/清空/关闭）；设置页调试日志复用同一对话框。
  - 失败结果通知 `setAutoCancel(false)`；点击仍打开视频详情；通知正文含短原因与下一步，副文本提示调试日志。
- **详细证据**：
  - `BisubLog` 记录：taskId、cacheKey 短哈希、视频标题、阶段、窗号/总窗、行范围、尝试、HTTP 码、异常类/消息、**响应片段（最多 1200 字符，换行替换为 `\n` 转义）**；不记录 API key、Authorization、完整 prompt、请求 body 全文。
  - 失败时调用 `BisubLog.persistLastFailure(appContext)` 写 `filesDir/bisub/logs/last-failure.txt`（现有机制）；设置页/菜单日志对话框可查看/复制/清空；`bisub_debug_log_summary` 更新为「翻译与全文校对失败详情」。
- **attach/旋转/切视频重放**：只有 live 且前台可见的 listener 弹 Toast；attach 重放失败状态用 `onFinished(false, null)`（只恢复 `重试` 状态，不弹 Toast、不刷新播放器），或按缓存恢复 DONE；成功 attach 重放沿用 A9 边界。

### 2.4 跨视频任务策略

- 新增设置：设置 → 双语字幕 → 「字幕任务并发」`ListPreference`：
  - `1` = `串行（一次一个任务）` / “Serial (one task at a time)”——**默认 1**：每个任务内部仍按 profile 的 `concurrency` 发批次/窗口请求；并行会成倍增加请求压力，先默认串行避免重新触发 429/超时。
  - `2` = `并行（最多 2 个任务）` / “Parallel (up to 2 tasks)”
  - `3` = `并行（最多 3 个任务）` / “Parallel (up to 3 tasks)”
  - summary：仅影响不同视频/不同缓存键；同一视频的翻译与自动校对占同一任务槽且始终串行；修改后新任务按新上限调度，已在跑的任务不打断，排队任务可提前开始；并行会增加请求压力，若遇到限流可调回串行。
  - 生效方式：`BisubSettingsFragment` 现有 `prefChangeListener` 增加该 key 分支，调用 `BisubManager.refreshTaskConcurrency(context)`（读取新上限 → `QUEUE.setMaxConcurrent(n)` → 立即启动返回的排队任务并更新通知/按钮）；不打断运行中任务。
- 同一缓存键（`cacheKey`）任意时刻至多一个 active/queued 任务；不同缓存键按设置并发上限运行；队列 FIFO。
- 示例：串行下 A 翻译中 → B 翻译入队显示 `Trans. wait` + `排队中 · 翻译 · B` 通知（文本 `等待「A」完成 · 第 1 位`）；A 完成结果通知 → B 自动开始进度通知；A 的自动校对属于 A 任务，不释放槽位、不占额外槽。并行 2 下 A/B 同时翻译；A 校对中/B 翻译中同时显示；同一视频 C 的校对不会与 C 的翻译并行。
- 运行中/排队中任务的删除/重译守卫：`delete*`/`startTranslationWithProfile` 检查 active/queued；被拒绝时 Toast 说明正在翻译/校对/排队；队列中任务可在通知里 `取消`；运行中手动校对可取消（见 §2.2），翻译不可取消（非目标）。

## 3. 架构与接口契约

### 3.1 Android-free 纯模型

新增 `BisubFailure.java`（`org.schabi.newpipe.bisub`）：

```java
public final class BisubFailure {
    public enum Kind {
        TIMEOUT, RATE_LIMITED, SERVER_ERROR, CONFIG_REJECTED, TRUNCATED,
        EMPTY_RESPONSE, PARSE_ERROR, SRC_MISMATCH, NETWORK_ERROR, CACHE_IO,
        CANCELLED, UNKNOWN
    }
    public final Kind kind;
    public final String detail;          // 技术细节，可为空；不用于直接展示
    public final int windowIndex;        // 1-based；0 表示不适用
    public final int windowCount;
    public final int failedWindows;
    public final int attempt;            // 1-based；0 表示不适用
    public final int httpCode;           // 0 表示不适用
    @Nullable public final String rawExcerpt; // 仅日志/持久化；最多 1200 字符
    // 构造器、静态工厂 unknown(...)/io(...) 等；纯数据，无 Android import
}
```

新增 `BisubTaskQueue.java`（纯状态机）：

```java
public final class BisubTaskQueue {
    public enum Kind { TRANSLATION, PROOFREAD }
    public static final class Request {
        public final String taskId;   // cacheKey + "#t" / "#p"
        public final String cacheKey;
        public final String videoId;
        public final String videoUrl; // 通知点击打开 RouterActivity
        public final String title;
        public final Kind kind;
        // 构造器、equals/hashCode 可按 taskId
    }
    public static final class EnqueueResult {
        public final boolean startedNow; // 立即占用槽位
        public final boolean queued;     // 进入 FIFO 队列
        public final boolean duplicate;  // 同 taskId 已 active/queued
    }
    public EnqueueResult enqueue(Request request, int maxConcurrent);
    public List<Request> onFinished(Request request, int maxConcurrent); // 返回应立刻启动的排队任务
    public List<Request> setMaxConcurrent(int maxConcurrent);            // 返回可提前启动的任务
    public Request cancelQueued(String taskId);                          // 仅移除 queued；active 返回 null（运行中取消由 manager 协作处理）
    public int queuedPosition(String taskId);                            // 1-based；不在队列返回 0
    public boolean isActive(String cacheKey, Kind kind);
    public boolean isQueued(String cacheKey, Kind kind);
    public boolean hasActiveOrQueued();
    public boolean hasActiveOrQueuedForCacheKey(String cacheKey);
    public List<Request> active();
    public List<Request> queued();
}
```

规则（消除歧义）：**同一 cacheKey 同时至多一个 active 任务**；同一 cacheKey 的后续任务可在队列等待（当前 UI/守卫下 `startProofread` 在翻译 active 时直接 false、重译在 proofread active 时拒绝，同键排队主要作为调度兜底；`BisubTaskQueue` 仍保证同键不并发且严格 FIFO）。`enqueue`：若 `taskId` 已 active/queued → duplicate；否则**仅当队列为空、槽位未满、且无同 cacheKey active 时立即 active**；其余一律追加队尾（不允许插队；队首被同键阻塞时整体等待）。`maxConcurrent` 夹在 1..3；`onFinished` 移除 active 后按 FIFO 依次取「无同 cacheKey active 且槽位未满」的队首；`setMaxConcurrent`/`cancelQueued` 同样只按 FIFO 补位；`cancelQueued` 移除中间项不改变 active（除非队首阻塞解除后补位）；`queuedPosition` 用于通知 `第 n 位`；`onFinished` 返回的待启动列表由 manager 在锁外逐个 `startTask`（见 §3.3.2）。

扩展 `BisubUiState.java`：

- `ButtonState` 增加 `QUEUED`、`DONE_BILINGUAL_REVIEWED`、`DONE_TRANSLATION_ONLY_REVIEWED`；`QUEUED` 的翻译/校对文案由 `ButtonFlags.isQueuedProofread()` 选择。
- `resolveButton(boolean unavailable, boolean hasTranslation, boolean queued, boolean translating, boolean proofreading, boolean failed, boolean translationOnly, boolean reviewed)`（8 参数，加 `@SuppressWarnings("checkstyle:ParameterNumber")`）：优先级 `unavailable → HIDDEN`；`proofreading → PROOFREADING`；`translating → TRANSLATING`；`queued → QUEUED`；`failed → FAILED`；`hasTranslation && reviewed` → `DONE_*_REVIEWED`；`hasTranslation` → `DONE_*`；`else IDLE`。注意 `failed` 只在无缓存翻译失败时出现；校对失败由 `onProofreadFinished(false)` 保持 `failed=false`，按钮回到 DONE（已/未校对）。
- `ButtonFlags` 增加 `queued`/`queuedProofread`、`retrying` 字段：`onQueued(boolean proofread)`（`queued=true`、记 kind，清 translating/proofreading/retrying/failed/busy，不改 observed；`onStarting`/`onProofreadStarting`/`onFinished`/`onProofreadFinished`/`onCancelled`/`resetForAttach`/`onIdle`/`onUnavailable` 清 queued）；`setRetrying(boolean)`/`isRetrying()`（仅校对；`onProofreadStarting`/`onProofreadProgress` 清 retrying，`onProofreadRetrying(true)` 置位；`onProofreadFinished`/`onFinished`/`onCancelled`/reset 清除）；`onCancelled()`（清 queued/translating/proofreading/retrying/failed/busy/observed，保留 hasTranslation/reviewed 由 controller 重读）；`resolve(boolean hasTranslation, boolean translationOnly, boolean reviewed)`。
- `public static int percent(int done, int total)`：`total<=0→0`，否则 `clamp(0..100, done*100/total)`（避免溢出用 long）。
- 新增 `onFinished(boolean success)` 兼容保留；`onProofreadFinished(boolean success)` 保留；`shouldApplyCompletionSideEffects` 保留。

### 3.2 校对请求、解析、重试与进度（`SubtitleTranslator` / `BisubManager`）

#### 3.2.1 超时与并发

- **窗口常量调整（`BisubProofreadLogic`）**：为缩小单窗失败影响、降低单请求超时/截断概率并让进度至少 ~10% 粒度，校对窗口从 60 行/6000 字改为 **`WINDOW_LINES=30`、`WINDOW_CHARS=3000`、`SINGLE_MAX_CHARS=6000`、`CONTEXT_LINES=10`**（其余守卫常量不变：`MAX_LINE_CHARS=600`、`MIN_LINE_CHARS=200`、`LINE_EXTRA_CHARS=100`、`MAX_NOTE_CHARS=60`、`MAX_CJK_NOTE_CHARS=24`、`MAX_NOTES_PER_LINE=1`）。单窗仅当 ≤30 行且 ≤6000 字；否则按 30 行/3000 字切窗 + 每侧 ≤10 行上下文；首行必进；每行只校一次。测试更新：30 行→1 窗；61 行→3 窗（30/30/1）；1200 短行→40 窗；长行多窗；上下文/首行/覆盖不变；`MAX_UNIQUE_LINES=2000` 视频最多 67 窗（并发 3 仍可控）。上一版计划的 60/6000 约束由本节替换。
- `SubtitleTranslator`：
  - 保留 `proofreadBatch(ReviewWindow, Config)` 公开签名；内部调 `executeChat(cfg, payload, label, lineCount, readTimeoutSeconds)`（新增重载；旧 4 参调用保持现有公式 `max(60, lines×2)`）。
  - 翻译路径不变；校对路径 `readTimeoutSeconds = max(120, lineCount × 3)`（30 行→120s；单行→120s）；提供包内纯函数 `static int proofreadReadTimeoutSeconds(int lineCount)` 供测试。
- `BisubManager`：校对并发常数 `PROOFREAD_MAX_CONCURRENCY = 3`；实际并发 `min(3, cfg.concurrency, windows.size())`；不再沿用默认 12 并发。翻译并发/批次不动。
- **预算按行数动态**：`proofreadBudgetMs(int totalLines)` = `clamp(10min + (totalLines/100)×60s, 10min, 30min)`（300 行→13min；600 行→16min；1200 行→22min；2000 行→30min）；`runProofread`/自动校对在拿到总行数后计算 deadline；`PROOFREAD_BUDGET_MS_MIN=10min`、`MAX=30min`；纯函数供测试（0/300/600/1200/2000 行）。确认文案改为 `开始后不可取消（最长约 10–30 分钟，视字幕长度）`/`cannot be cancelled once started (up to ~10–30 minutes depending on subtitle length)`；`bisub_proofread_again_message` 同步；README/计划/发布说明同步。超预算失败 kind `TIMEOUT`（`budget exhausted`）。**任务 coordinator 池 `WORKER` 从固定 2 线程改为 `TASK_MAX_CONCURRENCY=3` 个 daemon 线程**（与设置最大值 3 对齐；每个翻译/校对任务占一个 coordinator 线程，任务内部再建 batch/window pool），否则设置「并行 3 个任务」时第三个只会被 WORKER 排队却已显示运行中。
- **协作式取消（仅运行中手动校对）**：`TaskRecord` 增加 `volatile boolean cancelRequested`；`ReviewJob` 每次尝试/拆分子窗前检查 `cancelRequested`（或共享 `AtomicBoolean`）；`runProofread` 检查到取消即 `pool.shutdownNow()`、停止提交/合并，返回 `cancelled=true`（不写盘）；在途 OkHttp 窗口最多等到本次读超时；`proofreadTarget` 不提交任何文件；worker 按 `CANCELLED` 终态回调 `onCancelled(true)`/通知。自动校对/翻译不响应取消（非目标）。
- 校对总预算使用上述**动态** `proofreadBudgetMs(totalLines)`（无固定 10 分钟常量；`runProofread` 与自动校对都在算出 `totalLines` 后计算 deadline）；每次尝试/拆分子窗/失败窗重试/补位前检查 deadline；超预算按 `TIMEOUT`（detail=`budget exhausted`）失败。

#### 3.2.2 Prompt 与修复提示

- `buildProofreadPrompt(int count, @Nullable String targetLanguage)` 保留；新增 `buildProofreadPrompt(int count, @Nullable String targetLanguage, @Nullable String repairHint)`：
  - 明确：只返回 `{"t":[...]}`；只列**改动**行；无改动 `{"t":[]}`；`i` 为 1-based 整数；`src` 必须从输入逐字符复制（含空格/标点/引号），不得改写；`r` 非空且必须与 `dst` 不同；不要任何解释/prose；允许 `r` 末尾带译注（**校对 prompt 中译注是规则 4**，非翻译 prompt 的规则 7；测试按校对 prompt 实际编号断言）。
  - `repairHint` 非空时追加在规则后：`Your previous reply was rejected: <reason>. Reply again with ONLY the JSON object; copy src exactly; use integer i; return {"t":[]} if nothing changed.`（不重发旧响应全文）。
- `buildProofreadUserMessage(ReviewWindow)` 保持纯 Map（title/before/lines/after；lines 含 i/src/dst）。
- `buildProofreadPayload(window, cfg, repairHint)`：`temperature=0.2`、`model`、`messages`；不强制新增 `max_tokens`（避免与不支持/不同名参数的 provider 冲突；截断由拆窗兜底）。

#### 3.2.3 容错解析契约（`parseProofreadChanges`）

保留包内签名 `static Map<Integer,String> parseProofreadChanges(@Nullable String content, @NonNull List<String> sources) throws JSONException`；抛出的 `JSONException` 可为新 `ProofreadParseException extends JSONException`（包内 static；携带 `BisubFailure.Kind`、`detail`、`rawExcerpt`）。规则：

1. **空内容**：`null`/trim 空 → `EMPTY_RESPONSE`。
2. **提取 JSON**：trim 后若含 ``` 围栏，优先取围栏内内容（允许语言标签与尾随空行）；再扫描文本中所有平衡的 `{...}`（跳过字符串与转义，允许前后有 prose/解释），**优先选择首个包含 `t` 或受支持别名数组的 JSON 对象**；若都不含则用首个对象进入后续校验并报 `missing t`；提取不到对象/顶层是数组/解析失败 → `PARSE_ERROR`（detail 如 `not a JSON object`）；`rawExcerpt` 取原内容前 1200 字符。
3. **顶层数组键**：`t` 必须存在且为数组；`t` 缺失时，若 `translations`/`items`/`lines` 中恰好一个存在且为数组，接受该别名；多个别名或无 `t` 且无别名 → `PARSE_ERROR`（detail `missing t`）。其他未知键忽略。
4. **item 必须对象**；逐个：
   - `i`：`Number` 且为整数值，或仅数字的 `String`；`1 ≤ i ≤ sources.size()`；缺 `i`/非整数/0/负数/越界/重复 → `PARSE_ERROR`（detail 带 i 值）。
   - `src`：必须字符串；`src.trim()` 与 `sources.get(i-1).trim()` 精确相等 → 通过；否则做**归一化比较**：NFKC、连续空白折叠为单空格、首尾 trim、弯引号/撇号 `“”‘’`→`"'`、破折号 `—–`→`-`、省略号 `…`→`...`；归一化相等 → 通过并记 `BisubLog.w("src normalized match i=...")`；仍不等/缺失/非字符串 → `SRC_MISMATCH`（detail 带行号，绝不按位置/0-based 回退）。
   - `r`：缺失/`null`/空字符串/`trim()` 后为空 → 记录为 no-op 并跳过（与容错目标一致；等值 `r` 由 `applyReviewChanges` 跳过；解析器不拿 drafts，无法比较等值）；存在但为非字符串（数字/数组/对象/布尔）→ `PARSE_ERROR`。**注意**：解析器不校验 `r` 是否等于 draft，`applyReviewChanges` 已有等值忽略；`i`/`src` 不合法仍整窗失败，不静默跳过。
5. `t=[]` → 空 Map；非空数组中所有项都是 `r` 为空的可跳过项 → 空 Map（视为无改动）；有任意 `PARSE_ERROR`/`SRC_MISMATCH` → 抛异常。
6. 不做 0-based/位置修正；不删除 `src` 校验；`rawExcerpt` 仅用于日志/失败记录，不进入用户通知正文。

（与上一版测试的差异：允许 prose/围栏后文本、别名、数字字符串 `i`、空 `r` 跳过、`src` 归一化匹配；仍拒绝空内容、缺 `t`、顶层数组、缺/非整数/0/越界/重复 `i`、缺/不匹配 `src`、非字符串/缺 `r`、0-based 错位、重复 `i`。）

#### 3.2.4 ReviewJob 重试/二分与失败分类

- `ReviewJob` 新增 `FallbackMode`/`boolean fallback`：普通窗口先按原窗口跑；`fallback=true` 时先把窗口按 `BisubProofreadLogic.splitWindow(window, FALLBACK_MAX_LINES=15)` 切成 ≤15 行连续子窗再执行，用于失败窗口的第二轮；构造参数带共享 `AtomicBoolean cancelRequested`，每次尝试/拆分子窗前检查。
- **统一拆分 helper（纯）**：`BisubProofreadLogic.splitWindow(ReviewWindow window, int maxLines)` 返回 `List<SplitWindow>`（`ReviewWindow child` + `int lineOffset` 相对父窗口 0-based 行偏移）；**截断二分与 fallback 都走它**；子窗上下文按「父 before 尾部 + 兄弟前部 / 兄弟后部 + 父 after 头部」合并并封顶 `CONTEXT_LINES`；`ReviewJob` 合并子结果时把子窗 1-based `i` 加上 `lineOffset`；纯测试覆盖偏移/上下文/首尾/单行/右子窗索引合并（见 §4.1）。
- 每节点最多 `PROOFREAD_MAX_ATTEMPTS=2` 次（attempt 2 用于修复/退避）；判定：
  - `ProofreadParseException`：attempt 2 用 `repairHint` 重发；仍失败且行数 >1 → 二分递归（深度 < `PROOFREAD_MAX_SPLIT_DEPTH=3`）；深度用完或单行 → 失败（`kind` 保留 `PARSE_ERROR`/`SRC_MISMATCH`）。
  - `TranslationTruncatedException`：行数 >1 立即二分；单行 → 失败 `TRUNCATED`。
  - 超时（`IOException` 消息/cause 含 timeout/timed out/SocketTimeout，或 `InterruptedIOException`）：attempt 2 重试一次；仍失败且行数 >1 → 二分；单行 → 失败 `TIMEOUT`。
  - 其他 `IOException`/网络错误：attempt 2 退避重试；仍失败且 >1 → 二分；单行 → `NETWORK_ERROR`。
  - 按 HTTP 码分类（`executeChat` 对 408/429/5xx 统一抛 `TranslationBusyException`，必须从异常消息/字段解析 `HTTP NNN`，不能一律当限流）：**429→`RATE_LIMITED`；408→`TIMEOUT`；5xx→`SERVER_ERROR`**；`TranslationBusyException` attempt 2 按 `pauseMs` 退避；仍失败按上述 kind 记录（均不拆窗）；失败窗 fallback 资格由 `shouldFallback(kind)` 统一决定（`RATE_LIMITED` 不 fallback，`SERVER_ERROR` 允许一次 ≤15 行 fallback），不再有歧义分支。
  - `TranslationConfigException`：设置共享 `reviewAborted`，立即失败 `CONFIG_REJECTED`；其他窗口尽快失败；仍收集已有结果但整轮失败。
  - **失败窗重试轮资格** `shouldFallback(kind)`：仅 `PARSE_ERROR`、`SRC_MISMATCH`、`TIMEOUT`、`NETWORK_ERROR`、`TRUNCATED`、`EMPTY_RESPONSE`、`SERVER_ERROR`（一次）进入 ≤15 行 fallback 轮；**`RATE_LIMITED`、`CONFIG_REJECTED`、`CANCELLED` 不进入 fallback**（避免 429 被拆成更多子请求雪上加霜）；aborted/取消/超预算一律不进入。
  - deadline 到：`TIMEOUT`（`budget exhausted`）。
- `runProofread` 改为**完成顺序进度 + 仅重试失败窗口**：
  1. 构建顶层 `windows`；`totalLines = sum(sources.size())`；`windowsTotal=windows.size()`。
  2. 用 `ExecutorCompletionService<WindowOutcome>` 提交普通 `ReviewJob`（并发 `PROOFREAD_MAX_CONCURRENCY`）；`WindowOutcome {index, success, changes, failure, lines}`。
  3. 任一完成→记录结果；成功则 `successLines += lines`、`notifyProofreadProgress(cacheKey, successLines, totalLines, windowsDone, windowsTotal, retrying=false)`；失败不改 successLines；`windowsDone++`；失败原因记入失败列表。**进度不按提交顺序阻塞**。
  4. 首轮结束后若 failed 非空且 `shouldFallback(kind)` 且未 abort/取消/超预算：进入一次失败窗口重试轮（`fallback=true`，≤15 行子窗；并发同样上限）；开始前通过 `onProofreadRetrying(true)`/快照 `fallbackRetry=true` 通知监听器与通知（按钮 `校对重试…`/`Retrying…`，通知 `正在重试 1 个段…`）；成功则补加 `successLines` 并替换结果、更新进度；失败保留；重试轮结束 `onProofreadRetrying(false)`/`fallbackRetry=false`（或紧接终态）；重试轮不增加 `windowsTotal`。
  5. 全部完成后：若 `cancelRequested` → `cancelled=true`、`complete=false`（不写盘）；若 `failedWindows==0` 且无 abort/超时 → `complete=true`；否则 `complete=false`，`failure` 取首个失败并填 `failedWindows`、`windowCount=windowsTotal`；候选 map 只在内存；`proofreadTarget`/自动 hook 仅在 complete 时提交。
  6. 结果按顶层窗口顺序 `applyReviewChanges` 到候选副本（成功窗口）；失败窗口保持原译文；complete=false 时丢弃整个副本，原文件不动。
- `ProofreadOutcome` 扩展：`complete, cancelled, changed, candidate, failure(@Nullable), failedWindows, totalLines`；`proofreadTarget` 返回/携带失败/取消信息；自动 hook 与手动路径把 failure 传给任务记录与 listener。
- 失败持久化：最终失败时 `BisubLog.e(...)` + `BisubLog.persistLastFailure(appContext)`；中间尝试 `BisubLog.w`；raw 片段仅日志；不写入 toast/通知正文。

#### 3.2.5 翻译失败分类

- 翻译 worker 的 `catch(Throwable)` 复用**同一套 HTTP-aware 分类器**：`TranslationConfigException`→解析 HTTP 码（4xx→`CONFIG_REJECTED`；无码→`CONFIG_REJECTED`）、`TranslationBusyException`→按 HTTP 码（408→`TIMEOUT`、429→`RATE_LIMITED`、5xx→`SERVER_ERROR`）、`TranslationTruncatedException→TRUNCATED`、超时/IO→`TIMEOUT`/`NETWORK_ERROR`、缓存/文件异常→`CACHE_IO`、其他→`UNKNOWN`；填 detail/httpCode/rawExcerpt（无响应时 null）；失败记录持久化；任务终态携带 failure。翻译批次重试/合并策略不变，仅失败结果分类与通知/Toast 使用新模型。

### 3.3 任务调度、进度、失败与已校对状态（`BisubManager`）

#### 3.3.1 任务记录

- 新增静态 `TASKS`（`ConcurrentHashMap<String, TaskRecord>`，按 `taskId`）+ `QUEUE`（`BisubTaskQueue`）+ `LISTENER_LOCK`（已有）统一串行化任务状态/监听器/通知快照；`TASK_MAX_CONCURRENCY = 3`，`WORKER` 池线程数改为 3（见 §3.2.1）。`CacheTarget` 增加 `videoUrl`（`resolveCacheTarget` 从 `info.getUrl()` 捕获），`TaskRecord`/`TaskSnapshot`/通知点击 Intent 使用它。
- `generateAndCache`/`proofreadTarget` 通过 `cacheKey` 查当前 active 翻译/校对 `TaskRecord`（或由 worker 闭包直接捕获 record）更新 stage/progress/failure；自动校对把**翻译 record** 的 stage 切到 `PROOFREADING`，不新建任务、不额外占并发槽。
- `TaskRecord`（manager 私有静态类）字段：
  - `Request request`（taskId/cacheKey/videoId/title/kind）；
  - `volatile Stage stage`：`QUEUED, TRANSLATING, PROOFREADING, SUCCEEDED, FAILED, CANCELLED`；
  - `volatile int done, total, windowsDone, windowsTotal`（翻译按行；校对按已成功行+窗）；
  - `volatile boolean reviewed`；`volatile boolean autoProofread`；
  - `volatile @Nullable BisubFailure failure`（任务最终失败/取消）；`volatile @Nullable BisubFailure reviewFailure`（自动校对失败但翻译成功）；
  - `volatile boolean fallbackRetry`（通知/按钮文本用）；`volatile boolean cancelRequested`（手动校对协作取消）；`volatile int queuePosition`；`volatile @Nullable String blockedByTitle`；
  - `volatile long updatedAt`。
- `taskId`：`cacheKey + "#t"` / `cacheKey + "#p"`；同一缓存键的翻译/校对任务不同 id，但队列按 `cacheKey` 串行。
- `TaskSnapshot`（给通知/按钮/`getTaskSnapshot` 用，纯字段或直接读 record 拷贝）：包含 request、stage、done/total、windowsDone/Total、reviewed、failure、reviewFailure、fallbackRetry、cancelRequested、queuePosition、blockedByTitle、updatedAt。`BisubManager` 提供包内/公开只读 `getTaskSnapshot(info)`、`getTaskSnapshots()`、`getLastFailure(info)`（供菜单失败项；**排除 CANCELLED**，仅 FAILED/自动校对 reviewFailure）；`queuePosition`/`blockedByTitle` 由队列快照生成（排在第 n 位；阻塞标题=同 cacheKey active 或队首前一个任务/首个 active 的标题，未知为 null）。
- 终态记录保留最近 `RESULT_LIMIT=20` 条（按 updatedAt 淘汰），用于摘要通知与失败重放；新任务同 taskId 开始时替换旧记录。

#### 3.3.2 入队、启动、完成与重放

- `startTranslation(info, listener)`：
  - target null → `onUnavailable`；若存在 active/queued **手动校对**（同 cacheKey）→ 直接 return 不回调（保持旧守卫）；若已有 active/queued 翻译 → `registerListener` 并按 stage 重放（QUEUED→`onQueued(false)`；TRANSLATING→进度或 `onStarting`；**stage=PROOFREADING（自动校对）→按校对重放 `onProofreadProgress` 或 `onProofreadStarting`**，不调用 `onFinished`）；若 `isDone` → `onFinished(true, null)`；否则创建/复用 record（stage=QUEUED），`QUEUE.enqueue(maxConcurrent)`：
    - `startedNow` → `registerListener`（**不**重放 `onQueued`，避免「排队中」闪一下）→ 直接 `startTask`（stage=TRANSLATING，post `onStarting`）→ `BisubTaskService.ensureStarted` → 提交 WORKER；
    - `queued` → 注册 listener（post `onQueued(false)`）→ 通知排队 → 启动服务（等待接力）；排队任务被调度启动时由 `startTask` post `onStarting`；
    - `duplicate`（active 检查与 enqueue 之间发生竞态）→ 按已有任务处理：`registerListener` 按当前 stage 重放（QUEUED→`onQueued`；TRANSLATING→进度/`onStarting`；PROOFREADING→校对重放/`onProofreadStarting`），不重复启动；
    - attach 到 QUEUED 任务才重放 `onQueued(false)`。
- `startProofread(info, listener)`：
  - target null / `!isDone` / traditional → false（无回调）；若已有 active/queued 校对 → `registerListener` 返回 true；若存在 active/queued 翻译 → return false（UI 守卫；不排队）；否则创建 proofread record（QUEUED），入队；`startedNow` → 注册（不重放 queued）→ 启动；`queued` → 注册并 `onQueued(true)` + 排队通知；返回 true。
- `startTask(Request)`（内部，队列/`onFinished`/`setMaxConcurrent`/`cancelQueued` 返回待启动列表时调用）：在 `LISTENER_LOCK` 下把 record.stage 置为 `TRANSLATING`/`PROOFREADING`，通知监听器 `onStarting`/`onProofreadStarting`（已在监听器列表的重放由注册时处理；启动时只 post 一次）、更新通知、提交 `WORKER`；fresh start 不先 post `onQueued`；自动校对阶段在 `generateAndCache` 内把同一翻译 record 的 stage 置 `PROOFREADING` 并通知 `onProofreadStarting`，通知标题切换。
- 任务 worker 完成（成功/失败/Error）：
  1. 先写盘/清理在途状态（`.reviewed`/`.done` 顺序不变；写盘在锁外完成）；随后**在一个 `LISTENER_LOCK` 临界区内**完成：更新 record 终态 → `QUEUE.onFinished`（移除 active、计算待启动列表）→ 移除并捕获 listeners → 生成通知快照/摘要 → 投递终态回调；**锁外**再 `startTask` 启动被移出的排队任务（`startTask` 自己加锁设 RUNNING、投递 onStarting、更新通知/提交 WORKER），确保 attach/delete 永远看不到「record 已终态但队列仍 active」或反向的半状态；
  2. 更新 record 终态：翻译失败→FAILED+failure；翻译成功→SUCCEEDED+reviewed（自动校对成功）或 SUCCEEDED+reviewFailure+reviewed=false；手动校对失败→FAILED+failure（reviewed 保持旧值）；手动校对成功→SUCCEEDED+reviewed=true；手动校对取消/排队取消→CANCELLED（reviewed 保持旧值；无缓存翻译取消则无缓存）；
  3. 失败时持久化（已做）与通知结果；
  4. 从 `QUEUE.onFinished` 取出可启动的排队任务 → 逐个 `startTask`；若 `QUEUE.hasActiveOrQueued()` 为 false → 更新最终摘要并 `BisubTaskService.stop`；否则继续 FGS；
  5. 监听器先移除再 post 终态（沿用现有 `LISTENER_LOCK` 防重放倒挂）；`onQueued(proofread)`/`onStarting`/`onProgress`/`onProofreadStarting`/`onProofreadProgress`/`onProofreadRetrying`/`onFinished(success,failure)`/`onProofreadFinished(success,failure)`/`onAutoProofreadFinished`/`onCancelled` 的语义见 §3.5。
- `attachButton(info, listener)`：
  1. target null → `onUnavailable`；
  2. 查任务记录/队列：
     - 翻译任务 QUEUED → `registerListener`（回放 `onQueued`）；TRANSLATING → 注册并回放 `onProgress` 或 `onStarting`；PROOFREADING（自动）→ 回放 `onProofreadProgress` 或 `onProofreadStarting`（不调 `onFinished`）；
     - 手动校对 QUEUED → 回放 `onQueued`；PROOFREADING → 回放校对进度/开始；
     - 无 active/queued：若 `isDone` → `onFinished(true, null)`（attach 重放；不触发副作用）；否则若最近翻译任务为 FAILED 且无缓存 → `onFinished(false, null)`（回放 FAILED 状态，不弹 Toast）→ 否则 `onIdle`。
  3. 所有重放与终态在 `LISTENER_LOCK` 下按任务快照判定；若任务在判定后完成（已移除），`registerListener` 对 done 状态回放 `onFinished(true, null)`，杜绝旧版竞态。
- 加入/重试守卫：
  - `startTranslationWithProfile`：若 active/queued 校对（active profile 或所选 profile 对应 cacheKey）→ 返回 false，不切 active、不启动；否则 `setActiveProfileId` + `startTranslation`；返回 true。
  - `deleteTranslationCache` / `deleteCachedSubtitle`：若该 cacheKey 存在 active/queued 翻译或校对（含自动校对 stage）→ 返回 false；否则删 `.done/.meta/.reviewed/.vtt`；`pruneCachedSubtitles` 遇 false 仍 break 并记录。
- 取消 API：`cancelTask(String taskId)`（通知 Receiver 与可选菜单调用）：若 queued → `QUEUE.cancelQueued`、record CANCELLED、移除 listener 并 `onCancelled(proofread)`、取消通知/摘要、补位启动后续任务、无工作则停服务；若运行中手动校对 → 置 `cancelRequested=true`、通知 `正在取消…`，由 worker 终态 `onCancelled(true)`；翻译/自动校对运行中返回 false（通知不显示取消按钮）；不存在/终态返回 false。
  - `isProofreading(info)`：该 cacheKey 的校对任务处于 QUEUED/RUNNING，或翻译任务 stage=PROOFREADING（自动校对）→ true。删除/重译守卫用 `QUEUE.hasActiveOrQueuedForCacheKey(cacheKey)`（含排队中的任务）。
  - `hasCompletedTranslation`/`isProofread` 保持基于 `.done`/`.reviewed` 与完整缓存校验；controller 只在 attach/终态刷新并缓存；进度回调不再调用磁盘解析。新增 `BisubManager.readCacheState(info)` 一次 `isDone` + `reviewedFile.exists()` 返回 `{hasTranslation, reviewed}`，避免 controller 连续两次 `isDone` 解析整份 VTT；attach 在任务 stage=PROOFREADING（含自动校对）时不得调用 `isDone`/`refreshCacheState`，改用任务快照的 reviewed 值。
  - **`.reviewed` 提交间隙保护**：`isDone(target)` 的「无 `.done` 时清理孤儿 `.reviewed`」分支改为仅当 `!isProofreading(target)`（新 helper：该 cacheKey 的校对任务 active/queued 或翻译任务 stage=PROOFREADING，含自动校对）才删除；自动校对先写 `.reviewed` 再写 `.done` 的间隙内 attach/`refreshCacheState` 不会误删刚写的 `.reviewed`。自动校对/翻译 worker 仍保证 `.reviewed → .done` 顺序。
- 自动校对：仍只在 `autoProofread && LLM`；`generateAndCache` 翻译全部完成后进入自动校对 stage；失败保留初译、记录 `reviewFailure`、通知结果带原因、auto Toast；成功后写 `.reviewed`；任务最终 SUCCEEDED；自动校对阶段进度用 `onProofreadProgress`，自动校对终态用 **`onAutoProofreadFinished(success, failure)`**（只广播、不移除 listener、不清 observed），随后翻译终态 `onFinished(true, null)`（`notifyFinished` 移除 listener 并 post）；这样 `onFinished(true)` 的 `apply` 仍为 true，能刷新播放器。见 §3.5。

### 3.4 前台服务与通知（`BisubTaskService` / `BisubTaskNotifications`）

- 新增 `BisubTaskNotifications.java`（Android；`org.schabi.newpipe.bisub`）：
  - `ensureChannels(Context)`；`buildSummary(Context)`；`buildProgress(Context, TaskSnapshot)`；`buildResult(Context, TaskSnapshot)`；`updateSummary(Context)`；`postProgress/ postResult` 委托；`cancelTask` 可选；`openVideoIntent(Context, TaskSnapshot)`；`areNotificationsEnabled(Context)`；
  - 通知 ID/渠道/文案/文案格式见 §2.2；进度更新节流（时间戳/上次百分比）由 manager 或 helper 维护，避免每行通知刷屏；
  - 通知构建全部使用 `NotificationCompat.Builder`；`setSmallIcon(R.drawable.ic_pipepipe)`（现有图标）或专用小图标（优先复用现有 `ic_pipepipe`，避免新增资源；若图标在通知栏不清晰可加 `ic_bisub_task` 单色矢量，需两套资源检查）。
- 新增 `BisubTaskActionReceiver.java`（manifest 注册 `exported=false`）：处理通知 `取消` 动作（调用 `BisubManager.cancelTask`）与 `deleteIntent`（调用 `BisubTaskNotifications.onNotificationDismissed` 更新摘要/清理 active ID 记录）；静态 helper 构建 PendingIntent（requestCode 复用通知 ID/固定动作码）。
- 新增 `BisubLogDialog.java`：把 `BisubSettingsFragment.showDebugLogDialog()` 抽成可复用的只读日志对话框（复制/清空/关闭）；设置页与详情页菜单「查看调试日志」共用；不新增 Activity。
- 新增 `BisubTaskService.java`：
  - `public static void ensureStarted(Context)` / `stop(Context)`；`onCreate` 确保渠道；`onStartCommand` 调 `startForeground(SUMMARY_ID, buildSummary(this))`（Android 10+ 传 `FOREGROUND_SERVICE_TYPE_DATA_SYNC` 若 API 支持），若 `!BisubManager.hasTasks()` 则 `stopForeground(STOP_FOREGROUND_DETACH)` + `stopSelf`；`onDestroy` detach；返回 `START_NOT_STICKY`；
  - 不绑定 Activity，不持有 Context 泄漏；服务与 manager 同进程，通过静态快照构建通知。
- Manifest：`application` 下加 `<service android:name=".bisub.BisubTaskService" android:exported="false" android:foregroundServiceType="dataSync" />`；已有权限 `FOREGROUND_SERVICE`/`FOREGROUND_SERVICE_DATA_SYNC`/`POST_NOTIFICATIONS`，无新增权限。
- Manager 在以下时机调用：首次入队/启动前 `BisubTaskService.ensureStarted`；每次任务状态/进度变化（节流）更新进度/摘要通知；终态更新结果/摘要；队列清空后 `BisubTaskService.stop`；失败/成功通知保留。
- 权限门：新增 `NotificationPermissionGate`（可在 `BisubDetailController` 内定义接口，或独立的 `BisubNotificationPermission` 接口）：
  ```java
  public interface NotificationPermissionGate {
      void runWithPermission(@NonNull Runnable action);
  }
  ```
  `VideoDetailFragment` 实现：Android 13+ 且未授权时，用 `ActivityResultLauncher<String>` 请求 `POST_NOTIFICATIONS`，结果回调后执行 action；拒绝只弹一次提示，不阻塞 action；低于 33/已授权直接执行；`pendingAction` 仅保留一个（连续点击由 busy 守卫）。`BisubDetailController` 构造器新增 `@NonNull NotificationPermissionGate` 参数（同步更新唯一构造点 `VideoDetailFragment`）。

### 3.5 控制器、状态机与 UI 接线

- `ButtonListener`（`BisubManager`）：
  - 保留 `onUnavailable/onIdle/onStarting/onProgress/onProofreadStarting/onProofreadProgress/onProofreadFinished/onFinished`；新增默认 `default void onQueued(boolean proofread) {}`、`default void onProofreadRetrying(boolean retrying) {}`、`default void onCancelled(boolean proofread) {}`；
  - 新增重载默认方法（保持旧实现兼容）：
    ```java
    default void onFinished(boolean success, @Nullable BisubFailure failure) { onFinished(success); }
    default void onProofreadFinished(boolean success, @Nullable BisubFailure failure) { onProofreadFinished(success); }
    default void onAutoProofreadFinished(boolean success, @Nullable BisubFailure failure) { }
    ```
    manager 始终调用带 failure 的重载；controller 只实现带 failure 的版本（避免双重回调：若实现旧方法且新方法默认又调旧方法，可同时只覆盖新版本）。
    **自动校对终态专用 `onAutoProofreadFinished`**：自动校对发生在翻译任务内部，**不能**走会移除监听器/清空 observed 的手动 `onProofreadFinished`（否则随后 `onFinished(true)` 会因 observed 被清而丢失播放器刷新）。自动校对成功/失败时 manager 先广播 `onAutoProofreadFinished(success, failure)`（不移除 listener、不改 `flags`、不弹成功 Toast；失败时 controller 只弹带原因的 auto-failed Toast），随后翻译终态仍由 `onFinished(true, null)` 统一收尾（`observedProofread` 仍为 true → apply 刷新；`refreshCacheState` 得到 reviewed=false/true）。手动校对才使用 `onProofreadFinished`（清 flags、移除 listener）。
  - `onProgress(done,total)` = 翻译行进度；`onProofreadProgress(done,total)` = **已成功校对行/总行**（旧版是按窗口数，语义变更在本计划显式记录；旧测试未覆盖 manager 回调）。
- `BisubDetailController`：
  - 字段：`hasTranslation`、`reviewed`（最近一次 attach/终态刷新，进度 tick 不读盘）；`flags`；`generation`/`currentListener`/`optionsDialogShowing/busy` 沿用。
  - 构造器新增 `@NonNull NotificationPermissionGate permissionGate` 与 `@NonNull BooleanSupplier uiVisible`（`VideoDetailFragment` 传 `this::isResumed`）；Toast 仅在 `alive && uiVisible.getAsBoolean()` 时弹出；权限门回调后重查 `alive/currentInfo/optionsDialogShowing/busy`。
  - `attach`：重置 flags/进度/`optionsDialogShowing`；detach 旧 listener；generation++；新 listener；`attachButton`；`refreshCacheState(info)`（调用 `readCacheState` 一次解析；若任务 stage=PROOFREADING 则直接用快照 reviewed，不读盘）；`applyButtonState()`。
  - `applyButtonState`：`ButtonState s = flags.resolve(hasTranslation, translationOnly, reviewed)`；visibility/enabled/text 按 §2.1（QUEUED 按 `flags.isQueuedProofread()` 选 `翻译排队…`/`校对排队…`；PROOFREADING 且 `flags.isRetrying()` 显示 `校对重试…`；DONE 按 reviewed 显示 `已校/未校` 或 `✓`）；`contentDescription` 按状态设置（新增状态/已校对/进度/失败描述字符串）；**QUEUED 与手动 PROOFREADING 保持可点击（点击取消确认，由 `manager.canCancelTask(info)` 判定）；TRANSLATING、自动 PROOFREADING、retrying 状态禁用点击**；不再在进度里读 VTT。
  - 事件：
    - `onQueued(proofread)` → `flags.onQueued(proofread)`；`applyButtonState`；
    - `onProofreadRetrying(retrying)` → `flags.setRetrying(retrying)`；`applyButtonState`；
    - `onCancelled(proofread)` → `flags.onCancelled()`；`refreshCacheState(info)`；`applyButtonState()`；若前台可见 Toast `已取消，未保存`；
    - `onStarting()` → `flags.onStarting()`；`applyButtonState`；
    - `onProgress(done,total)` → 更新进度字段；`flags.onProgress()`；`applyButtonState`；
    - `onProofreadStarting()` → `flags.onProofreadStarting()`；清校对进度；`applyButtonState`；
    - `onProofreadProgress(done,total)` → 存进度（按行，可能伴随 `windowsDone/Total` 从快照取或只显示百分比）；`flags.onProofreadProgress()`；`applyButtonState`；
    - `onFinished(success, failure)`：`apply = flags.onFinished(success)`；`refreshCacheState(info)`；`applyButtonState()`；若 `failure != null` 且前台可见 → Toast `翻译失败：<短原因>`（`BisubFailureFormatter`；取消由 `onCancelled` 走）；若 `!success` 且 failure==null（attach 重放）不弹 Toast；成功且 `apply` → 播放器同视频时 `activeBilingualTrackLanguage` 非空 → `refreshSourcesAndSelectBilingualTrack` + `refreshBisubDisplayMode`（A9 不变）；`failure` 成功为 null；
    - `onProofreadFinished(success, failure)`（仅手动校对）：`apply = flags.onProofreadFinished(success)`；`refreshCacheState(info)`；`applyButtonState()`；失败：若 `failure != null` 且前台可见 Toast `全文校对失败：<短原因>；<已保留当前译文（未校/已校）>`（保留旧/未校对状态；不刷新播放器、不删 `.reviewed`）；成功：`if (uiVisible) Toast 校对完成`；`apply && playerSameVideo` → 原规则（selected==active bisub 才 refreshSources，否则 refreshBisubDisplayMode）；
    - `onAutoProofreadFinished(success, failure)`：**不改 flags、不 refresh 播放器**；成功仅作为内部/通知信号（可忽略）；失败时 `failure != null` 且前台可见 → Toast `自动校对失败：<短原因>；已保留译文，未校`；随后 manager 调 `onFinished(true, null)`：`flags.onFinished(true)` 返回 observedProofread=true → apply 刷新播放器；`refreshCacheState` 重新读取 `reviewed=false`，按钮显示 `未校`；不会重复弹翻译成功/校对失败 Toast。
    - 自动校对成功：`onAutoProofreadFinished(true, null)` 后 `onFinished(true, null)`；`refreshCacheState` 读取 `reviewed=true`；按钮 `已校对`；通知为 `校对完成` 或翻译完成已校对（见 §2.2）。
    - `onUnavailable()` → HIDDEN。
  - 取消点击：当按钮为 QUEUED 或手动校对 PROOFREADING 时（`manager.canCancelTask(info)` 为 true），点击不打开菜单/权限门，而是弹对应取消确认框（`bisub_cancel_queued_*`/`bisub_cancel_proofread_*`）；确认后 `flags.setBusy(true)` → `manager.cancelTask(taskId)` → 结果由 `onCancelled`/通知处理；取消失败清 busy + toast；自动校对/翻译运行中按钮禁用、不显示取消确认。
  - 启动点击流程：`currentInfo==null || !alive || optionsDialogShowing || flags.isBusy()` 返回；`permissionGate.runWithPermission(() -> ...)` 包裹实际启动：选服务后 `startTranslation/startTranslationWithProfile`；校对确认后的 `startProofread`；**重译确认后把 `deleteTranslationCache(info, profile)` 与 `startTranslationWithProfile(info, listener, profile)` 放在同一个 gated Runnable 内**，Runnable 开头重查 `alive/currentInfo/optionsDialogShowing/busy`，再删缓存/启动；**禁止在权限询问前先删缓存**；权限回调后同样重查；`start*` 返回 false → 清 busy + 对应 Toast（`bisub_toast_proofread_busy`/`bisub_toast_proofread_failed`/`bisub_toast_failed_reason`）。
  - 菜单/确认框逻辑沿用上一版（当前项前缀改 `• %1$s`）；`全文校对` 项继续按 `isProofread` 显示已校对；若 `manager.getLastFailure(info)` 非空，在菜单末尾追加只读摘要项 `上次<翻译/校对>失败：<短原因>` 与可点击 `查看调试日志`（打开 `BisubLogDialog`）；重译/删除守卫改由 manager active/queued 检查；`bisub_retranslate_proofread_note` 不变。
  - 权限拒绝 Toast 仅前台一次：`通知权限未开启，任务仍会运行，可在对应视频详情页查看状态`；不阻塞任务；`bisub_notification_permission_asked` 记录已询问。
  - Toast 原因复用 `BisubFailureFormatter.formatShort`；失败通知与 Toast 同一原因；完整细节在调试日志/`last-failure.txt`。
- 布局：两份 `fragment_video_detail.xml` 的 `detail_controls_bisub` 增加 autoSize/maxLines 属性；不新增按钮/图标（若通知小图标需新增，放 Task 4 并做资源检查）。
- 可访问性：按钮 contentDescription 含状态与进度（如 `Bilingual, proofread, 30%`/`双语，已校对`；校对中/翻译中/排队中/失败原因简述，不读 raw）。
- `BisubUiState` 纯标签映射 helper 可选（`ButtonState` 由 controller switch 映射字符串；测试覆盖状态机即可）。

### 3.6 设置、文案与文件清单

- `settings_keys.xml`：新增 `bisub_task_concurrency_key`（`bisub_task_concurrency`）、entries/values arrays（`bisub_task_concurrency_entries`/`_values`：`1`/`2`/`3`）；`bisub_settings.xml` 在自动校对后加 `ListPreference`（默认 `1` 串行，`summary` 说明同视频串行/自动校对占同一任务槽/不同视频按上限并发/改动对新任务与排队任务生效/并行会增加请求压力）；`BisubPrefs`：`public static int getTaskConcurrency(Context)`（读 key，解析 1..3，默认 1；非法回退 1）。
- 新增文案（**全部 default 英文 + `values-zh-rCN` 中文最终值**；`bisub_toast_ready` 不变；含非位置 `%` 的加 `formatted="false"`）：
  - 设置：`bisub_task_concurrency_title`、`_summary`、entries 3 项；
  - 通知渠道/分组/动作：`bisub_task_channel_progress_name/desc`、`bisub_task_channel_result_name/desc`、`bisub_task_notification_group`、`bisub_action_cancel`（失败结果无 `查看日志` 动作；详情菜单承担日志入口，不保留未用字符串）；
  - 任务/结果标题与文本：`bisub_task_translating_title`（`翻译中 · %1$s` / `Translating · %1$s`）、`bisub_task_proofreading_title`（`校对中 · %1$s` / `Proofreading · %1$s`）、`bisub_task_queued_translation_title`（`排队中 · 翻译 · %1$s` / `Queued · Translation · %1$s`）、`bisub_task_queued_proofread_title`、`bisub_task_queued_wait`（`等待「%1$s」完成 · 第 %2$d 位` / `Waiting for “%1$s” · #%2$d`）、`bisub_task_queued_wait_unknown`、`bisub_task_progress_lines`（`%1$d/%2$d 行 · %3$d%%` / `%1$d/%2$d lines · %3$d%%`）、`bisub_task_progress_retrying`（`正在重试 1 个段…（%1$d/%2$d 行 · %3$d%%）` / `Retrying 1 segment… (%1$d/%2$d lines · %3$d%%)`）、`bisub_task_translation_done_title`、`bisub_task_translation_done_unreviewed_llm`（`未校对 · 可进入详情手动全文校对` / `Unreviewed · open details to proofread`）、`bisub_task_translation_done_unreviewed_free`（`未校对（当前服务不支持全文校对）` / `Unreviewed (not supported by this engine)`）、`bisub_task_translation_done_reviewed`（`已校对` / `Reviewed`）、`bisub_task_auto_proofread_failed_title`（`翻译完成 · 自动校对失败 · %1$s` / `Translation complete · Auto-proofread failed · %1$s`）、`bisub_task_auto_proofread_failed_text`（`自动校对失败：%1$s；已保留译文，未校对` / `Auto-proofread failed: %1$s; translation kept, unreviewed`）、`bisub_task_translation_failed_title`、`bisub_task_proofread_done_title`、`bisub_task_proofread_done_text`（`已校对 · 修改 %1$d 行` / `Reviewed · %1$d lines changed`；0 行 `已校对 · 无改动` / `Reviewed · no changes`）、`bisub_task_proofread_failed_title`、`bisub_task_proofread_failed_text`（`本次已完成的段不会保存；当前译文%1$s；详情见调试日志` / `Completed segments were discarded; translation is %1$s; see debug log`）、`bisub_task_proofread_failed_reviewed`（`仍为已校对` / `still reviewed`）、`bisub_task_proofread_failed_unreviewed`（`仍未校对` / `still unreviewed`）、`bisub_task_cancelled_title`（`已取消 · %1$s` / `Cancelled · %1$s`）、`bisub_task_cancelled_text`（`未保存本次校对；当前译文%1$s` / `Proofread cancelled; translation is %1$s`）、`bisub_task_cancelling_text`（`正在取消…` / `Cancelling…`）、`bisub_task_summary_title`（`字幕任务` / `Subtitle tasks`）、`bisub_task_orphan_cleanup` 无用户文案；
  - 按钮：`bisub_button_idle_action`（`翻译` / `Translate`）、`bisub_button_queued_translation`（`翻译排队…` / `Trans. wait`）、`bisub_button_queued_proofread`（`校对排队…` / `Proof wait`）、`bisub_button_translating_starting`（`翻译中…` / `Trans. …`）、`bisub_button_translating_progress`（`翻译 %1$d%%` / `Trans. %1$d%%`）、`bisub_button_proofreading_starting`（`校对中…` / `Proof…`）、`bisub_button_proofreading_progress`（`校对 %1$d%%` / `Proof %1$d%%`）、`bisub_button_proofreading_retrying`（`校对重试…` / `Retrying…`）、`bisub_button_bilingual_unreviewed`（`双语·未校` / `Bilingual`）、`bisub_button_bilingual_reviewed`（`双语·已校` / `Bilingual ✓`）、`bisub_button_translation_unreviewed`（`译文·未校` / `Trans.`）、`bisub_button_translation_reviewed`（`译文·已校` / `Trans. ✓`）、`bisub_button_failed`（已有 `重试`/`Retry`）；contentDescription 对应字符串（`bisub_button_desc_*`：待翻译、翻译中、校对中、重试中、排队、已校对、未校对、失败等；含 `%` 进度只读百分比）；
  - 失败原因/动作：`bisub_failure_timeout`、`_rate_limited`、`_server`、`_config`、`_truncated`、`_empty`、`_parse`、`_src`、`_cache_io`、`_network`、`_cancelled`、`_unknown`（中文/英文最终值见 §2.3）；
  - Toast：`bisub_toast_translate_failed_reason`（`翻译失败：%1$s` / `Translation failed: %1$s`）、`bisub_toast_proofread_failed_reason`（`全文校对失败：%1$s；%2$s` / `Proofread failed: %1$s; %2$s`）、`bisub_toast_proofread_kept_reviewed`/`_unreviewed`、`bisub_toast_auto_proofread_failed_reason`（`自动校对失败：%1$s；已保留译文，未校` / `Auto-proofread failed: %1$s; translation kept, unreviewed`）、`bisub_toast_cancelled`（`已取消，未保存` / `Cancelled; nothing was saved`）、`bisub_toast_notifications_disabled`（`通知权限未开启，任务仍会运行，可在对应视频详情页查看状态` / `Notifications are off; tasks will still run; check status on the video page`）；
  - 取消确认：`bisub_cancel_queued_title`（`取消排队任务` / `Cancel queued task`）、`bisub_cancel_queued_message`（`取消排队中的%1$s任务？` / `Cancel the queued %1$s task?`）、`bisub_cancel_proofread_title`（`取消全文校对` / `Cancel full-text proofread`）、`bisub_cancel_proofread_message`（`取消本次校对？已完成的段不会保存；当前译文保留。` / `Cancel this proofread? Completed segments will not be saved; the current translation is kept.`）、`bisub_cancel_confirm_ok`（`取消任务` / `Cancel task`）；
  - 菜单/日志：`bisub_option_current_format` 改为 `• %1$s`；`bisub_menu_last_translation_failed`（`上次翻译失败：%1$s` / `Last translation failed: %1$s`）、`bisub_menu_last_proofread_failed`（`上次校对失败：%1$s` / `Last proofread failed: %1$s`）、`bisub_menu_view_debug_log`（`查看调试日志` / `View debug log`）；`bisub_debug_log_summary` 更新为翻译与全文校对失败详情。
- **修改既有文案**：`bisub_proofread_confirm_message` / `bisub_proofread_again_message` 的「最长约 10 分钟」同步改为 `最长约 10–30 分钟（视字幕长度）` / `up to ~10–30 minutes depending on subtitle length`（两 locale）；`bisub_debug_log_summary` 更新为翻译与全文校对失败详情；`bisub_option_current_format` 改 `• %1$s`。
- **英文文案验收**：Task 4/5 必须把上表英文值与中文同时落库，并通过 `strings.xml` 占位符/长度静态检查；UX 复评按 §2 的英文示例核对，不接受只有中文最终文案。

**文件清单**

| 文件 | 职责 |
|---|---|
| `bisub/BisubFailure.java`（新） | 失败模型/类型（含 CANCELLED）/窗口与尝试信息；Android-free |
| `bisub/BisubTaskQueue.java`（新） | 跨视频串行/并行 + 同 cacheKey 串行 + 排队位置/取消纯队列；Android-free |
| `bisub/BisubTaskNotifications.java`（新） | 渠道、进度/排队/结果/摘要通知、PendingIntent、节流、active ID 记录、orphan 清理 |
| `bisub/BisubTaskService.java`（新） | dataSync 前台服务，承载 ongoing 摘要并保活 |
| `bisub/BisubTaskActionReceiver.java`（新） | 通知取消/deleteIntent 广播 → manager/通知摘要 |
| `bisub/BisubFailureFormatter.java`（新） | `Context` 下把 `BisubFailure` 格式化为短原因/下一步 |
| `bisub/BisubLogDialog.java`（新） | 可复用调试日志对话框（设置页 + 详情菜单失败项） |
| `bisub/BisubProofreadLogic.java` | 窗口常量调整为 30/3000/6000/10；守卫/快照/译注不变；测试更新 |
| `bisub/SubtitleTranslator.java` | 校对 prompt（repairHint）、容错解析、超时公式、失败异常/分类、`executeChat` 超时重载 |
| `bisub/BisubManager.java` | 任务队列/记录/进度/失败/已校对/自动校对 stage、取消、仅重试失败窗口与二分、通知/服务钩子、失败持久化、listener 契约 |
| `bisub/BisubUiState.java` | 新按钮状态/queued kind/retrying/cancelled/reviewed/resolve/percent |
| `bisub/BisubDetailController.java` | 新状态/进度/已校对/失败原因 Toast/权限门/uiVisible/失败菜单与日志/重放缓存 |
| `bisub/BisubPrefs.java` | `getTaskConcurrency`（默认 1）、`bisub_notification_permission_asked`、`bisub_active_notification_ids` 常量/读写 |
| `fragments/detail/VideoDetailFragment.java` | ActivityResult 通知权限门、`uiVisible` 注入 controller |
| `settings/BisubSettingsFragment.java` | 任务并发变更 → `BisubManager.refreshTaskConcurrency`；调试日志改用 `BisubLogDialog` |
| `AndroidManifest.xml` | 注册 `BisubTaskService` + `BisubTaskActionReceiver`（exported=false） |
| `res/layout/fragment_video_detail.xml`、`res/layout-large-land/fragment_video_detail.xml` | bisub 按钮 `app:autoSize*` / maxLines / ellipsize |
| `res/xml/bisub_settings.xml`、`res/values/settings_keys.xml`、两套 `res/values*/strings.xml` | 设置项/新文案（中英） |
| `app/src/test/java/.../bisub/{BisubFailureTest,BisubTaskQueueTest,BisubUiStateTest,BisubProofreadLogicTest,SubtitleTranslatorTest}.java` | 纯 JVM 测试 |
| `README.md`、`docs/ARCHITECTURE.md`、本计划 | 功能/限制/任务通知/取消范围/补丁计数 86 |
| `patches/`（生成） | 新补丁 82–86（共 86；`patches-extractor/` 4 个不动） |

## 4. 测试与验收矩阵

### 4.1 JVM 自动测试（CI：`testDebugUnitTest --tests "org.schabi.newpipe.bisub.*"`）

| 测试 | 覆盖 |
|---|---|
| `BisubTaskQueueTest`（新） | maxConcurrent=1/2/3；FIFO；同 cacheKey 即使并行也串行；duplicate；`onFinished` 补位；`setMaxConcurrent` 提前启动；`cancelQueued`（队首/中间/不存在）与补位；`queuedPosition`；队列/活跃快照；非法并发夹紧 |
| `BisubFailureTest`（新） | 字段/静态工厂；kind/detail/window/attempt/httpCode/failedWindows；`CANCELLED`；rawExcerpt 截断 ≤1200；空值安全 |
| `BisubUiStateTest`（扩） | `resolveButton` 新矩阵（queued 翻译/校对、done reviewed/unreviewed、failed、proofreading 覆盖 auto）；`ButtonFlags` queued(proofread)→starting→progress→finished、queued→proofread、retrying 置位/清空、cancelled 清空、失败→重试、attach reset、`percent` 0/负/超 100/大数；旧测试迁移 |
| `BisubProofreadLogicTest`（更新） | 新窗口常量：30 行→1 窗；61 行→3 窗（30/30/1）；1200 短行→40 窗且每窗 ≤30 行/≤3000 字；长行多窗；上下文/首行/每行一次；30 行且 ≤6000 字单窗、31 行或 >6000 字多窗；首行 >3000 字仍必进首窗；`splitWindow(window,maxLines)` 偏移/上下文封顶/首尾/单行与右子窗索引合并；守卫/快照/译注回归 |
| `SubtitleTranslatorTest`（扩） | 新 prompt（规则 4/7 + 无 prose + src 精确 + 空 r 说明 + repairHint + 0 改动 `{"t":[]}`）；`proofreadReadTimeoutSeconds`（1/30/60/120 行）；容错解析：prose/围栏/围栏后文本、多候选对象优选、别名、数字字符串 i、src 精确/归一化匹配（空白/引号/破折号/省略号）、空 r 跳过、全空 r → 空 Map、`{"t":[]}`；拒绝：空/缺 t/顶层数组/缺 i/非整数/0/负/越界/重复/缺 src/不匹配/非字符串 r/缺 r/0-based 错位；`rawExcerpt` 截断；`ProofreadParseException` kind 映射 |
| `VttParserTest`（保持） | 现有 6 项回归 |
| 资源/静态检查 | 全部 XML parse；新字符串两 locale 齐全/占位符一致；`R.string` 引用存在；`• %1$s` 当前项；英文值存在；`git diff --check` |

> 不新增 Robolectric/Mockito；Service/Notification/权限/真实网络走静态审查 + CI 编译 + 真机 smoke（§4.2）。纯逻辑（队列/失败/状态/解析/进度/超时）必须不加载 `BisubManager` 的 Android 静态初始化。

### 4.2 手工 smoke（需真机；真机与真实 LLM 由用户在验收时执行）

**必测（失败即不发布）**：1、2、3、4、5、6、7、8、9、10、11、12、13、14。

1. **失败视频复测**：同一视频《Understanding Harmonic Drives》同一 LLM profile → 全文校对；按完成顺序、按已成功行数推进（每 30 行段完成约前进 10%，不再因某段阻塞而停在 20%）；通知 `校对中 · 60/300 行 · 20%`；完成后 `校对完成 · 已校对 · 修改 N 行`（0 行显示 `无改动`），按钮 `双语·已校/译文·已校`，菜单显示已校对；若失败：Toast 短原因不可被截断、通知 BigText 有原因+下一步、菜单有失败项/查看日志、原译文与旧 `.reviewed` 不变。
2. **失败注入（必测）**：分别制造超时（断网/慢响应）、429/5xx、400（错 key/模型）、截断、空响应、prose/缺 src/错位/空 r、缓存写失败（可选）；确认：解析失败先修复/二分，失败窗口单独重试（按钮 `校对重试…`/通知 `正在重试 1 个段…`），最终失败原子回退、原因分类正确、`src` 归一化可接受、错位/0-based 仍拒绝；**后台失败**与**通知权限拒绝时失败**也能在返回详情后通过菜单失败项/日志看到原因；Toast 只在详情页前台弹出。
3. **失败后进度/状态**：校对到 80% 后失败 → 进度不得显示 100% 成功；Toast/通知明确「已完成的段不会保存；当前译文仍未校/仍为已校」；按钮回到 `双语·未校`（或已校）/`译文·未校`；旧 `.reviewed` 保持；重试会重跑全部段（或在同轮只重试失败段）；菜单显示上次失败原因。
4. **通知栏 + 后台**：开始翻译后切后台/锁屏；通知进度持续；自动校对阶段同一通知切 `校对中`；完成结果通知；失败结果通知 `setAutoCancel(false)` 可再次点开；点击结果/失败通知打开该视频详情；摘要 `字幕任务` 实时反映活跃/排队/结果；点开结果/清除子通知后摘要刷新，全部清除后摘要消失；新进程启动不残留上次的「校对中/排队中」通知。
5. **权限**：Android 13+ 首次点击弹通知权限；允许→通知正常；拒绝→任务仍运行、Toast 一次 `通知权限未开启…可在对应视频详情页查看状态`、无崩溃、返回详情可见状态/失败项；记录已询问，不反复弹；系统设置关闭通知后任务仍完成；低于 13 无权限弹窗。
6. **跨视频并行（2/3）**：视频 A 翻译/校对中启动视频 B 翻译；两条进度通知同时更新；按钮各自显示状态；摘要列出两条；结果通知各自保留；成功结果静音（不响铃），失败结果最多两次提醒；点击分别打开对应视频。
7. **跨视频串行（默认 1）**：A 翻译中启动 B → B 按钮 `翻译排队…` + 通知 `排队中 · 翻译 · B` / `等待「A」完成 · 第 1 位`（无不确定进度条）；A 完成结果通知 → B 自动开始进度通知；A 的自动校对占 A 槽，B 继续等待；FIFO；同视频翻译/校对不并发。
8. **取消（必测）**：排队中的翻译/校对：通知点 `取消` 或**点击按钮**（`翻译排队…/校对排队…`）弹确认 → 取消后通知消失/变 `已取消`、按钮回到 `翻译`/`DONE`、队列补位；运行中手动校对：通知点 `取消` 或**点击按钮**（`校对 xx%`）弹确认 → 通知 `正在取消…` → `已取消 · 未保存本次校对`、按钮回到 `DONE`、缓存/旧 `.reviewed` 不变；通知权限被拒绝时仍可通过按钮取消；翻译/自动校对运行中无取消入口；取消后队列继续。
9. **持久失败入口**：后台/通知被清/权限拒绝时失败后回到详情页 → 菜单显示 `上次校对失败：<短原因>` + `查看调试日志`；点击日志打开 `BisubLogDialog`，可复制/清空/关闭；设置页调试日志复用；`last-failure.txt` 有窗号/尝试/HTTP/解析原因/raw 片段，不含 API key/Authorization/prompt 全文；`bisub_debug_log_summary` 文案更新。
10. **按钮状态/英文/窄屏**：未翻译→`翻译`/`Translate`；翻译中→`翻译 xx%`/`Trans. xx%`；自动校对→`校对 xx%`/`Proof xx%`；重试中→`校对重试…`/`Retrying…`；完成未校对→`双语·未校`/`Bilingual`；已校对→`双语·已校`/`Bilingual ✓`；只显示译文→`译文·未校/已校`/`Trans.`/`Trans. ✓`；失败→`重试`/`Retry`；英文 + 320dp 宽 + 130% 字体缩放无裁剪/换行；菜单当前项 `•`；切换视频/旋转/重进详情页状态重放正确、不弹重放 Toast、不误切轨。
11. **菜单/失败项与日志**：四项菜单顺序、`•` 当前项、已校对项、失败摘要项与查看日志；取消/点外/返回清 `optionsDialogShowing/busy`；重译确认含自动校对提示。
12. **自动校对 + 队列**：开启自动校对后新翻译：通知/按钮切 `校对中`；成功→`已校`/`翻译完成 · 已校对`；失败→初译保留、`未校`、`翻译完成 · 自动校对失败` 通知 + auto-failed Toast；关闭后无校对阶段、结果未校对；A 自动校对期间 B 排队/并行行为符合设置；A 自动校对占 A 槽。
13. **免费/传统引擎**：翻译可用、无校对阶段；菜单选择全文校对提示仅 LLM；通知 `翻译完成 · 未校对（当前服务不支持全文校对）`；按钮 `未校`。
14. **同视频守卫 + 强制停止**：翻译/校对/排队中删除缓存、重译、切 profile → 被拒绝且缓存/profile 不变；强制停止应用/进程后重进：无残留「校对中/排队中」通知，按钮回到实际缓存状态（已校/未校/翻译/重试），任务不续跑（非目标）且可重新开始。
15. **旧缓存/长视频**：bypipe-5 缓存（无/空 `.reviewed`）手动校对成功写 `.reviewed`；重译/删除/不完整清理同步清 `.reviewed`；≥600 行多窗/拆分/失败窗重试偏移合并正确；最终行数/时间轴不变；单段超时拆分后成功；预算耗尽 `请求超时` 原因；通知/按钮不误标已校。
16. **并发设置运行中修改**：串行 1→并行 2：排队 B 立即开始、通知/按钮更新；并行 2→串行 1：不打断运行中任务，新入队等待；设置 summary 与文案一致。
17. **异常回放**：翻译失败后重进详情页显示 `重试`（无 Toast）；校对失败后重进显示已/未校状态（无 Toast）；旧 attach 排队回调被 generation 丢弃。

### 4.3 静态/产物与门禁

- 本地/CI：`:app:compileDebugJavaWithJavac`/Kotlin 编译通过；`testDebugUnitTest --tests 'org.schabi.newpipe.bisub.*'` 全绿；`git diff --check`；全部 XML parse；新字符串 default+zh-rCN 齐全（含英文最终值）；`BisubManager`/Service/Receiver/Notification 静态审查（无 Context 泄漏、无主线程 VTT 解析、无未注册 Service/Receiver、FGS 类型/权限正确、PendingIntent 显式且 mutable 正确、通知 ID/组/摘要/取消动作/deleteIntent 正确）。
- 补丁：`bypipe-rebase` 追加 0084–0088 五个提交；`git format-patch` 生成 86 个；干净 `994c63d` + 86 patches `git am` 成功且树一致；`patches-extractor/` 4 个不变。
- 独立 code review（技术 + UX/功能）→ 修复 → 复评 PASS；APK 静态检查（包名/版本/签名/关键类/新资源/Service/Receiver 声明/权限/MainActivity 无 `configChanges`）；真机 + 真实 LLM 校对成功（失败视频）；未验证项明确列出。
- **发布门禁**：`bypipe-6` 合并/发布需用户另行明确授权；合并前检查无 queued/in-progress schedule；合并后立即 dispatch `publish_release=true` 并取消失控 schedule；发布说明包含校对修复、通知栏任务、跨视频并发/串行、取消范围、已知限制（翻译/自动校对不可取消、无进程恢复、无部分校对、跨段译注去重限制等）。

## 5. 任务分解

> 环境：`/root/Projects/.cache/sync-571/PipePipeClient`（`bypipe-rebase`）追加 0084–0088；本地 JDK25/Android SDK/Gradle 临时缓存可用（见上一版执行记录）；每任务 TDD/静态检查，提交后由分支 CI 验证。补丁总数目标 86。

### Task 1：纯模型（失败/任务队列/按钮状态/进度）与测试

**交付物：** `BisubFailure`、`BisubTaskQueue`、`BisubUiState` 扩展及纯 JVM 测试；无 Android 依赖。

**文件：** `BisubFailure.java`（新）、`BisubTaskQueue.java`（新）、`BisubUiState.java`、`BisubFailureTest.java`（新）、`BisubTaskQueueTest.java`（新）、`BisubUiStateTest.java`。

**步骤：**
- [ ] 写 `BisubFailureTest`/`BisubTaskQueueTest`/扩展 `BisubUiStateTest`（先失败）。
- [ ] 实现 `BisubFailure`（枚举含 `CANCELLED`/字段/静态工厂/rawExcerpt 截断/空安全）。
- [ ] 实现 `BisubTaskQueue`（max 1..3、FIFO、同 cacheKey 串行、duplicate、onFinished/setMaxConcurrent 补位、`cancelQueued`/`queuedPosition`、快照）。
- [ ] 扩展 `BisubUiState`：新枚举/优先级/queued(proofread)/onQueued(boolean)/retrying/setRetrying/onCancelled/清空/percent/reviewed resolve；旧测试迁移。
- [ ] 本地 JVM 测试与 `git diff --check`；提交 `0084: Add task queue, failure and button-state models`。
- [ ] 验收：新增纯测试全绿；不加载 `BisubManager`/Android。

### Task 2：校对容错解析、修复提示、重试/二分与失败分类

**交付物：** 真实模型响应可容错解析；解析/超时/截断失败有修复/拆分；失败原因结构化并携带窗号/尝试/HTTP；翻译失败同样分类；`ReviewJob`/`runProofread` 按完成顺序行进度、仅重试失败窗口。

**文件：** `BisubProofreadLogic.java`、`SubtitleTranslator.java`、`BisubManager.java`、`SubtitleTranslatorTest.java`、`BisubProofreadLogicTest.java`。

**步骤：**
- [ ] 写失败测试：窗口新常量（30/3000/6000/10；61→3 窗、1200→40 窗等）；`proofreadReadTimeoutSeconds`（30 行→120s）；repair prompt；容错解析（§3.2.3 全部）；失败异常 kind/rawExcerpt；现有严格解析/窗口测试按新契约更新（保留拒绝项）。
- [ ] `BisubProofreadLogic`：`WINDOW_LINES=30`、`WINDOW_CHARS=3000`、`SINGLE_MAX_CHARS=6000`、`CONTEXT_LINES=10`（其余守卫常量不变）；测试更新。
- [ ] `SubtitleTranslator`：`executeChat` 超时重载；校对超时公式；`buildProofreadPrompt(..., repairHint)`；`parseProofreadChanges` 容错提取/多候选/别名/数字字符串 i/src 归一化/空 r 跳过/`ProofreadParseException`；失败分类 helper。
- [ ] `BisubManager`：`PROOFREAD_MAX_CONCURRENCY=3`；`ReviewJob` 按 §3.2.4 分类重试/二分/fallback(≤15 行)/取消检查；`runProofread` 改 `CompletionService` 完成顺序 + 行进度 + 仅失败窗口重试 + `onProofreadRetrying`；`ProofreadOutcome` 携带 `cancelled`/failure/failedWindows/totalLines；`proofreadTarget`/自动 hook/翻译 worker 接入 failure 记录与 `persistLastFailure`；本任务只落 failure 数据，`BisubFailureFormatter`（Android 文案格式化）在 Task 4 实现。
- [ ] 本地纯测试 + 编译；提交 `0085: Harden proofread parsing, retries and failure reporting`。
- [ ] 验收：`SubtitleTranslatorTest`/`BisubProofreadLogicTest` 全绿；静态审查：失败不写盘、旧 `.reviewed` 不动、无 0-based 回退、源码片段不泄密。

### Task 3：任务队列/状态/已校对/进度接入 `BisubManager` + 配置

**交付物：** `BisubManager` 用 `BisubTaskQueue` 统一翻译/校对调度、任务记录/快照、排队/启动/完成/重放、自动校对 stage、守卫与已校对状态；`BisubUiState` 所需数据；`BisubPrefs.getTaskConcurrency` 与 key。

**文件：** `BisubManager.java`、`BisubPrefs.java`、`settings_keys.xml`（新增 key/arrays；设置页 UI/文案可在 Task 4 加入）、`BisubUiStateTest`/`BisubTaskQueueTest` 如需补测。

**步骤：**
- [ ] 写/更新纯测试（队列与进度 helper；若 manager 抽纯 helper 则补测）。
- [ ] `BisubManager`：`TASKS`/`TaskRecord`/`TaskSnapshot`/`QUEUE`（`WORKER` 3 线程）；替换 `IN_FLIGHT`/`REVIEW_IN_FLIGHT` 调度；`onQueued(boolean proofread)`/`onProofreadRetrying`/`onCancelled`/`onAutoProofreadFinished`/带 failure 回调；`attachButton`/`registerListener` 快照重放（含排队位置/阻塞标题、失败状态重放、无 Toast）；`startTranslation/startProofread/startTranslationWithProfile` 入队/join/守卫；`delete*`/`prune` 防 active/queued；`cancelTask`（排队取消 + 手动校对协作取消）；自动校对 stage + `reviewFailure` + `onAutoProofreadFinished`；终态清理/仅失败窗口重试后的结果；`RESULT_LIMIT` + `getLastFailure(info)`；`isProofread`/`hasCompletedTranslation`/`isProofreading`（含 queued/auto）；`getTaskConcurrency` 1..3 默认 1；`refreshTaskConcurrency`。
- [ ] `BisubPrefs.getTaskConcurrency`（默认 1）+ `settings_keys.xml` key/arrays（`bisub_task_concurrency_key`、`bisub_task_concurrency_entries/values`）；先不加 settings UI/字符串（Task 4 加）。
- [ ] 本地编译/纯测试；提交 `0086: Queue subtitle tasks with unified progress and review state`。
- [ ] 验收：编译通过；纯测试全绿；静态审查队列/串行/重放/守卫/无竞态回退；`isProofreading` 覆盖自动校对。

### Task 4：前台服务、通知栏、权限门与任务并发设置

**交付物：** 通知栏进度/排队/结果/摘要、前台服务保活、权限请求、设置项与文案。

**文件：** `BisubTaskNotifications.java`（新）、`BisubTaskService.java`（新）、`BisubTaskActionReceiver.java`（新）、`BisubLogDialog.java`（新）、`BisubFailureFormatter.java`（新）、`AndroidManifest.xml`、`BisubManager.java`（通知/服务钩子）、`BisubSettingsFragment.java`（任务并发变更回调 + 日志对话框改用 `BisubLogDialog`）、`settings_keys.xml`/`bisub_settings.xml`、两套 `strings.xml`、`BisubPrefs.java`。

**步骤：**
- [ ] 写 `BisubFailureFormatter` + 全部失败原因/通知/取消/按钮/设置/菜单/日志文案（**英文 + 中文最终值**）；XML parse/占位符/英文值核对。
- [ ] 实现 `BisubTaskNotifications`（渠道、进度/排队/结果/摘要、ID/group/节流、PendingIntent→RouterActivity、取消/deleteIntent、权限检查、active ID 记录/orphan 清理、失败 `setAutoCancel(false)`、摘要 LOW 渠道/onlyAlertOnce/GROUP_ALERT_CHILDREN、成功静音/失败保留）；`BisubTaskService`（startForeground/stop/detach/START_NOT_STICKY/降级 catch）；`BisubTaskActionReceiver`；manifest 注册。
- [ ] `BisubManager` 在入队/启动/进度/重试/终态/取消/清空时更新通知与服务；失败结果/自动校对失败/取消结果接入；队列位置/阻塞标题接入。
- [ ] 设置页 `ListPreference`（默认 1）+ `bisub_task_concurrency` 中英文案 + 变更回调；权限门接口/`NotificationPermissionGate`（Task 5 接 controller）；`BisubPrefs` 权限已询问标记/active ID 读写。
- [ ] `BisubLogDialog` 抽取并接入设置页。
- [ ] 编译/资源检查；提交 `0087: Add foreground task notifications and concurrency settings`。
- [ ] 验收：CI 编译/单测；静态审查 Service/Receiver/通知/权限/ID/组/点击/取消/摘要/降级路径；真机 smoke 由 Task 6 验证。

### Task 5：详情页按钮/进度/已校对/失败原因与权限接线

**交付物：** 按钮状态/文案/进度/已校对；失败原因 Toast；权限门接入；布局 autoSize；菜单/重译守卫与测试。

**文件：** `BisubDetailController.java`、`VideoDetailFragment.java`、两份 `fragment_video_detail.xml`、`BisubUiState.java`（如需 helper）、两套 `strings.xml`、`BisubUiStateTest.java`。

**步骤：**
- [ ] 更新 `BisubUiState`/测试（若 Task 1 已定稿则补边界）。
- [ ] `BisubDetailController`：`hasTranslation/reviewed` 缓存刷新；新 `ButtonState` 文案（`翻译`/`Trans.`、`翻译排队…`/`校对排队…`、`校对重试…`、`双语·未校/已校`/`Bilingual ✓`、`译文·未校/已校`/`Trans.`/`Trans. ✓` 等）启用/可见/contentDescription；**QUEUED/手动 PROOFREADING 点击弹取消确认 → `manager.cancelTask`（通知权限关闭也可取消）**；`onQueued(proofread)`/`onProofreadRetrying`/`onCancelled`/带 failure 回调/`onAutoProofreadFinished` 顺序/attach 重放不弹 Toast；**权限门把「删除缓存 + 启动」作为同一个 Runnable**（重译时删除前重查 alive/currentInfo/busy，禁止权限询问前先删）；`uiVisible` 门控 Toast；失败 Toast 用 `BisubFailureFormatter`；菜单 `•` 当前项 + 失败摘要项 + `查看调试日志`；重译/删除返回值与守卫。
- [ ] 两份布局 bisub 按钮 **AppCompat `app:autoSize*`**(9–12sp)/maxLines/ellipsize；移除两行/徽章备选；`VideoDetailFragment` 注册权限 launcher、注入 gate 与 `this::isResumed`。
- [ ] 本地编译/纯测试/资源检查；提交 `0088: Show task progress, review state and failure reasons on detail button`。
- [ ] 验收：CI 编译/全单测；静态检查状态表/回调/重放/无 caption key 写入；英文/320dp/130% 文案核对；真机 smoke 待 Task 6。

### Task 6：补丁、文档、CI、独立 review、APK 与真机验收

**交付物：** 86 个补丁、文档更新、分支 CI 绿、独立 review PASS、APK 静态检查、真机/真实 LLM 校对验证记录；发布门禁（不自动发 bypipe-6）。

**步骤：**
- [x] 确认 `bypipe-rebase` 0084–0088；`git format-patch --start-number=1 994c63d..HEAD -o new-client-patches`（86）；替换 `patches/`；干净 `994c63d` + 86 patches `git am` 成功且树一致（`0d2b1581…`）；`patches-extractor/` 4 个不变。
- [x] 更新 `README.md`（通知栏任务、跨视频并发/串行、取消范围、按钮进度/已校对、校对可靠性/失败原因/日志入口、默认并发 1、限制）、`docs/ARCHITECTURE.md`（任务队列/服务/通知/解析重试/进度/失败模型/补丁 86/文件索引、发布记录与 CI 描述）与本计划执行记录。
- [x] 提交 patches/docs 到功能分支；push 触发 CI validation；修复编译/单测/资源错误直至全绿（push run `52705557054`、PR run `52705562708` 均 success）。
- [x] 独立 code review（技术：解析安全/并发/FGS/权限/状态机；UX/功能：按钮文案、英文/窄屏、通知内容、失败原因、取消/队列、跨视频场景）→ 修复 → 复评 PASS；记录进本计划 §9。
- [x] 下载 validation APK 静态检查（包名 `com.bypipe.app`/版本 `5.7.1-ByPipe6`/签名 `8B:53:F9:…:9E:05`/关键类/新资源/Service+Receiver/权限/MainActivity 无 configChanges）；记录见 §11。
- [ ] 真机验收：按 §4.2 smoke 1–17，**必测项 1、2、3、4、5、6、7、8、9、10、11、12、13、14**；**必须用触发失败的同一视频/真实 LLM 复测校对**；失败注入必须能显示原因并保持旧缓存；若失败视频仍失败，读取失败原因与日志回到 Task 2 修复（可能需要追加提交/重跑 CI），不得带病发布。**（未执行：本环境无真机/真实 LLM；已在 §12 与最终汇报中明确列为未验证项）**
- [x] 更新本计划执行记录/checkboxes；向用户汇报证据、未验证项；用户已批准发布 `bypipe-6`，按 Task 7 执行。

### Task 7（需另行授权）：合并与发布 `bypipe-6`

- [x] 用户明确批准后：PR 合并（web-flow 签名，merge `d4b503e`，`verification.verified=true`）→ 立即 dispatch `publish_release=true`（run `52707607461` success）→ 验证 release/tag/APK/签名/`.upstream-state`（tag `bypipe-6` → `d4b503e`；4 ABI APK；`patch_hash=a8f77e9f…`）→ 更新 release notes（校对修复、通知栏任务、跨视频并发/串行、已知限制）→ 更新计划记录。
- 未授权前不合并 `main`、不发布。

---

## 6. 验收标准与门禁

1. **CI**：功能分支 validation run 全绿（build、APK 签名校验、bisub 单测、artifact 上传）；`publish_release=false`。
2. **补丁**：86 个；干净 `994c63d` + patches = `bypipe-rebase` HEAD 树一致；extractor 4 个不变；无 `patches-extractor` 改动。
3. **测试**：`BisubTaskQueueTest`/`BisubFailureTest`/`BisubUiStateTest`/`SubtitleTranslatorTest`/`BisubProofreadLogicTest`/`VttParserTest` 全绿；XML/字符串/占位符静态检查通过。
4. **独立 review**：技术 + UX/功能两路；无 BLOCKER/MAJOR；MINOR 修复或明确记录；复评 PASS。
5. **真机/真实 LLM**：smoke 1–17 全部执行，**必测项 1、2、3、4、5、6、7、8、9、10、11、12、13、14 必须通过**；失败视频校对成功（100%）且按钮/通知/菜单失败项/日志符合预期；失败注入（含后台/通知权限拒绝）能显示用户可读原因并保持旧缓存/旧 `.reviewed`；若失败视频仍失败，失败原因与日志足以定位且原子回退，回到 Task 2 修复后再验。
6. **APK**：包名 `com.bypipe.app`、版本 `5.7.1-ByPipe6`（或按 tag 推导）、签名证书 `8B:53:F9:…:9E:05`、dex 含 `BisubFailure`/`BisubTaskQueue`/`BisubTaskService`/`BisubTaskNotifications`/`BisubTaskActionReceiver`/`BisubFailureFormatter`/`BisubLogDialog` 及既有类、新资源、Service/Receiver/权限声明、MainActivity 无 `configChanges`；320dp + 130% 字体 + 英文按钮截图已核对。
7. **发布门禁**：未获用户授权不合并/不发布；发布后验证 tag 指向 web-flow 合并提交、release assets、`.upstream-state`、notes 含限制。

---

## 7. 风险与回滚

| 风险 | 缓解 |
|---|---|
| 容错解析放宽后误用错位/错误响应 | `i` 仍严格 1..count 整数；`src` 必填且精确/归一化匹配；不恢复 0-based/位置回退；拒绝项测试保留；`applyReviewChanges` 长度/源语言/译注守卫不变；解析失败走修复/二分/失败，不静默 |
| 修复/二分带来重试成本或更慢 | 仅失败窗口重试/二分，成功窗口不重跑；校对并发 ≤3、30 行窗超时 120s；总预算动态 10–30 分钟（按行数）；重试轮仅一次；失败原因/进度可见；提示成本/不可取消（最长约 10–30 分钟）同步 |
| 前台服务/通知在 Android 13–16 被限制或崩溃 | manifest 已有 `FOREGROUND_SERVICE_DATA_SYNC`/`POST_NOTIFICATIONS`；前台启动时机在用户点击；`startForeground` 5s 内；权限拒绝时任务仍运行且跳过 notify；权限门只请求一次；CI 编译 + 真机 smoke 覆盖 Android 13+ |
| 通知刷屏/耗电/分组错乱 | 进度节流（≥1% 或 ≥500ms）；同任务复用 ID；`setOnlyAlertOnce`；结果 `BigTextStyle`；group summary/group alert children；任务结束 detach 前台但保留结果；不常驻通知 |
| 按钮文案 80dp 裁剪/英文过长/可读性 | autoSize 8–12sp + maxLines=1；中文 6 字以内；英文用 ✓ 约定并在 contentDescription/菜单/通知写明 Reviewed/Unreviewed；UX review 与真机截图验证，必要时改徽章/两行 |
| 任务队列与监听器竞态/重复回调 | 沿用 `LISTENER_LOCK`；队列/任务状态转换与 listener 重放/终态在锁下按快照判定；`onQueued`→`onStarting`/`onProofreadStarting` 不重复；旧 attach generation 丢弃；测试/静态审查覆盖 |
| 通知/服务依赖导致 JVM 测试触发 Android 初始化 | 纯模型/队列/解析/状态全部 Android-free；`BisubTaskNotifications`/Service 不进入测试类；CI 单测只加载纯类 + 现有可加载类 |
| 真机/真实 LLM 仍失败（根因未完全命中） | 失败持久化 + 窗号/尝试/HTTP/解析原因/raw 片段；Task 6 强制失败视频复测；不通过则按日志回 Task 2 迭代，不发布 |
| 自动校对失败语义混淆 | `reviewFailure` 与翻译 `failure` 分离：翻译成功结果通知标 `校对失败/未校对`，按钮未校对；保留初译；手动可重试；旧 `.reviewed` 不动 |
| 串行/并行设置改动影响队列 | 设置只在入队/补位/`setMaxConcurrent` 读取；同 cacheKey 始终串行；正在跑的任务不打断；文档/summary 明示；UI 队列标签 + 通知排队 |
| 英文/窄屏按钮裁剪或语义不清 | IDLE 改动作词 `Translate`，DONE 用 `Bilingual/Translation`，已校 `✓`；菜单当前项改 `•` 避免冲突；AppCompat autoSize 9–12sp + maxLines/ellipsize；英文/320dp/130% 纳入必测 smoke；不做两行（55dp 不可行） |
| 失败原因仍只存在于 Toast/通知，清掉后找不到 | 失败结果通知 `setAutoCancel(false)`；任务记录保留最近失败；四项菜单追加 `上次失败：<短原因>` + 查看调试日志（`BisubLogDialog`）；`last-failure.txt`；后台 Toast 不发，靠通知/菜单 |
| 串行默认/10 分钟任务阻塞队列 | 默认并发 1 避免请求翻倍；排队任务可取消；运行中手动校对可协作取消（不保存、旧缓存不动）；翻译/自动校对运行中不可取消为非目标并明示；队列/取消/位置通知可见 |
| 通知摘要/结果生命周期残留或双响 | 摘要放 LOW 渠道 + `ONLY_ALERT_ONCE` + `GROUP_ALERT_CHILDREN`；成功结果 `setSilent(true)`、失败结果提醒一次；失败 `autoCancel=false`、成功 `autoCancel=true`；deleteIntent 刷新摘要；active 通知 ID 只记录 QUEUED/RUNNING 并在终态移除，新进程只清孤儿 active；摘要无子通知时取消 |
| 取消/失败导致缓存半写或误标已校对 | 校对仍只在 complete 时原子提交；取消不写盘；失败/取消保留原 `.reviewed`；排队取消不触发写盘；取消/失败终态均先清理任务 active/队列再通知；测试/真机注入覆盖 |
| 30 行窗口导致请求数/成本增加 | 仅校对 opt-in；每请求上下文约 10 行，窗口从 60→30 增加约 20–30% 上下文 token；换取失败半径减半/进度粒度/超时风险下降；计划/README 说明；用户可关闭自动校对；并发 ≤3 控制峰值 |
| 合并即触发 schedule 自动发版 | 本计划只到功能分支/CI/真机验收；合并与发布需用户另行授权；授权后合并前查 schedule、合并后立即 dispatch 并取消抢跑 |
| 补丁数/行号漂移 | 每任务一个提交 0084–0088；最后统一 `format-patch`/`git am` 验证；文档补丁计数 86；不手改生成补丁 |

---

## 8. 执行与发布流程（门禁）

1. 本计划经独立技术 + UX/功能 review，修复至 PASS；交用户审阅。
2. 用户明确批准本计划后，才执行 Task 1–6（不改产品代码前不合并/不发布）。
3. 实现分支基于当前 `main`（含 bypipe-5）；在 `bypipe-rebase` 追加 0084–0088；重新生成 86 个 patches；push 功能分支触发 CI validation；独立 review 修复至 PASS；APK 静态检查；真机/真实 LLM 验收（至少失败视频校对成功）。
4. 未获用户另行发布授权前不合并 `main`、不发 `bypipe-6`；授权后按 Task 7：PR 合并（web-flow 签名）→ 立即 dispatch `publish_release=true` → 验证 → 更新 release notes → 记录。
5. 若真机验收暴露新的根因/设计变更（例如按钮文案方案调整、需要部分提交/取消等），先修订本计划并记录，再继续实现；不在执行中静默扩大范围。

---

## 9. 评审记录

### 第一轮（rev.1，2026-12-30）

| Reviewer | 结果 | 关键意见 | 处理 |
|---|---|---|---|
| task-plan-ux（产品/UX） | **BLOCK**（3 BLOCKER、8 MAJOR、4 MINOR、1 NIT） | B1 英文 IDLE 与 DONE-未校同为 `Bilingual`，无法区分，且 `✓` 与菜单当前项冲突；B2 80dp 宽前提错误（实际 ~69.6dp@360、61.6dp@320），长英文/中文进度会裁剪；B3 误用 `android:autoSize*`（minSdk 24），两行/徽章备选在 55dp 不可行；M4 失败原因不持久（autoCancel/attach 无 Toast/按钮回 DONE/菜单无失败项）；M5 失败文案开发术语、Toast 被截断且无下一步；M6 排队标题/文本不可区分、无阻塞标题/位置、不确定进度条误导；M7 60 行窗口仍是 20% 跳变、按钮无重试态；M8 无取消 + 整轮丢弃；M9 免费引擎/自动失败/重校失败文案；M10 通知生命周期/摘要/孤儿；M11 smoke 必测矛盾与缺口；m12 权限拒绝文案；m13 默认并发 2 加重限流；m14 缺英文最终值；m15 并行双响；NIT `无改动`/错字 | 全部采纳：IDLE 改动作词 `翻译/Translate`，DONE 用 `双语/译文`（中文 `未校/已校`，英文 `Bilingual`/`Bilingual ✓`），菜单当前项改 `•`；按实测宽度缩短进度文案（`翻译 xx%`/`校对 xx%`/`Trans. xx%`/`Proof xx%`/`Retrying…`），AppCompat `app:autoSize*` 9–12sp + maxLines/ellipsize，英文+320dp+130% 入必测，删除两行备选；持久失败入口（通知失败 `autoCancel=false`、菜单失败项+`BisubLogDialog`、`last-failure.txt`、仅前台可见 Toast）；用户文案两层（短原因+下一步，英文/中文最终值）、开发详情进日志；排队标题含视频与类型、阻塞标题/位置、去掉不确定进度条、按钮 `翻译排队…/校对排队…`；窗口改 30 行/3000 字/单窗 6000/上下文 10，按已成功行/完成顺序进度，新增 `校对重试…/Retrying…`；取消范围加入排队任务取消 + 运行中手动校对协作取消（不保存、旧缓存不动、通知动作/Receiver），翻译/自动校对不可取消明示；免费/自动/重校失败文案细分；摘要 LOW + `GROUP_ALERT_CHILDREN` + 成功静音 + active ID 只记 QUEUED/RUNNING + 孤儿清理；smoke 重写 1–17 并明确必测；默认并发改 1；英文最终值进 §3.6；双响改为成功静音、失败最多一次 |
| task-plan-tech（技术） | **无 BLOCKER；10 MAJOR、6 MINOR、2 NIT** | M1 Request/TaskRecord/CacheTarget 缺 `videoUrl` 无法打开视频；M2 自动校 `.reviewed` 与 `.done` 间隙 `isDone` 误删；M3 5xx/408 被归为 `RATE_LIMITED`，`SERVER_ERROR` 不可达；M4 fallback 重试限流/配置失败；M5 fallback 子窗偏移/上下文未定义；M6 10 分钟预算与 30 行窗口/重试不一致；M7 `confirmRetranslate` 在权限门前删缓存；M8 `ButtonListener` 契约不完整；M9 `GROUP_ALERT_SUMMARY` 静音结果；M10 终态顺序不明确；m 缺 `r` 跳过、active ID 生命周期、通知 ID 冲突、队列不变量/FIFO、自动校对 join、`getLastFailure` 排除取消、duplicate、`refreshCacheState` 双解析；NIT 校对 prompt 译注是规则 4、首行超 3000 测试 | 全部采纳：`Request/TaskRecord/Snapshot/CacheTarget` 增加 `videoUrl`；`isDone` 孤儿清理改 `!isProofreading(target)`，attach/自动校对 stage 不调 `isDone`，新增 `readCacheState` 单次解析；HTTP 码分类（429→RATE_LIMITED、408→TIMEOUT、5xx→SERVER_ERROR、4xx→CONFIG_REJECTED）；`shouldFallback(kind)` 排除 RATE_LIMITED/CONFIG_REJECTED/CANCELLED；新增纯 `BisubProofreadLogic.splitWindow(window,maxLines)` 统一二分/fallback 的偏移+上下文并补测试；预算改 `clamp(10min+(lines/100)×60s,10–30min)` 且确认文案改 10–30 分钟；`confirmRetranslate` 的删除+启动整体包进权限门并重查；完整声明 `onQueued(boolean)/onProofreadRetrying(boolean)/onCancelled(boolean)` 与调用顺序；分组改 `GROUP_ALERT_CHILDREN` + 成功静音；终态在一个 `LISTENER_LOCK` 临界区完成 record→QUEUE→listeners→快照/回调，锁外启动后续任务；缺/`null` `r` 跳过；active ID 仅 QUEUED/RUNNING；通知 ID 持久化映射；队列不变量/FIFO 入队澄清；自动校对 join 重放；`getLastFailure` 排除 CANCELLED；duplicate 重放；30 行/3000 字/首行溢出测试；校对 prompt 规则 4 表述修正 |

### 第二轮（rev.2，2026-12-30）

| Reviewer | 结果 | 关键意见 | 处理 |
|---|---|---|---|
| task-plan-tech（技术） | **PASS**（无 BLOCKER/MAJOR） | 初评 10 MAJOR/6 MINOR/2 NIT 全部落入正文；复评仅剩 2 处正文与 §9 不同步：①`confirmRetranslate` 的 `deleteTranslationCache + startTranslationWithProfile` 未在 §3.5/Task 5 明确同 gated Runnable；②固定 `PROOFREAD_BUDGET_MS=10min` 残留；另 3 处小项（翻译路径 HTTP 分类、fallback 偏移 helper 正文、§7 预算行） | 全部修复：§3.2.1 只保留动态 `proofreadBudgetMs(totalLines)`；§3.2.4 正文加入 `splitWindow` 偏移/上下文/合并规则；§3.2.5 翻译分类改 HTTP-aware 并引用 `shouldFallback`；§3.5 点击流程与 Task 5 明确删除+启动同一 gated Runnable、删前重查、禁止权限询问前删除；§7 预算行改动态 10–30 分钟/30 行窗 120s。复评 **PASS** |
| task-plan-ux（产品/UX） | **PASS**（无 BLOCKER/MAJOR） | 初评 3 BLOCKER/8 MAJOR/4 MINOR/1 NIT；复评剩 2 MAJOR：①3 个英文标签在 320dp+130% 下裁剪（`Translation ✓`/`Trans. queued`/`Proof queued`）；②§1.4 非目标与取消范围矛盾、smoke 8 未列必测；另 3 小项（通知关闭时无法取消、`bisub_action_view_log` 未用、smoke 6 双响措辞） | 全部修复：英文改 `Trans.`/`Trans. ✓`、`Trans. wait`/`Proof wait` 并记录 61.6dp 实测；smoke 10/§10#2 同步；非目标只排除运行中翻译/自动校对取消；取消增加按钮点击确认（`canCancelTask`）并在通知权限关闭时可用；smoke 8 进必测 1–14；删除未用 `bisub_action_view_log`；smoke 6 改「成功静音、失败最多两次」。复评 **PASS**（仅保留非阻塞说明：重试子状态不可点取消，通知可用时仍可取消） |

### 第三轮（实现阶段，2026-12-30）

| Reviewer | 结果 | 关键意见 | 处理 |
|---|---|---|---|
| impl-tech（实现技术） | 初评无 BLOCKER（6 MAJOR、9 MINOR、3 NIT）；复评发现 1 新 MAJOR + 残留 MINOR；二次复评 **PASS**（无 BLOCKER/MAJOR，仅 2 条非阻塞备注） | 初评：解析 seen-set/围栏数组/归一化 src 校验、控制器 attach 读 VTT 与删除/启动失败刷新、忙提示、ReviewJob abort 原因、FGS 锁与 stop/孤儿清理、通知 ID 清理、失败持久化与成功清除、摘要排序/销毁等；复评新增：`BisubTaskService.onCreate` 调 `cleanupOrphans` 会误删 manager 已发出的首个任务通知（MAJOR）；失败日志缺 window/attempt/http/raw；abort 聚合仍取最小窗号（网络错误掩盖配置拒绝）；prose+围栏顶层数组仍被接受；ID map 泄漏（核实 result 通知已有 deleteIntent，autoCancel 会触发 onDismissed，仅保留 prune/wrap 非阻塞） | 全部修复：移除 service onCreate 清理（manager 构造器唯一负责）；`cancelNotification` 先取 ID 再删映射；`attach` 同步清 `hasTranslation`/`reviewed`；失败日志统一 `failureLogDetail`（kind/detail/window/count/failedWindows/attempt/http/raw），abort 聚合优先 `CONFIG_REJECTED`；解析器 `containsTopLevelArray` 拒绝裸/围栏/prose 数组并加测试；去除纯解析器里的 Android `BisubLog.w`（会令 JUnit 报 `android.util.Log not mocked`），归一化匹配保持静默。复评 PASS；非阻塞备注：`containsTopLevelArray` 对含 `[]`/`[{...}]` 的说明文字偏保守、日志单条 1000 字符会裁剪 1200 字符 raw 摘录 |
| impl-ux（实现 UX/功能） | 初评无 BLOCKER（12 findings）；复评发现 2 新 MAJOR + 1 MINOR；二次复评 **PASS**（无 BLOCKER/MAJOR/UX 回归） | 初评：失败菜单来源、摘要项、通知队列阻塞/位置刷新、排队取消 reviewed、确认文案、`Proof…`/`Trans.`、TalkBack 手动/自动区分、busy/delete toast、80dp/320dp；复评新增：`onCreate cleanupOrphans` 误删首个任务/排队通知（MAJOR）；`cancelNotification` 先删 ID 映射导致取消旧通知时取到新 ID、排队通知残留且 Cancel 失效（MAJOR）；`attach` 未清旧缓存标记可能在新视频闪现上一视频 DONE（MINOR） | 全部修复并二次复评 PASS（详见 impl-tech 行与 0087/0088 修复）；文案/布局/字符串中英一致未回退 |


## 10. 待用户确认（审阅时）

| # | 决策 | 本计划默认 | 备选 |
|---|---|---|---|
| 1 | 跨视频并发默认值 | **串行 1**（可设并行 2/3）；避免并行翻倍请求压力重现限流 | 默认并行 2；或固定并行不提供设置 |
| 2 | 英文/中文按钮与当前项标记 | IDLE `翻译/Translate`；DONE `双语·未校/已校`、`Bilingual`/`Bilingual ✓`；`译文·未校/已校`、`Trans.`/`Trans. ✓`；排队 `Trans. wait`/`Proof wait`；菜单当前项 `•`（不再用 ✓，避免与已校冲突） | 保留旧 `双语` IDLE（但英文 IDLE/DONE 无法区分，不推荐）；或改徽章（需布局尺寸调整） |
| 3 | 校对失败策略 | 修复+拆分+失败段重试后仍失败则整轮原子回退，不提交部分段；菜单/通知说明「已完成的段不会保存」 | 允许部分段提交并标记「部分校对」（需扩展 `.reviewed` 语义） |
| 4 | 取消范围 | 排队任务可取消（通知/按钮确认）；运行中手动校对可协作取消（通知/按钮确认）；运行中翻译/自动校对不提供取消 | 全部任务可取消（翻译需批次级取消改造）；本版完全不做取消 |
| 5 | 任务状态持久化 | 不跨进程恢复；前台服务降低被杀概率；新进程清理孤儿通知，按钮从缓存恢复 | WorkManager/持久队列（更复杂，需处理进程重启/重复任务） |
| 6 | 校对窗口粒度 | 30 行 / 3000 字，单窗 ≤30 行且 ≤6000 字，上下文 10；进度按已成功行/完成顺序 | 保留 60 行/6000 字（进度 20% 一档、失败半径更大） |
| 7 | 校对预算与确认文案 | 按行数动态 10–30 分钟（`clamp(10min+(lines/100)×60s,10–30min)`）；确认/README/发布说明同步写 10–30 分钟 | 固定 10 分钟硬上限（长视频更易超时失败，但文案更简单） |

> 以上默认值如无异议，用户审阅通过后按此执行；如需调整请直接指出编号与选择。


---

## 11. 执行记录（2026-12-30）

- **实现提交**：`bypipe-rebase` 0084–0088：`b8d51a848`（0084 模型）、`268e588c5`（0085 解析/窗口/提示/重试）、`10f7b2890`（0086 队列/进度/失败/取消）、`567ff5867`（0087 服务/通知/权限/日志/并发设置）、`4f88ee353`（0088 详情按钮/进度/已校/失败入口）。
- **补丁**：86 个 client patch（0001–0086）+ 4 个 extractor patch；`git am` 到干净 `994c63d` 成功，树 `0d2b1581077ef75f652de268892e3fb2a57215ff` 与 `bypipe-rebase` HEAD 一致。
- **单测**：67/67 通过（`BisubFailureTest` 4、`BisubProofreadLogicTest` 18、`BisubTaskQueueTest` 11、`BisubUiStateTest` 13、`SubtitleTranslatorTest` 15、`VttParserTest` 6）。
- **独立 review**：见 §9 第三轮；impl-tech 复评 PASS、impl-ux 复评 PASS。
- **CI**：push validation run `52705557054` success（build/签名/单测/上传）；PR validation run `52705562708` success；PR #7 合并提交 `d4b503e0c50537f4365759e9af4f6f4bf7cf5288`（web-flow，`verification.verified=true`）。
- **发布**：`workflow_dispatch` run `52707607461`（`publish_release=true`）success；Release `bypipe-6`：https://github.com/Iksutuy/PipePipe-Bisub/releases/tag/bypipe-6 ；tag `bypipe-6` 指向 `d4b503e`；4 个 ABI APK 资产齐全；`record-state` 更新 `.upstream-state`（`client=994c63dd`、`extractor=3f0e7424`、`status=success`、`patch_hash=a8f77e9f571c15691ee22782a1ff83c31f6e68ac73156c6b1e0a131976edd6be`）。
- **APK 静态检查**（发布资产 arm64 + CI artifact 四 ABI）：包名 `com.bypipe.app`；versionName `5.7.1-ByPipe6`；versionCode `10000604`（arm64，base 100006 + ABI offset 4）；minSdk 24 / targetSdk 36；release 证书 SHA-256 `8B:53:F9:A0:3D:F6:E2:5A:81:4A:10:8C:B8:5F:23:0B:EE:36:35:61:97:34:05:2A:22:78:65:36:66:44:9E:05`，四 ABI `apksigner verify` 全部通过；dex 含 `BisubTaskService`/`BisubTaskNotifications`/`BisubTaskActionReceiver`/`BisubFailureFormatter`/`BisubLogDialog`/`BisubNotificationPermissionGate`/`BisubTaskQueue`/`BisubFailure`；manifest 含 `BisubTaskService`（exported=false，foregroundServiceType=dataSync）、`BisubTaskActionReceiver`（exported=false）、`POST_NOTIFICATIONS`/`FOREGROUND_SERVICE_DATA_SYNC`；`MainActivity` 无 `configChanges`；新资源 `bisub_task_channel_progress_name`、`bisub_task_concurrency_title`、`bisub_failure_timeout`、`bisub_menu_last_proofread_failed`、`bisub_button_bilingual_reviewed`、`bisub_toast_delete_failed` 已打包（`resources.arsc`）。
- **Release notes**：已补充本次修复/通知栏任务中心/跨视频并发与串行/按钮与取消范围/限制与未验证项，并保留自动生成的 client/extractor/version 构建信息与证书 SHA-256。
- **文档**：README 更新本次发布/历史版本/校对取消说明；ARCHITECTURE 更新发布记录、补丁基线与 CI 描述；本计划更新 §9、Task 6/7 与本节。

## 12. 未验证项与已知限制

- **真机与真实 LLM 未验证**：本环境无真机与真实 LLM 凭据，未执行 §4.2 smoke 1–17，也未用触发失败的同一视频/真实 LLM 复测校对。需用户真机验证：通知权限拒绝/后台与锁屏 FGS 继续、通知取消/删除/点击、旋转/重进、80dp 按钮与 320dp 窄屏、TalkBack，以及原失败视频校对成功或失败原因与旧译文/旧 `.reviewed` 保持。若仍失败，可直接按 `last-failure.txt`、通知 BigText、详情页失败项与调试日志定位。
- **解析器保守边界**：`containsTopLevelArray` 会扫描说明文字，若模型在合法 JSON 对象旁附带 `[]` 或 `[{...}]` 字样会被拒绝；`BisubLog` 单条上限 1000 字符，1200 字符 raw 摘录在日志中会被裁剪，但 kind/detail/window/attempt/http 等结构字段保留。
- **通知 ID 边界**：终端结果通知已有 `deleteIntent`，点击/滑掉会触发 `onDismissed` 清理 ID 映射；但通知 ID 极端 wrap 碰撞与 `RESULT_LIMIT` 裁剪后的 ID 映射未专门处理（非阻塞）。
- **任务生命周期限制**：不做取消/进程恢复跨进程任务历史；运行中手动校对取消会丢弃已完成段并保留旧译文/旧 `.reviewed`；自动校对失败保留初译需手动重试；翻译/自动校对运行中不可取消。
