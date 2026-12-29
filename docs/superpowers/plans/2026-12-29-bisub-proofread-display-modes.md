# ByPipe 双语字幕：全文校对、译文/双语显示与译注 实现计划（rev.4）

> **面向 AI 代理的工作者：** 必需子技能：使用 `subagent-driven-development`（推荐）或 `executing-plans` 逐任务实现此计划；步骤使用 `- [ ]` 复选框跟踪进度。本计划经独立 review 通过并交用户审阅后，才允许开始执行（当前状态：**已合并 main 并发布 bypipe-5；CI 绿、独立 code review PASS、Release 与 APK 已验证**）。

**目标：** 在现有 LLM 双语字幕管线之后增加可选的全文校对，在详情页「双语」按钮上提供「只显示译文 / 双语 / 全文校对 / 重新翻译」选项，并让对争议词、专业名词、生僻词、双关语等必要内容带简短译注。

**架构：** 不改变 VTT 两行结构（原文行 + 译文行）与按原文去重的缓存模型；译注内联在译文行末尾。新增 `.reviewed` sidecar 与「全文校对」第二遍（窗口 + 上下文 + 只返回改动行，**原子提交**）：默认关闭、LLM-only、失败时缓存与 `.reviewed` 完全不动（回退首译）。「只显示译文」是全局显示偏好，由 `BisubSubtitleView` 跳过原文层，复用现有单条 bisub 字幕轨；不强制切轨、不改 `caption_user_set_key`。纯逻辑放入无 Android 依赖的 `BisubProofreadLogic` / `BisubUiState` 以便 JVM 单测。

**技术栈：** Android Java（`org.schabi.newpipe.bisub`）、Kotlin 播放器控制（`PlayerTracksController.kt`）、ExoPlayer 2.x、OkHttp、`org.json`、JUnit 4；构建/单测门禁为 GitHub Actions；patch 工程（`patches/` 为唯一持久事实来源）。

**规格：** 本计划即规格；需求来自 2026-12-29 用户确认：选方案 A（LLM 可选开关、默认关、只校字幕、失败回退首译）；译文已存在时显示「只显示译文、双语、全文校对、重新翻译」；对争议词/专业名词/生僻词/双关语等加译注；先写计划、独立 review 后交用户审阅，再决定执行。

**状态：** 独立 review 已通过（技术 PASS + UX PASS）；**待用户审阅**；未开始实现；未生成新补丁；未发布。rev.2 处理首轮全部 BLOCKER/MAJOR；rev.3 处理第二轮 R-1–R-7、状态机剩余 MAJOR 与 minors；rev.4 修正 A9 caption-key 表述、译注长度措辞、§6.1 矩阵同步与 src 脆弱性说明（见 §9）。

## 全局约束

- 用户明确：全文校对采用 **方案 A**——LLM 专用、可选开关、**默认关**、首版只针对字幕；校对失败/超时不得破坏已完成的初译。
- **原子校对**：校对只在缓存副本上执行；只有全部窗口成功才原子写回 `.vtt`/`.meta`/`.reviewed`。任何失败/部分成功/预算耗尽/解析异常都丢弃全部校对改动，原 `.vtt` 与 `.reviewed` 不变（B1）。
- 既有 `patches/` 的补丁**内容**不变；新功能以新提交 `0079`–`0083` 追加。`git format-patch --start-number=1 994c63d..HEAD` 会重写所有补丁文件的序号前缀与 `[PATCH n/81]` 计数（新提交对应文件 `0077-0079-…` … `0081-0083-…`，总数 81）；这是预期行为，不手工改旧补丁内容。
- 不改变 VTT 两行结构、按唯一原文去重的 `translationMap`、`CACHE_VERSION = 7`；`.reviewed` 只是新增 sidecar；旧缓存仍有效。
- 免费/传统 MT 引擎（google/microsoft/deepl/libre/baidu/niutrans）不执行全文校对、不生成译注；菜单点击时明确提示。
- **不直接写 `caption_user_set_key`**：显示模式选择、attach 重放、校对完成回调都不修改播放器的字幕语言偏好；只有 A9 保留的「用户在场观察到翻译完成且播放器正放本视频」路径由 `Player.refreshSourcesAndSelectBilingualTrack` 现有逻辑选中 active bisub 轨并写该 key（**无论此前选中哪条字幕轨**；会改变全局字幕偏好，下次播放可能优先选该 bisub 轨；M1）。
- 显示模式是全局偏好（A1）；模式选择**不强制切换播放器轨道、不重建 source**；只做 style-only 刷新（M2）。
- 所有新用户可见文案同时提供 `values/strings.xml`（英文）与 `values-zh-rCN/strings.xml`（中文）；`bisub_toast_ready` 的参数个数变更与 `notifyReady` 调用点必须在同一提交内完成。
- 本地环境无 JDK 25 / Android SDK / adb / emulator：编译、单测、签名校验由分支 CI 执行；不得声称本地 Gradle 通过。纯逻辑测试必须不依赖 Android 运行时/`Looper`/`org.json`（解析器单测除外，通过 testImplementation 引入真实 org.json）。
- **发布门禁**：用户只批准「执行计划」不等于批准发布。由于合并实现 PR 会改变 `patches/**` 指纹、下一次 schedule 可能自动发 bypipe-5，**未获得发布授权前不要合并实现 PR 到 main**；合并实现 PR 即视为发布授权；合并后立即 dispatch `publish_release=true` 并取消任何抢跑的 schedule run。

## 审查重点（Review Focus）

1. **原子校对与 `.reviewed`**：失败/部分成功/429/截断/坏 JSON/空响应/预算耗尽/写盘异常时，原缓存与 `.reviewed` 必须原封不动；不得把「空回复」当「无改动」并写 `.reviewed`；不得在已校对缓存重校失败时破坏原状态。
2. **窗口/索引/解析**：每个唯一行恰好被校一次；单窗只在 ≤60 行且 ≤12000 字符时使用；严格解析器拒绝缺 `t`、别名键、顶层数组、缺 `i`、非整数/越界/重复 `i`、空 `r`、0-based 回退；窗口二分时索引偏移正确。
3. **并发/生命周期**：`startProofread` 的 finally 必须清理 `REVIEW_IN_FLIGHT`/`LAST_REVIEW_PROGRESS` 并保证 `onProofreadFinished` 一定到达；不泄漏非 daemon 线程；`future.get`/中断/异常不杀死任务；完成顺序为写盘→移除 in-flight→移除 listener→回调；`attachButton` 在校对中/自动校对中重放正确状态。
4. **重译/删除竞争**：`confirmRetranslate`、`startTranslationWithProfile` 在切换 active profile 前检查校对中/删除失败；`deleteCachedSubtitle` 能从文件名还原 cacheKey 并拒绝校对中的删除；校对中不残留 `.reviewed`。
5. **显示模式**：controller 不直接写 `caption_user_set_key`、不强制切轨/重建；只显示译文时用不透明 alpha（1f），点词查词禁用且提示；非 bisub 轨不被劫持；旋转/重进/切轨/播放器未打开时的行为明确。
6. **译注约束**：长度/每行条数/首次出现/标记规范化有 prompt + 守卫；普通词不加注；「争议词语」含义在 §10 请用户确认；内联显示不破坏字幕长度/只显示译文。
7. **可测试性与流程**：纯逻辑不触碰 `BisubManager`/`BisubPrefs` 的 Android 静态初始化；测试不依赖 `Config` 私有构造；严格解析器测试用真实 org.json；UI 状态矩阵有纯 helper 测试；补丁/CI/发布门禁与 schedule 竞争写清。

## 1. 背景、现状与结论（证据）

**结论：需要在翻译完成后增加「全文校对」第二遍。** 当前管线只保证**完整性**（缺失行修复），不保证**质量/一致性**；跨批上下文缺失是结构性的，不能靠调 prompt 解决。

当前字幕管线（`/root/Projects/.cache/sync-571/PipePipeClient`，`bypipe-rebase` 0078；与 main 的 `patches/` 一致）：

1. 解析/清洗/去重：`BisubManager.generateAndCache`（`BisubManager.java:1014`）→ `VttParser.parse` → 合并重叠、去重叠、合并句子碎片 → 以 `cue.joinedText()` 为 key 建立 `translationMap`（`1046`–`1057`），上限 `MAX_UNIQUE_LINES = 2000`（`89`）。
2. 分批翻译：默认 `BATCH_SIZE_DEFAULT = 40`、`CONCURRENCY_DEFAULT = 12`（`BisubPrefs.java:34`–`37`）；每批只把本批行传给 LLM（`SubtitleTranslator.buildPayload` `1592`，`buildSubtitlePrompt` `1616`）；prompt 第 2 条声称「用周围行做上下文」，实际跨批不可见。
3. 缺失修复：仅对空译文行做 5 行/批、最多 2 轮的 `repair`（`BisubManager.java:1154`–`1191`），不做语义质量检查。
4. 完成写入：全满后写 `.meta`、`.done`（`1218`–`1220`）；`isCompleteCache` 只检查每 cue 是否有非空译文（`411`–`436`）；缓存 key 只含 `CACHE_VERSION/videoId/源语言/auto/provider/model/targetLanguage`（`373`–`375`）。
5. 缓存读取：`recoverCompletedTranslations` 能从双语 VTT 恢复 `source → translation`（`1247`–`1277`）；`VttParser.parse` 可读回缓存。
6. 详情页：当前按钮点击始终 `showProfileDialog()`（`BisubDetailController.java:148`–`152`、`260`–`308`）；完成时直接 `refreshSourcesAndSelectBilingualTrack(activeBilingualTrackLanguage)`（`117`–`131`）；`confirmRetranslate` 已有「删除缓存并重译」流程（`310`–`324`），但忽略删除返回值且 `startTranslationWithProfile` 先切 active（M7）。
7. 字幕轨：每个 profile 一条 `Bilingual（profile）` 轨（`BisubManager.listCompletedBilingualTracks` `599`–`649`）；`VideoPlaybackResolver` 插在字幕区最前（`VideoPlaybackResolver.java:175`–`197`）；`PlayerTracksController.applyBisubStyleIfSelected` 对 `bilingual` 前缀切到自绘 `BisubSubtitleView`（`PlayerTracksController.kt:111`–`162`）。
8. 渲染：`BisubSubtitleView` 固定把 cue 第一行当原文、第二行当译文（`BisubSubtitleView.java:432`–`445`）；无「只显示译文」，无译注字段/样式。
9. 文本翻译（标题/简介/评论）：`BisubTextTranslator` 3000 字分块顺序翻译（`BisubTextTranslator.java:238`–`255`），不在本次范围。
10. 单测环境：`app/build.gradle` 仅 `testImplementation junit:4.13.2`，无 Robolectric/Mockito/testOptions；`BisubManager` 静态 `Handler MAIN = new Handler(Looper.getMainLooper())`（`BisubManager.java:206`）使任何触碰其静态成员的 JVM 单测在类初始化时失败；`BisubPrefs.Config` 构造器 private；`org.json` 未在 test runtime；现有 `SubtitleTranslatorTest`/`VttParserTest` 只测无 Android 依赖的静态方法。

## 2. 需求与决策

### 2.1 已确认需求

1. **全文校对（方案 A）**
   - 设置项「翻译完成后全文校对」，默认关；仅 LLM profile 生效。
   - 译文已存在时可在按钮菜单手动触发「全文校对」（含旧缓存升级校对，不重译）。
   - 失败/超时/限流不阻塞、不破坏初译；可重试；不自动改变已校对状态。
2. **已翻译后的详情按钮菜单**
   - 无译文：按钮「双语」，点击弹翻译服务选择（现有流程）。
   - 译文已存在：按钮点击弹 **只显示译文 / 双语 / 全文校对 / 重新翻译**。
   - 「重新翻译」复用现有 profile 选择 + 缓存覆盖确认流程；若开启自动校对，确认文案注明翻译后会再自动全文校对。
3. **显示模式**
   - 「只显示译文」：`BisubSubtitleView` 只绘译文行（含内联译注），alpha 1f；点词查词禁用并提示。
   - 「双语」：原文 + 译文（含译注）。
   - 全局偏好（默认双语），可在按钮菜单与设置页切换；切换只改绘制模式（style-only），不强制切换轨道/不重建 source；播放器未打开或当前未选 bisub 轨时保存偏好，选中 bisub 轨即生效。
4. **译注**
   - 翻译 prompt 与校对 prompt 增加约束：对有争议的译法/敏感争议术语、专业/技术名词、生僻词、双关/文字游戏、文化典故/习语等，在译文末尾内联一条简短译注。
   - 格式：中文目标 `译文（译注：…）`；非中文 `translation (TN: …)`。
   - 每行最多 1 条；单条注 CJK 字符 ≤24 **且总字符 ≤60**（含标点/拉丁）；同一术语/双关/典故尽量只在首次出现时注，**在可见上下文（本窗 + 前 10 行）已注则不重复**（跨窗远处重复受分窗限制，不保证绝对去重，见 §7）；普通词、清晰专名、上下文已自明的不加注；注只解释原文含义/取舍，不站队、不添加新事实。
   - 首版内联显示（随译文同字号）；不新增 VTT 第三行/独立注释字段。
5. **流程**
   - 计划先独立 review、修订，再交用户审阅；用户批准后才实现；实现后独立 code review + CI + APK 静态检查；发布另行授权。

### 2.2 关键设计假设（用户可在审阅时否决）

- **A1 显示模式是全局偏好**（`bisub_display_mode`，默认 `bilingual`），不是逐视频/逐 profile；任一视频按钮菜单或设置页切换后对所有 bisub 轨生效。
- **A2 保留每个 profile 单条 bisub 轨**（`Bilingual（profile）`），不新增「译文（profile）」轨；显示模式只改变 `BisubSubtitleView` 绘制。
- **A3 菜单选项作用于当前 active profile 的缓存**；其他 profile 缓存仍通过播放器字幕菜单选择；「重新翻译」可切到/覆盖所选 profile。
- **A4 自动校对只作用于启用后新完成的翻译**；已有完成缓存不自动后台重校，由用户点「全文校对」升级。
- **A5 「全文校对」对已校对缓存可再次校对**（菜单显示 `全文校对（已校对）`，点击先确认）；重校失败保持原缓存与原 `.reviewed`。
- **A6 校对使用当前 active LLM profile（与首译同一模型）；不做独立校对模型配置。
- **A7 本轮只做字幕；标题/简介/评论不校注、不校译。
- **A8 译注内联显示，不改 `VttParser`/缓存 schema；「只显示译文」时译注随译文显示。
- **A9 不新增 caption key 写入；保留既有例外**：显示模式选择、attach 重放、校对完成不写 `caption_user_set_key`；但「用户在场观察到翻译完成且播放器正放本视频」会由现有 `Player.refreshSourcesAndSelectBilingualTrack` 自动选中 active bisub 轨并写 key（无论此前选中哪条轨，改变全局字幕偏好，下次播放可能优先选 bisub）。用户仍可通过播放器字幕菜单手动选轨。
- **A10 「只显示译文」时不做译文点词查词**（字典查原文词）；toast/README 明示。后续可评估译文查词。
- **A11 「争议词语」包含两类：译法有争议的词，以及敏感/争议性议题术语；译注只解释含义/背景，不站队。**

### 2.3 非目标（YAGNI）

- 不做人工逐条编辑/校对界面。
- 不做逐次出现（同一原文不同语境不同译法）的缓存结构重构。
- 不做标题/简介/评论的全文校对或译注。
- 不做独立校对模型 profile、术语表导入/导出、GLOSSARY 设置 UI。
- 不做 VTT 第三行/小字号译注渲染、译注单独弹出查看。
- 不做校对中途取消按钮（预启动确认 + 独立 10 分钟预算 + 失败回退；校对中按钮禁用；见 §7 限制）。
- 不做逐视频/逐 profile 显示模式记忆；不做「只显示译文」下的译文查词。
- 不改播放器字幕轨选择 UI、不改 resolver 轨顺序、不改 `caption_user_set_key` 语义。

## 3. 文件结构（锁定修改面）

| 文件 | 职责 / 改动 |
|---|---|
| `app/src/main/java/org/schabi/newpipe/bisub/BisubPrefs.java` | 新增 `Config.autoProofread`（读 `bisub_auto_proofread_key`）；显示模式常量/读写（委托 `BisubUiState.normalizeDisplayMode`）；`configOf`/`freeEngineConfig` 适配；**不**提供 caption key 写入。 |
| `app/src/main/res/xml/bisub_settings.xml` | 新增自动校对 SwitchPreference（默认关）与显示模式 ListPreference（双语/只显示译文，默认双语）；summary 说明成本/范围。 |
| `app/src/main/res/values/settings_keys.xml` | 新增 `bisub_auto_proofread_key`、`bisub_display_mode_key` 及 entries/values 数组。 |
| `app/src/main/res/values/strings.xml`、`values-zh-rCN/strings.xml` | 全部新设置/菜单/按钮/toast/确认文案；`bisub_toast_ready` 改为 2 参数中性文案（与 `notifyReady` 同提交）。 |
| `app/src/main/java/org/schabi/newpipe/bisub/BisubProofreadLogic.java`（新增，Android-free） | 纯逻辑：常量、`ReviewWindow`、`ReviewSnapshot`、`buildReviewWindows`、`loadReviewSnapshot`、`applyReviewChanges`、译注标记/计数/长度 helper、目标语言判断。无 Android/`Log`/`Looper`/`JSONObject` 依赖。 |
| `app/src/main/java/org/schabi/newpipe/bisub/BisubUiState.java`（新增，Android-free） | 纯 UI 状态：`ButtonState` 枚举、`resolveButton(...)`、`shouldApplyCompletionSideEffects(observed)`、菜单选项常量/顺序、显示模式常量与 `normalizeDisplayMode`。 |
| `app/src/main/java/org/schabi/newpipe/bisub/SubtitleTranslator.java` | 字幕 prompt 译注约束；`buildSubtitlePrompt(count, targetLanguage)` / `buildProofreadPrompt(count, targetLanguage)`、`buildProofreadUserMessage(ReviewWindow)`、`proofreadBatch(ReviewWindow, Config)`、严格 `parseProofreadChanges(content, sources)`；抽取共享 chat 请求执行 helper；**不复用** `extractTranslations` 解析校对响应。 |
| `app/src/main/java/org/schabi/newpipe/bisub/BisubManager.java` | `.reviewed` sidecar 与失效清理；`hasCompletedTranslation/isProofread/isProofreading/isProofreadSupported/startProofread`；`REVIEW_IN_FLIGHT`/`LAST_REVIEW_PROGRESS`；`ReviewJob`/`runProofread`/`proofreadTarget`；自动 hook；`ButtonListener` 新默认回调；`attachButton`/`registerListener`/`startTranslation`/`startTranslationWithProfile`/`delete*` 适配；自动失败 toast；`notifyReady` 适配。 |
| `app/src/main/java/org/schabi/newpipe/bisub/BisubDetailController.java` | 按钮状态机（`BisubUiState`）与四选项菜单；模式选择（仅改偏好 + style-only 刷新 + toast，不写 caption key / 不切轨）；校对确认/启动/进度/成功刷新/失败回退；重新翻译守卫（校对中/删除返回值/`startTranslationWithProfile` 返回值）；attach 与完成副作用分离。 |
| `app/src/main/java/org/schabi/newpipe/bisub/BisubSubtitleView.java` | `setTranslationOnly(boolean)`；单层绘制译文（fallback 原文），alpha 1f；不建 hitLayers；`onTouchEvent` 返回 false；预览保持双语。 |
| `app/src/main/java/org/schabi/newpipe/player/PlayerTracksController.kt` | 选中 bisub 轨时按 `BisubPrefs.isTranslationOnly` 设 `setTranslationOnly`；新增 style-only `applyBisubDisplayMode(tracks)` 与 `getCurrentTextTrackLanguage(tracks)`（不重建字幕菜单）；诊断日志。 |
| `app/src/main/java/org/schabi/newpipe/player/Player.java` | 新增 `refreshBisubDisplayMode()`（style-only，传当前 `Tracks` 给 `tracksController.applyBisubDisplayMode`，不调用完整 `onTextTracksChanged`）与 `getCurrentCaptionLanguage()`（查当前字幕轨语言，供校对完成后仅刷新匹配的 bisub 轨）；不改 `refreshSourcesAndSelectBilingualTrack` 行为。 |
| `app/build.gradle` | 仅测试依赖新增 `testImplementation 'org.json:json:20240303'`，供严格解析器 JVM 单测使用；不改生产依赖。 |
| `app/src/test/java/org/schabi/newpipe/bisub/BisubProofreadLogicTest.java`（新增） | Android-free 纯逻辑测试：窗口、上下文、守卫、译注规范化/长度、缓存快照 round-trip、模式归一化/状态矩阵。 |
| `app/src/test/java/org/schabi/newpipe/bisub/BisubUiStateTest.java`（新增） | `resolveButton` 全矩阵、选项顺序、完成副作用判定、显示模式归一化。 |
| `app/src/test/java/org/schabi/newpipe/bisub/SubtitleTranslatorTest.java` | 译注 prompt、proofread prompt、`buildProofreadUserMessage`（Map，无 JSONObject）、`parseProofreadChanges` 严格解析（真实 org.json）与现有 4 项回归。 |
| `README.md`、`docs/ARCHITECTURE.md` | 新功能、成本/限制、`.reviewed`、窗口/守卫、显示模式（全局/不切轨/不查词）、译注约束、测试/文件索引、补丁计数（81）。 |

不改：`VttParser.java`、`VideoPlaybackResolver.java`、`PlayerMenuController.kt`、`BisubTextTranslator.java`；`BisubManager` 纯逻辑不得留任何需要 JVM 单测触碰的静态 helper。

## 4. 详细设计

### 4.1 缓存、`.reviewed` 与原子提交

- 保持 `CACHE_VERSION = 7`、VTT 两行格式、`translationMap` 去重模型、`isDone`/`isCompleteCache` 语义。
- `CacheTarget` 增加 `File reviewedFile = sibling(cacheFile, ".reviewed")`。
- **原子校对**：
  - 自动校对在 `translationMap` 的副本上运行；只有全部窗口成功才用副本替换 `translationMap`，提交顺序固定 **`.vtt` → `.meta` → `.reviewed` → `.done`**（`.meta` 失败仅日志；`.reviewed` 写失败只少标记、不误标；`.done` 最后写）。
  - 手动校对从缓存读回 `ReviewSnapshot`，在副本上运行；只有全部窗口成功才提交：原子写 `.vtt` → 更新 `.meta`（best effort）→ 写 `.reviewed`。**提交前**任何失败（窗口失败/部分成功/预算耗尽/解析异常/中断）**不写任何文件**，原 `.vtt` 与原 `.reviewed` 保持原样。
  - 提交阶段：若 `.vtt` 原子写抛异常，旧 `.vtt` 保持（原子写失败不产生半文件），不写 `.reviewed`/不更新状态；若 `.vtt` 写成功但 `.reviewed` 写失败，缓存内容已是校对后版本，只少 `.reviewed` 标记（保守，不误标），日志记录并仍按校对完成处理；`.meta` 失败不影响译文。
  - 校对成功且无改动：不重写 `.vtt`，写 `.reviewed`；`changed` 计数用于日志。
  - 重校失败：原缓存与原 `.reviewed` 不动；`isProofread()` 仍为之前状态（若之前已校对），toast 明确「校对失败，已保留原译文」。
- `.reviewed` **失效清理**（仅在缓存被替换/删除/判定无效时；校对失败绝不删除）：
  1. `generateAndCache` 开头（任何新翻译/重译写缓存前）`target.reviewedFile.delete()`；
  2. `isDone` 发现 `.vtt` 不完整时：删 `.done` 同时删 `.reviewed`；
  3. `listCachedSubtitles` 发现不完整条目时：删 `.done` 同时删 `.reviewed`；
  4. `deleteTranslationCache` 与 `deleteCachedSubtitle`：删 `.done/.meta/.reviewed/.vtt`；
  5. 校对成功完成才 `atomicWriteCache(reviewedFile, "")`。
- 手动校对读取现有缓存（包括 bypipe-4 旧缓存，无 `.reviewed`）：不改 cache key、不重译；完成即升级为已校对。
- `deleteCachedSubtitle(CachedSubtitle)` 的 cacheKey 由文件名还原：`v7-<cacheKey>.vtt` → 去掉 `v` + `CACHE_VERSION` + `-` 与 `.vtt`；用该 key 检查 `REVIEW_IN_FLIGHT` 并拒绝删除（返回 false）。`pruneCachedSubtitles` 遇 false 会 break（现有逻辑），校对期间暂停该轮清理，属可接受，文档说明。
- `isDone(target)` 在手动校对期间仍为 true（旧 `.done` 保留），播放器可继续播放旧译文；校对完成由 controller 触发刷新。

### 4.2 偏好与显示模式

`BisubUiState`（纯）：
- `DISPLAY_MODE_BILINGUAL = "bilingual"`、`DISPLAY_MODE_TRANSLATION_ONLY = "translation_only"`；`normalizeDisplayMode(@Nullable String)`：合法值原样，否则回退 `bilingual`。
- 菜单选项常量：`OPTION_TRANSLATION_ONLY = 0`、`OPTION_BILINGUAL = 1`、`OPTION_PROOFREAD = 2`、`OPTION_RETRANSLATE = 3`、`OPTION_COUNT = 4`（controller 按此顺序构建 items）。
- 按钮状态：
  ```java
  public enum ButtonState { HIDDEN, IDLE, TRANSLATING, PROOFREADING, DONE_BILINGUAL, DONE_TRANSLATION_ONLY, FAILED }
  public static ButtonState resolveButton(boolean unavailable, boolean hasTranslation,
          boolean translating, boolean proofreading, boolean failed, boolean translationOnly);
  public static boolean shouldApplyCompletionSideEffects(boolean observedTranslation,
          boolean observedProofread); // true 当任一观测为真
  ```
  优先级：`unavailable → HIDDEN`；`proofreading → PROOFREADING`（即使 `hasTranslation=false`，覆盖自动校对中 attach）；`translating → TRANSLATING`；`failed → FAILED`；`hasTranslation → DONE_*`；否则 `IDLE`。
- **`BisubUiState.ButtonFlags`（纯状态机，controller 唯一状态来源，R-2/R-3/R-4/UX MAJOR）**：
  ```java
  public static final class ButtonFlags {
      public void resetForAttach();            // 清 translating/proofreading/failed/busy/observed*/unavailable
      public void onStarting();                // failed=false, translating=true, proofreading=false, observedTranslation=true, busy=false
      public void onProgress();                // translating=true, observedTranslation=true
      public boolean onFinished(boolean ok);   // 返回 observedTranslation||observedProofread；清 translating/proofreading/busy/observed*；ok ? failed=false : failed=true
      public void onProofreadStarting();       // proofreading=true, translating=false, failed=false, observedProofread=true, busy=false
      public void onProofreadProgress();       // proofreading=true, observedProofread=true
      public boolean onProofreadFinished(boolean ok); // 返回 observedProofread；清 proofreading/translating/busy/observed*；failed=false（译文仍在）
      public void onIdle();                    // 清全部（含 unavailable）
      public void onUnavailable();             // unavailable=true，清其余
      public void setBusy(boolean busy);
      public ButtonState resolve(boolean hasTranslation, boolean translationOnly);
  }
  ```
  所有终态回调（`onFinished(true/false)`、`onProofreadFinished(true/false)`、`onIdle`、`onUnavailable`）都必须清 `busy`/`translating`/`proofreading`/`observed*`，防止「校对中 100%」/死按钮（R-2）。`onFinished(true)` 返回 `observedTranslation || observedProofread`，`onProofreadFinished(true)` 返回 `observedProofread`，用于决定刷新副作用，覆盖「自动校对中旋转/重进后完成」场景（R-3）。`busy` 只在真正调用 start 前同步置位，由回调/失败返回清除；不跨对话框长期持有（UX MAJOR）。

`BisubPrefs`：
- `Config` 新增 `public final boolean autoProofread`；`configOf` 读 `bisub_auto_proofread_key` 默认 false；`freeEngineConfig` 传 false；`isUsable()` 不变。`Config` 构造器保持 private；测试不构造 `Config`（见 §4.4/§4.5）。
- `getDisplayMode(Context)` 读 `bisub_display_mode_key` 并用 `normalizeDisplayMode`；`setDisplayMode(Context, String)` 只接受合法值；`isTranslationOnly(Context)`。
- **不提供** `setPreferredCaptionLanguage`；不写 `caption_user_set_key`（A9/M1）。
- 设置页新增 ListPreference（`bisub_display_mode_key`，entries `双语`/`只显示译文`，values `bilingual`/`translation_only`，default `bilingual`）；`BisubSettingsFragment` 无需专门代码（若发现需绑定，在 Task 1 记录并补最小代码）。
- 显示模式全局生效（A1）；toast 文案包含「对所有双语字幕生效」；设置页提供可发现/可恢复入口（m1）。

### 4.3 校对编排（BisubManager）

#### 4.3.1 API 与状态

```java
public boolean hasCompletedTranslation(@NonNull StreamInfo info);
public boolean isProofread(@NonNull StreamInfo info);
public boolean isProofreading(@NonNull StreamInfo info);
public boolean isProofreadSupported(@NonNull StreamInfo info);
public boolean startProofread(@NonNull StreamInfo info, @NonNull ButtonListener listener);
public boolean startTranslationWithProfile(@NonNull StreamInfo info,
        @NonNull ButtonListener listener, @NonNull BisubPrefs.ProviderProfile profile);
```

- `startProofread`：`target == null || !isDone(target) || isTraditionalEngine` → 返回 false（无回调）；已有校对任务 → `registerListener`（重放进度或 `onProofreadStarting`），返回 true；否则 `REVIEW_IN_FLIGHT.putIfAbsent(key, TRUE)` 成功 → `registerListener`（fresh start 无 `LAST_REVIEW_PROGRESS` 时由它投递 `onProofreadStarting`，**不要**再额外 post，避免重复）→ `WORKER.submit(...)`；返回 true。
- 校对 worker 必须（R-2/M-5）：
  ```java
  boolean ok = false;
  Throwable fatal = null;
  try { ok = proofreadTarget(target, System.currentTimeMillis() + PROOFREAD_BUDGET_MS); }
  catch (Throwable t) { fatal = t; log; ok = false; }
  finally { REVIEW_IN_FLIGHT.remove(key); LAST_REVIEW_PROGRESS.remove(key); }
  notifyProofreadFinished(key, ok);
  if (fatal instanceof Error) throw (Error) fatal;
  ```
  任何 `Exception`/`RuntimeException`/`Error` 都先清理并回调（`Error` 记录后重抛）。
- `notifyProofreadFinished(key, success)`：**先** `LISTENERS.remove(key)`，再 `MAIN.post` 分发 `onProofreadFinished(success)`；清 `LAST_REVIEW_PROGRESS`。顺序：写盘 → `REVIEW_IN_FLIGHT.remove` → `notifyProofreadFinished`（listener 先移除再回调）。
- `notifyProofreadProgress`：存 `LAST_REVIEW_PROGRESS`，`MAIN.post` `onProofreadProgress(done,total)`。
- `registerListener`：`LISTENERS` 去重后加入；若 `REVIEW_IN_FLIGHT` 含 key：`LAST_REVIEW_PROGRESS` 存在则 replay `onProofreadProgress`，否则 `MAIN.post(listener::onProofreadStarting)`；否则 replay `LAST_PROGRESS` 的 `onProgress`。
- `attachButton`：
  1. target null → `onUnavailable`；
  2. `isDone(target)`：若 `REVIEW_IN_FLIGHT` 含 key → `registerListener`（不调 `onFinished`）；否则 `onFinished(true)`；
  3. 翻译 in-flight（`IN_FLIGHT` 含 key）→ `registerListener`；
  4. 否则 `onIdle`。
  注意自动校对期间：`isDone=false`、`IN_FLIGHT=true`、`REVIEW_IN_FLIGHT=true`；`registerListener` 优先重放校对进度 → controller 显示「校对中」而非翻译百分比（M5）。
- `startTranslation`：target null → `onUnavailable`；若 `REVIEW_IN_FLIGHT` 含 key → **直接 return（不回调、保留当前按钮状态）**；`isDone` → `onFinished(true)`；其余不变。
- `startTranslationWithProfile`：**先**检查 `isProofreading(info)` **且**所选 profile 的 target cacheKey 是否在 `REVIEW_IN_FLIGHT`；任一校对中 → 返回 false（不切 active profile、不启动）；否则 `setActiveProfileId`、`startTranslation`、返回 true（M7）。
- `deleteTranslationCache`：若 `REVIEW_IN_FLIGHT` 含 key → 返回 false；否则删 `.done/.meta/.reviewed/.vtt`。
- `deleteCachedSubtitle`：由 `entry.file` 还原 cacheKey，若校对中 → 返回 false；否则删 `.done/.meta/.reviewed/.vtt`。
- `ButtonListener` 新增默认方法：`onProofreadStarting()`、`onProofreadProgress(int done, int total)`、`onProofreadFinished(boolean success)`。
- 自动校对 hook：在 `generateAndCache` 全部缺失修复完成且 `translatedCount == totalTarget` 后、`writeMetaQuietly/.done` 前；设置 `REVIEW_IN_FLIGHT`；try/catch/finally 与手动一致；失败时 `MAIN.post` Toast `bisub_toast_proofread_auto_failed`（「全文校对未完成，已保留初译；可在双语菜单手动重试」）；最终 `notifyFinished(true)` 照常（不调用 `onProofreadFinished`）。提交顺序固定 `.vtt`（若有改动）→ `.meta` → `.reviewed` → `.done`。

#### 4.3.2 从缓存读回（纯逻辑，`BisubProofreadLogic`）

```java
static final class ReviewSnapshot {
    final List<VttParser.Cue> cues;          // 每 cue 只含原文一行，保留 start/end
    final List<String> sources;              // 唯一原文顺序
    final Map<String,String> translations;   // 原文 -> 当前译文
}
@Nullable static ReviewSnapshot loadReviewSnapshot(@NonNull String vttContent);
```

- 用 `VttParser.parse` 解析缓存；每 cue 取 `lines.get(0)` 原文，`lines.subList(1,…)` 空格连接译文（保留内联译注）。
- 空原文/空译文/同 source 不同译文 → 返回 null；cues 重组为只含原文一行的 `VttParser.Cue`（同时间戳）；不能把两行缓存 cue 直接交给 `composeBilingual`。
- 纯逻辑不含 `Handler`/Android；单测在 `BisubProofreadLogicTest` 中直接加载。

#### 4.3.3 窗口、并发、预算与守卫（纯逻辑 + manager）

`BisubProofreadLogic` 常量：
```java
WINDOW_LINES = 60; WINDOW_CHARS = 6000; SINGLE_MAX_CHARS = 12000; CONTEXT_LINES = 10;
MAX_LINE_CHARS = 600; MIN_LINE_CHARS = 200; LINE_EXTRA_CHARS = 100; MAX_NOTE_CHARS = 60; MAX_CJK_NOTE_CHARS = 24; MAX_NOTES_PER_LINE = 1;
```
- `buildReviewWindows(List<String> sources, Map<String,String> drafts, @Nullable String title)`：
  - **仅当** `sources.size() <= WINDOW_LINES && totalChars <= SINGLE_MAX_CHARS` 返回 1 个无上下文窗口；否则始终按 60 行/6000 字符切窗（至少 1 行/窗），并在每窗前/后送最多 10 行上下文（source+draft）；上下文不参与返回/写入。
  - 每窗 `ReviewWindow` 字段：`sources/drafts`（本窗，1-based 局部索引）、`beforeSources/beforeDrafts`、`afterSources/afterDrafts`、`title`；显式构造器（`@SuppressWarnings("checkstyle:ParameterNumber")`）。
  - 测试：30 行/500 字 → 1 窗；1200 行短句 → 多窗且每窗 ≤60 行；61 行短句 → 2 窗；100 行 >6000 字 → 多窗；上下文 ≤10；首行必进；每行只出现在一个窗的 `sources`。
- `applyReviewChanges(Map<String,String> candidate, List<String> windowSources, Map<Integer,String> changes)`：对 `i → r`：
  - 越界（`i<1 || i>size`）忽略；`r=trim` 空忽略；`r.equals(draft)` 忽略；
  - `r.equals(source)` 且 `draft` 不等于 `source` → 忽略（防退化源语言）；
  - 长度：`limit = min(MAX_LINE_CHARS=600, max(MIN_LINE_CHARS=200, draft.length() + LINE_EXTRA_CHARS=100))`；`r.length() > limit` → 忽略（R-5：draft 150/250 的正常修正可接受，2× 扩写被拒）；
  - 译注：`countTranslatorNotes(r) > 1` → 忽略；`noteExceedsLimit(r)`（任一注 CJK 字符 >24 或总字符 >60，或未闭合）→ 忽略；若 `draft` 无注而 `r` 有 >1 注同样拒绝；接受则 `candidate.put(source, r)` 并计数（prompt 与 guard 对齐）。
  - 返回实际接受数；测试覆盖合法、空、等值、回退源、超长（短/长 draft）、越界、多条注、半/全角注、超长注、混合。
- 译注 helper（纯）：
  - `noteMarker(targetLanguage)`：目标 token 匹配 `chinese`、`zh`（含 `zh-`/`zh_`）、`cmn`、`yue`（大小写不敏感、trim；不误伤 "Zhuang"）→ `（译注：`；否则 `(TN:`。
  - `countTranslatorNotes(text)`：规范化 `（`→`(`、`）`→`)`、`：`→`:`、lowercase 后匹配 `(译注:` 与 `(tn:`；覆盖半角/全角/大小写变体。
  - `noteExceedsLimit(text)`：对每个 marker 到下一个 `)`（未闭合按到结尾）的注内容，若 CJK 字符数 >24 或总字符数 >60 → true；同时提供 `maxTranslatorNoteLength` 便于测试/日志。
- 并发/预算（BisubManager，`ReviewJob`）：
  - `PROOFREAD_BUDGET_MS = 10 * 60_000`；窗口 pool 使用 daemon `ThreadFactory`；`try/finally { pool.shutdownNow(); }`（M-5）。
  - `ReviewJob`（仿 `BatchJob`）：最多 `PROOFREAD_MAX_ATTEMPTS = 2`；429/5xx 用 `TranslationBusyException.pauseMs` 退避；`TranslationTruncatedException` 将窗口二分递归（最小 1 行，最大深度 3），子结果局部索引按偏移合并回父窗口；`TranslationConfigException` 设共享 `reviewAborted` 并失败；每次尝试前查 deadline；`InterruptedException` 恢复中断并失败。
  - `runProofread(target, sources, baseMap, title, deadline)`：创建 `candidate = new LinkedHashMap<>(baseMap)`；构建窗口；顺序提交；按提交顺序 `future.get()` 合并（`ExecutionException` → 该窗失败并继续/记录；`InterruptedException` → 恢复中断、complete=false、break）；每个 future 后 `notifyProofreadProgress(key, done++, total)`；全部 `success` 且未 abort/deadline 才 `complete=true`；返回 `ProofreadOutcome { complete, changed, candidate }`；**不修改 baseMap**（原子性）。
- 自动校对（`generateAndCache`）：
  ```java
  if (target.cfg.autoProofread && !SubtitleTranslator.isTraditionalEngine(target.cfg.provider)) {
      REVIEW_IN_FLIGHT.put(target.cacheKey, Boolean.TRUE);
      try {
          ProofreadOutcome out = runProofread(target, targetTexts, translationMap,
                  target.videoTitle, System.currentTimeMillis() + PROOFREAD_BUDGET_MS);
          if (out.complete) {
              translationMap.clear(); translationMap.putAll(out.candidate);
              if (out.changed > 0) atomicWriteCache(target.cacheFile,
                      VttParser.composeBilingual(cues, translationMap));
              reviewed = true;
          } else {
              notifyAutoProofreadFailed();
          }
      } catch (Exception e) { log; notifyAutoProofreadFailed(); }
      finally { REVIEW_IN_FLIGHT.remove(key); LAST_REVIEW_PROGRESS.remove(key); }
  }
  // 提交顺序：vtt(已写) → meta → reviewed(若 reviewed) → done（最后）；失败则保留初译、无 .reviewed
  ```
- 手动校对（`proofreadTarget`）：
  ```java
  ReviewSnapshot snap = loadReviewSnapshot(read(cacheFile));
  if (snap == null) return false;
  ProofreadOutcome out = runProofread(target, snap.sources, snap.translations, target.videoTitle, deadline);
  if (!out.complete) return false;            // 提交前失败：不写任何文件
  if (out.changed > 0) atomicWriteCache(cacheFile, VttParser.composeBilingual(snap.cues, out.candidate));
  writeMetaQuietly(target, out.candidate.size(), snap.cues.size());
  try { atomicWriteCache(target.reviewedFile, ""); }
  catch (Exception e) { log; /* 只少标记、不误标；缓存内容已是校对后版本 */ }
  return true;
  ```
- 预算/并发：单窗/多窗均发进度；校对中 `REVIEW_IN_FLIGHT` 阻止删除/重译；无中途取消（见 §7）。

### 4.4 翻译 prompt：译注约束

修改 `SubtitleTranslator.buildSubtitlePrompt(int count, String targetLanguage)`（包内可见，接收 String 而非 Config，便于 JVM 测试；`translateBatch` 传 `cfg.targetLanguage`）：

- 规则 4 改写：保留名字/数字/URL 不变；**技术术语按目标语言正常翻译**，需要时按规则 7 加注（消除原规则 4「technical terms unchanged」与规则 7 的冲突）。
- 新增规则 7（英文 prompt，要点）：
  - 仅当出现**有争议的译法/敏感争议术语、专业或技术名词、生僻词、双关/文字游戏、文化典故/习语**，且直译会让观众误解或丢失含义时，在译文末尾附一条简短译注。
  - 标记：中文目标 `（译注：…）`；其他目标 `(TN: …)`（由 `BisubProofreadLogic.noteMarker(targetLanguage)` 计算后拼入 prompt）。
  - 每行最多 1 条；单条注 CJK 字符 ≤24 **且总字符 ≤60**（含标点/拉丁）；同一术语/双关/典故**尽量只在首次出现时注**，本批/可见上下文中已注则不重复；无法判断是否首次时，仅在含义对理解关键时注；只解释原文含义/翻译取舍，不站队、不添加新事实/评论；不替代译文；普通词、清晰专名、上下文已自明的不加注。
  - 例：`（译注：原文双关“…”）`。
- 规则 6「Every r must be a real translation」保留，明确允许译文后带译注。
- 测试 `SubtitleTranslatorTest`：中文/英文目标 prompt 含正确 marker、每行 1 条/首次出现/长度/不站队/不替代译文等约束；规则 6/JSON/count 仍在。

### 4.5 校对 prompt、用户消息与严格解析（`SubtitleTranslator`）

纯数据与纯 helper：
```java
// SubtitleTranslator
static String buildProofreadPrompt(int count, @Nullable String targetLanguage); // 包内可见
static Map<String,Object> buildProofreadUserMessage(BisubProofreadLogic.ReviewWindow window); // 纯 Map/List，无 JSONObject
static Map<Integer,String> parseProofreadChanges(@Nullable String content,
        @NonNull List<String> sources) throws JSONException; // 严格，需 src echo
static Map<Integer,String> proofreadBatch(BisubProofreadLogic.ReviewWindow window, Config cfg)
        throws IOException, JSONException;
```

- `buildProofreadUserMessage` 返回 `LinkedHashMap`：`title`（可能省略/空）、`before`（`List<Map>` 每项 `src/dst`）、`lines`（`List<Map>` 每项 `i` 1..count、`src`、`dst`）、`after`；纯 Java，无需 `org.json`，单测直接断言字段/索引/顺序。
- `buildProofreadPayload(window, cfg)`（private）：`system = buildProofreadPrompt(count, cfg.targetLanguage)`；`user = new JSONObject(buildProofreadUserMessage(window)).toString()`（或等价逐项 put）；`messages`、`model`、`temperature = 0.2`；`proofreadBatch` 调共享 `executeChat(cfg, payload, label, window.sources.size())` 后取 content 调 `parseProofreadChanges(content, window.sources)`。
- 共享 transport（R-7）：从 `translateBatchLlm` 抽出 `executeChat(cfg, payload, logLabel, int lineCount)`，按现有公式 `readTimeoutSeconds = max(60, lineCount * 2)` 建 per-call OkHttpClient（HTTP/错误分类/`finish_reason`/content 提取）；`translateBatchLlm` 传 `batch.size()`，`proofreadBatch` 传 `window.sources.size()`；`translateBatchLlm` 仍用 `extractTranslations`，行为/日志/超时不变。
- `buildProofreadPrompt` 要点：角色字幕校对者；输入含视频标题、前后上下文、本窗源行与初译；只修错译/漏译/增译、数字/人名/否定、残留源语言/空/乱码、术语/人名不一致、影响理解的语法/生硬表达、缺失或不准确译注；不重写正确行/不改语气/不增删内容/不合并拆分调序；译注规则同 §4.4（补/修/删，每行最多 1 条、CJK≤24/总字符≤60、可见上下文已注则不重复；首次出现无法判断时仅在关键时注）；只返回改动行 `{"t":[{"i":1,"src":"<原文行>","r":"..."}]}`，无改动 `{"t":[]}`；`i` 是本窗 `lines` 的 1-based 索引；**`src` 必须原样复制本窗对应源行**；上下文行不返回。
- **严格解析 `parseProofreadChanges(content, sources)`（不复用 `extractTranslations`，BL-4 + R-6）**：
  - blank → 抛 `JSONException`；
  - 仅允许 markdown code fence 包裹后 trim 为 `{...}` 的对象；顶层数组、preamble/trailing 文本 → 抛；
  - 必须含 `t` 数组；别名 `translations/items/lines/result` 不认；`t` 缺失/非数组 → 抛；
  - 每个 item 必须是对象：`i` 为整数（`get("i")` 是 Number 且整数值），`1 <= i <= sources.size()`；缺 `i`/非整数/0/负数/越界/重复 `i` → 抛；**不做按位置或 0-based 修正**；
  - **`src` 必须是字符串且 `src.trim().equals(sources.get(i-1).trim())`**；缺失/非字符串/不匹配 → 抛（R-6：用 src echo 识别 0-based 无 0 的错位回复；`i=2` on 3 行且 `src` 匹配第二行 → 合法接受）；
  - `r` 必须是非空字符串（trim 后非空），否则抛；
  - `{"t":[]}` → 空 Map（合法，无改动）；
  - 返回 `LinkedHashMap<Integer,String>`。
- 单测（`SubtitleTranslatorTest`，使用 `testImplementation org.json` 真实 `JSONObject`）：blank、缺失 `t`、别名键、顶层数组、item 缺 `i`、非整数 `i`、`i=0`、`i=count+1`、重复 `i`、缺 `src`、`src` 不匹配（含 0-based 错位）、空 `r`、`{"t":[]}`、合法改动（含 `i=2` on count 3 且 src 匹配）、0-based 缺 0 导致 src 错位拒绝；prompt/message 测试无 JSONObject。

### 4.6 显示模式、渲染与播放器刷新

`BisubSubtitleView`：
- 新字段 `translationOnly` + `setTranslationOnly(boolean)`（invalidate）。
- `translationOnly == false`：完全保持现有双行布局/绘制/hitLayers/点词。
- `translationOnly == true`：
  - 取 `shown = translation != null && !translation.isEmpty() ? translation : original`；
  - 单层 `fitTextSize/layout`；按现有 style 背景/字号/宽度/位置绘制；
  - **alpha = 1f**（不使用 `translationAlpha`，避免唯一字幕被调暗；M3）；不绘制原文、不留 gap、不加入 `hitLayers`；
  - `onTouchEvent` 直接 `return false`（不消费、不查词）；`isPreview()` 时保持双语（不因偏好改变设置页预览）。
- 译注内联在译文行，单层/双层都随译文显示。

`PlayerTracksController.kt`：
- `applyBisubStyleIfSelected`：bisub 轨时先 `binding.bisubSubtitleView.setTranslationOnly(BisubPrefs.isTranslationOnly(context))`，再设 style/show；非 bisub 轨隐藏 bisub 视图、恢复系统字幕（不改模式）；日志加 `translationOnly`。
- 新增 `fun applyBisubDisplayMode(currentTracks: Tracks?)`：仅调用 `applyBisubStyleIfSelected(currentTracks)`，**不**重建 caption menu、不写 `caption_user_set_key`（M2）。
- 新增 `fun getCurrentTextTrackLanguage(currentTracks: Tracks?): String?`（或把 `getSelectedTextTrackLanguage` 提升为可调用），供 `Player.getCurrentCaptionLanguage()` 使用。

`Player.java`：
- `public void refreshBisubDisplayMode()`：`if (exoPlayerIsNull()) return; tracksController.applyBisubDisplayMode(simpleExoPlayer.getCurrentTracks());`（style-only，不调 `onTextTracksChanged`）。
- `public String getCurrentCaptionLanguage()`：`if (exoPlayerIsNull()) return null; return tracksController.getCurrentTextTrackLanguage(simpleExoPlayer.getCurrentTracks());`。
- 保持 `refreshSourcesAndSelectBilingualTrack` 现有行为（仅用于真实完成且需要重载 VTT 时）。

模式切换（`BisubDetailController`）：
- 写 `BisubPrefs.setDisplayMode(mode)`；若播放器正在播放本视频 → `player.refreshBisubDisplayMode()`（当前选中 bisub 轨立即切换；非 bisub 轨不被强制切轨、不重建 source）；若未播放/非 bisub 轨 → 仅保存偏好；toast 明确「对所有双语字幕生效；选中双语字幕后应用」；按钮文案更新。**不调用 `refreshSourcesAndSelectBilingualTrack`、不写 caption key**。
- 播放器未打开时模式仍持久；下次选中 bisub 轨即按偏好渲染。设置页说明「对正在显示的字幕在下次选轨/重进播放器时生效」：设置页 ListPreference 改变本身不强制刷新已显示轨（可在 `BisubSettingsFragment` 发广播/回调时再调 style-only，属可选增强；至少文档与 smoke 明示）。

### 4.7 详情页按钮、菜单、状态机与副作用分离

`BisubDetailController`：
- 状态唯一来源 `BisubUiState.ButtonFlags flags`；controller 不直接维护零散 boolean。`resolve` 用于按钮文案/启用/可见；`busy` 只在真正 start 前同步置位；`optionsDialogShowing` 只防重复打开选项/确认对话框。
- **每次 attach 的监听器隔离（R-4）**：
  - `attach(info)`：若已有 `currentListener` → `manager.detachButton(currentListener)`；`generation++`；`flags.resetForAttach()`；`optionsDialogShowing=false`；创建捕获 `gen=generation` 的新 `ButtonListener`（callbacks 先检查 `alive && gen==generation && currentInfo!=null`，否则直接 return）；设为 `currentListener`；调用 `attachButton(info, currentListener)`。
  - `release()`：`alive=false`；`generation++`；`detachButton(currentListener)`；`currentListener=null`；清 flags。
  - 旧视频/旧 attach 的排队回调因 generation 不匹配被丢弃，不会在切换视频后误触发刷新/切轨（R-4）。
- 点击：
  ```java
  if (currentInfo == null || !alive || optionsDialogShowing || flags.isBusy()) return;
  if (manager.hasCompletedTranslation(currentInfo)) showTranslationOptionsDialog();
  else showProfileDialog(R.string.bisub_picker_title);
  ```
- 事件 → flags 转换表（controller 在每事件后 `applyButtonState()`：`ButtonState s = flags.resolve(hasTranslation, isTranslationOnly)` → 文案/启用/可见）：

| 事件 | flags 更新 | 按钮/副作用 |
|---|---|---|
| `attach` | `resetForAttach()`；`attachButton` 触发后续回调 | 由随后回调决定；Done 且非校对中 → `onFinished(true)`（observed=false）→ 仅设 label，无刷新/切轨 |
| `onStarting` | `onStarting()` | `TRANSLATING` 准备中…；`observedTranslation=true`；`busy=false` |
| `onProgress` | `onProgress()` | `TRANSLATING` xx%；`observedTranslation=true` |
| `onProofreadStarting` | `onProofreadStarting()` | `PROOFREADING` 校对中…；`observedProofread=true`；`busy=false` |
| `onProofreadProgress` | `onProofreadProgress()` | `PROOFREADING` 校对中 xx%；`observedProofread=true` |
| `onFinished(true)` | `boolean apply = flags.onFinished(true)` | 清 translating/proofreading/busy/observed/failed → `DONE_*`；若 `apply && playerSameVideo`：`track=activeBilingualTrackLanguage(info)` 非空 → `refreshSourcesAndSelectBilingualTrack(track)`（A9：无论此前选中哪条字幕轨都切到 active bisub 并写 caption key）+ `refreshBisubDisplayMode()`；否则仅 setDoneLabel（不写 key） |
| `onFinished(false)` | `onFinished(false)` | 清 translating/proofreading/busy/observed；`failed=true` → `FAILED`/重试；现有 toast |
| `onProofreadFinished(true)` | `boolean apply = flags.onProofreadFinished(true)` | 清 proofreading/translating/busy/observed/failed → `DONE_*`；若 `apply && playerSameVideo`：`activeTrack=activeBilingualTrackLanguage(info)`、`selected=player.getCurrentCaptionLanguage()`；仅当 `activeTrack!=null && selected!=null && selected.equalsIgnoreCase(activeTrack)` → `refreshSourcesAndSelectBilingualTrack(activeTrack)`（重载新 VTT），否则 `refreshBisubDisplayMode()`；无 legacy fallback；toast done |
| `onProofreadFinished(false)` | `onProofreadFinished(false)` | 清 proofreading/translating/busy/observed；`failed=false` → `DONE_*`；toast failed；不刷新、不删 `.reviewed` |
| `onIdle` | `onIdle()` | `IDLE`/双语；清 busy/observed |
| `onUnavailable` | `onUnavailable()` | `HIDDEN`；清 busy/observed |

- **caption key 边界（A9 精确表述）**：controller **不直接写** `caption_user_set_key`。只有 A9 保留的既有路径——**用户在场观察到翻译完成**（`onFinished(true)` 返回 `apply=true`）且**播放器正在放本视频**——会调用 `Player.refreshSourcesAndSelectBilingualTrack(activeTrack)`，**无论此前选中哪条字幕轨**，都会选中 active bisub 轨并由 `Player` 写 `caption_user_set_key`（`Player.java:543-546`）；这会改变全局字幕偏好，下次播放可能优先选该 bisub 轨。显示模式选择、attach 重放、校对完成（仅当 selected 已是 active bisub 轨时刷新并写同值）不写；smoke 9 按此表述。
- `onFinished(true)` 刷新仅当 `apply` 为真；不因 attach 重放而刷新/切轨/写 caption key。
- 按钮文案：`IDLE` 双语；`TRANSLATING` 准备中/xx%；`PROOFREADING` 校对中…/校对中 xx%；`DONE_BILINGUAL` 双语；`DONE_TRANSLATION_ONLY` 译文；`FAILED` 重试；`HIDDEN` 隐藏。
- `showTranslationOptionsDialog()`：
  - `optionsDialogShowing=true`；`setOnDismissListener` 清 false；items 顺序按 `BisubUiState.OPTION_*`；当前模式项前缀 `✓ `；标题 `双语字幕`。
  - **只显示译文 / 双语**：写 `BisubPrefs.setDisplayMode`；若播放器正在放本视频 → `player.refreshBisubDisplayMode()`（仅 style-only；当前非 bisub 轨不切轨、不重建）；toast `bisub_toast_display_mode_saved`（全局 + 只显示译文时点词提示）；`applyButtonState()`；不写 caption key。
  - **全文校对**：
    * `!manager.isProofreadSupported(info)` → toast unsupported；return；
    * `!manager.hasCompletedTranslation(info)` → toast 需先翻译；return；
    * `manager.isProofreading(info)` → toast busy；return；
    * 始终弹确认框：非已校对 → `bisub_proofread_confirm_message`（再次调用 LLM、耗时/费用约增加、长视频可能数分钟、**开始后不可取消（最长约 10 分钟）**、失败保留原译文）；已校对 → `bisub_proofread_again_message`（含同样的成本/不可取消/失败回退说明）；正按钮 `bisub_proofread_confirm_ok`；取消仅清 `optionsDialogShowing/busy`。
    * 确认后 `flags.setBusy(true)`；`manager.startProofread(info, currentListener)`；返回 false → `flags.setBusy(false)` + toast 失败并 `applyButtonState()`；成功 → 回调进入 `PROOFREADING`。
  - **重新翻译**：
    * `manager.isProofreading(info)` → toast busy；return；
    * `showProfileDialog(R.string.bisub_retranslate_picker_title)`；cached→`confirmRetranslate`、uncached→`startTranslationWithProfile`；
    * uncached 分支：`flags.setBusy(true)`；`if (!manager.startTranslationWithProfile(info, currentListener, profile)) { flags.setBusy(false); toast busy; }`；成功由 `onStarting` 接管；
    * `confirmRetranslate` 正按钮：先 `manager.isProofreading(info)` → toast busy return；`if (!manager.deleteTranslationCache(info, profile))` → toast busy return；`flags.setBusy(true)`；`if (!manager.startTranslationWithProfile(...))` → `flags.setBusy(false)` + toast busy；不忽略返回值；`startTranslationWithProfile` 已在切 active 前检查（M7）。
    * 确认文案：若 `BisubPrefs.load(appContext).autoProofread` 为真，在 `bisub_retranslate_message` 后追加 `bisub_retranslate_proofread_note`（翻译完成后将自动全文校对，额外耗时/费用）（M6）。
- 多 profile：菜单只针对 active profile 缓存；active 无缓存而其他 profile 有缓存时按钮行为同现状（未翻译态 → 服务选择；选择已缓存 profile 走现有确认/重译或使用流程），不扩展。
- `showProfileDialog(@StringRes int titleRes)`：参数化标题；无译文入口传 `bisub_picker_title`；重新翻译传 `bisub_retranslate_picker_title`；所有 dismiss/取消路径清 `optionsDialogShowing`；`startTranslationWithProfile` 返回 false 时 `flags.setBusy(false)` + toast busy。
- 菜单文案：`全文校对` 项在 `manager.isProofread(info)` 时显示 `bisub_option_proofread_done`（「全文校对（已校对）」），否则 `bisub_option_proofread`；两者点击都走确认框（已校对用 again 文案）。

### 4.8 文案清单（新增/修改）

默认英文 + `values-zh-rCN`；Task 1 一次性加入（与使用同提交；`bisub_toast_ready` 与 `notifyReady` 同提交）：

- 设置：`bisub_auto_proofread_title` / `_summary`（默认关、仅 LLM、约 +50%–100% 成本/耗时、失败保留初译）；`bisub_display_mode_title` / `_summary`（全局；对正在显示的字幕在下次选轨/重进播放器时生效）；entries/values arrays。
- 菜单：`bisub_options_title`（双语字幕）、`bisub_option_translation_only`（只显示译文）、`bisub_option_bilingual`（双语）、`bisub_option_proofread`（全文校对）、`bisub_option_proofread_done`（全文校对（已校对））、`bisub_option_retranslate`（重新翻译）、`bisub_option_current_format`（"✓ %1$s"）。
- 按钮：`bisub_button_bilingual`（双语）、`bisub_button_translation_only`（译文）、`bisub_button_proofreading`（校对中 %1$d%%）、`bisub_button_proofreading_starting`（校对中…）。
- 确认：`bisub_proofread_confirm_title`、`_message`（成本/耗时/开始后不可取消/失败回退）、`bisub_proofread_again_message`（已校对过再次校对，同样含成本/不可取消/失败回退）、`bisub_proofread_confirm_ok`（开始校对）；`bisub_retranslate_proofread_note`。
- Toast：`bisub_toast_proofread_done`、`bisub_toast_proofread_failed`、`bisub_toast_proofread_unsupported`、`bisub_toast_proofread_busy`、`bisub_toast_proofread_auto_failed`、`bisub_toast_display_mode_saved`（含全局/点词提示）。
- Picker：`bisub_retranslate_picker_title`（重新翻译：选择翻译服务）。
- `bisub_toast_ready`：改为 2 参数中性文案「双语字幕已就绪（%1$d/%2$d）。点击按钮可选择显示方式、全文校对或重新翻译。」；`notifyReady` 调用去掉第三参数。
- 现有 `bisub_button_done` 保留不删（可不再使用）。

### 4.9 测试与状态矩阵

| 测试类 | 覆盖 |
|---|---|
| `BisubUiStateTest`（纯，Android-free） | `resolveButton`：hidden、idle、translating、**自动校对中**（hasTranslation=false, translating=true, proofreading=true → PROOFREADING）、手动校对中、done bilingual/translation-only、failed；`shouldApplyCompletionSideEffects`；`OPTION_*` 顺序/COUNT；`normalizeDisplayMode`；**顺序转换**：`onStarting→onProgress→onFinished(true)` 清空且返回 activity；auto-proofread attach（resetForAttach→proofreading→onFinished(true)）返回 true 且 DONE；`onFinished(false)→onStarting` 清 failed→成功 DONE；`onProofreadFinished(false)` 清 proofreading/busy 且 DONE；`onProofreadFinished(true)` 返回 true；`onIdle`/`onUnavailable` 清空；`busy` 置位/回调清除。 |
| `BisubProofreadLogicTest`（纯，Android-free） | `buildReviewWindows`：30 行/500 字→1 窗；61 行短句→2 窗；1200 行短句→多窗每窗≤60；100 行>6000 字→多窗；上下文≤10；首行必进；每行只校一次；`applyReviewChanges`：合法/空/等值/回退源/150/250 字 draft 合法修正接受、2× 扩写拒绝/越界/多条注/半全角注/CJK>24 或总字符>60 拒绝/混合；`loadReviewSnapshot`：round-trip、时间戳、原文隔离、内联译注、坏缓存 null；译注 marker/count/limit/目标语言 token（Chinese/zh/zh-CN/Zhuang）。 |
| `SubtitleTranslatorTest`（JVM；parser 用 org.json test dep） | 译注 prompt（中/英 marker、首次出现、长度、不站队、规则 4/6 不冲突）；proofread prompt（changed-only + `src` echo、译注、不改写正确行）；`buildProofreadUserMessage`（Map：title/before/lines/after、i 从 1、src、顺序）；`parseProofreadChanges(content, sources)`：blank、缺 `t`、别名键、顶层数组、缺 `i`、非整数 `i`、`i=0`、越界、重复、缺 `src`、`src` 不匹配（含 0-based 错位）、空 `r`、`{"t":[]}`、合法改动（含 `i=2` on 3 行且 src 匹配）；现有 4 项 Retry-After/context-limit 回归。 |

> 说明：`BisubProofreadLogic`/`BisubUiState` 无 Android 依赖，保证 JVM 单测不触发 `BisubManager` 的 `Looper` 静态初始化（BL-2）；`SubtitleTranslator` 现有测试已能在 JVM 加载（无 Handler 静态初始化）；`org.json` test dep 仅用于 parser 单测（BL-3）。

## 5. 任务分解

> 环境：本地无 JDK 25/Android SDK，无法运行 Gradle；每个任务在 `/root/Projects/.cache/sync-571/PipePipeClient`（`bypipe-rebase`）按 TDD 写测试与实现，本地做 `git diff --check`/静态检查；编译与单测由分支 CI 验证。测试文件与实现同一提交；若 CI 失败按日志修复。每个任务结束提交（`0079`–`0083`）；全部完成后统一重新 `format-patch` 并更新 `patches/`、验证 `git am`。

### Task 1：配置、纯 UI 状态、显示模式偏好、设置页与文案

**交付物：** 新设置项可保存/读取；显示模式偏好/归一化；按钮状态/选项顺序纯 helper；所有新文案 default + zh-rCN；`testImplementation org.json`。

**文件：** `BisubPrefs.java`、`BisubUiState.java`（新增）、`bisub_settings.xml`、`settings_keys.xml`、`strings.xml`（两套）、`app/build.gradle`、`BisubUiStateTest.java`（新增）。

**步骤：**
- [x] 写 `BisubUiState`（Android-free）：`ButtonState`、`resolveButton` 优先级、`ButtonFlags` 状态机（所有事件/终态清理/`onFinished`/`onProofreadFinished` 返回 observed activity）、`shouldApplyCompletionSideEffects`、`OPTION_*`、`DISPLAY_MODE_*`、`normalizeDisplayMode`。
- [x] 写 `BisubUiStateTest`（TDD）：状态矩阵 + 顺序转换（auto-proofread attach→finish、fail→retry→success、proofread finished、busy/dialog、attach reset）、选项顺序、归一化。
- [x] `settings_keys.xml` 增加 `bisub_auto_proofread_key`、`bisub_display_mode_key` 及 entries/values 数组；`bisub_settings.xml` 增加 Switch（默认 false）与 ListPreference（默认 bilingual，含 summary/成本说明）。
- [x] `BisubPrefs.Config` 增加 `autoProofread`；`configOf` 读取；`freeEngineConfig` 传 false；检查所有 `new Config(` 调用点；`getDisplayMode/setDisplayMode/isTranslationOnly` 委托 `BisubUiState`；**不添加 caption key 写入方法**。
- [x] 增加 §4.8 全部字符串（英文 + zh-rCN）；`app/build.gradle` 加 `testImplementation 'org.json:json:20240303'`（确认 Maven 可用；CI 验证）。
- [x] 静态检查：XML parse 两套 strings/settings；`git diff --check`；提交 `0079: Add proofread/display-mode preferences and UI state helpers`。
- [x] 验收：CI 编译 + `BisubUiStateTest` 绿；默认 `autoProofread=false`、模式 `bilingual`；无资源缺失。

### Task 2：纯校对逻辑（窗口/快照/守卫/译注）与测试

**交付物：** `BisubProofreadLogic`（Android-free）全部纯逻辑与 `BisubProofreadLogicTest`；不触碰 `BisubManager` 静态初始化。

**文件：** `BisubProofreadLogic.java`（新增）、`BisubProofreadLogicTest.java`（新增）。

**步骤：**
- [x] 写失败测试（`BisubProofreadLogicTest`）：§4.9 中 `BisubProofreadLogicTest` 全部用例（窗口、上下文、单窗条件、守卫、译注 normalize/length、快照 round-trip、目标语言 token）。
- [x] 实现常量与 `ReviewWindow`（显式构造器、checkstyle suppress）、`buildReviewWindows`（单窗仅 ≤60 行且 ≤12000 字符；否则 60/6000 + 上下文 10）、`ReviewSnapshot` + `loadReviewSnapshot`（读回两行 VTT、原文隔离、坏缓存返回 null）。
- [x] 实现 `applyReviewChanges`（越界/空/等值/回退源/长度 `min(600, max(200, draft+100))`/译注条数/`noteExceedsLimit`：每注 CJK≤24 且总字符≤60）；实现 `noteMarker`（中文 token 判定）、`countTranslatorNotes`（半/全角/大小写归一）、`noteExceedsLimit`/`maxTranslatorNoteLength`。
- [x] 静态检查/测试引用核对；提交 `0080: Add Android-free proofread logic and tests`。
- [x] 验收：CI `BisubProofreadLogicTest` 全绿；不加载 `BisubManager`/`BisubPrefs`。

### Task 3：翻译译注 prompt、校对 prompt/消息/严格解析与传输 helper

**交付物：** LLM 字幕 prompt 带译注规则；校对 prompt、`buildProofreadUserMessage`、严格 `parseProofreadChanges`、`proofreadBatch`；共享 chat 请求 helper；测试。

**文件：** `SubtitleTranslator.java`、`SubtitleTranslatorTest.java`。

**步骤：**
- [x] 写测试：译注 prompt（中/英 marker、首次出现、长度、不站队、规则 4/6 不冲突）；proofread prompt；`buildProofreadUserMessage`（纯 Map）；`parseProofreadChanges` 严格矩阵（真实 org.json）；现有 4 项回归。
- [x] 修改 `buildSubtitlePrompt(int count, String targetLanguage)`：规则 4 改写 + 规则 7；`translateBatch` 传 `cfg.targetLanguage`。
- [x] 新增 `buildProofreadPrompt(int count, String targetLanguage)`、`buildProofreadUserMessage(ReviewWindow)`、`buildProofreadPayload`（private，JSONObject + temperature 0.2）、`parseProofreadChanges(content, sources)`（严格：blank/缺 t/别名/顶层数组/缺 i/非整数/越界/重复/缺 src/src 不匹配/空 r 抛 JSONException；`{"t":[]}` 合法；无位置/0-based 修正；`i=2` on 3 行+匹配 src 合法）、`proofreadBatch`。
- [x] 抽取 `executeChat(cfg, payload, logLabel, lineCount)`（`readTimeoutSeconds=max(60, lineCount*2)`）；`translateBatchLlm` 传 `batch.size()` 且行为不变；`proofreadBatch` 传 `window.sources.size()`；`extractTranslations` 仅保留给翻译，校对不复用。
- [x] 静态检查；提交 `0081: Add translator notes prompt and strict proofread request/parser`。
- [x] 验收：CI `SubtitleTranslatorTest` 全绿；现有翻译行为无回归。

### Task 4：校对引擎、`.reviewed` 生命周期与自动/手动校对（BisubManager）

**交付物：** 原子校对编排、窗口并发/预算/重试/二分、`.reviewed` 清理、自动 hook、手动 `startProofread`、listener/状态清理、删除/重译守卫、自动失败 toast。

**文件：** `BisubManager.java`、`strings.xml`（两套，`bisub_toast_ready`/`bisub_toast_proofread_auto_failed` 与调用同提交）、`README/ARCH` 暂不改。

**步骤：**
- [x] `CacheTarget.reviewedFile`、`cacheKeyOf(File)`、`hasCompletedTranslation/isProofread/isProofreading/isProofreadSupported`；`ButtonListener` 默认回调；`REVIEW_IN_FLIGHT`/`LAST_REVIEW_PROGRESS`；`notifyProofreadProgress/Finished`；`registerListener`（校对中优先重放/投递 `onProofreadStarting`，不重复投递）/`attachButton`/`startTranslation`（校对中直接 return 不回调）/`startTranslationWithProfile`（返回 boolean；先查 `isProofreading(info)` 且所选 profile target key 在 `REVIEW_IN_FLIGHT`）/`deleteTranslationCache`/`deleteCachedSubtitle`（cacheKey 还原+拒绝校对中）适配。
- [x] 实现 `ReviewJob`（daemon window pool、最大 2 次、Retry-After、Truncated 二分+索引偏移、Config abort、deadline、InterruptedException/ExecutionException 处理、finally shutdownNow）与 `runProofread`（副本、按序合并、进度、原子 outcome）。
- [x] 实现 `proofreadTarget`（读 snapshot→副本校对；仅 complete 时提交 VTT→meta→reviewed，`.reviewed` 失败只日志；提交前失败不写任何文件；返回 complete 布尔）。
- [x] 自动 hook：`generateAndCache` 开头删 `.reviewed`；完成后按 `autoProofread && LLM` 运行；仅 complete 时替换 map/写 VTT；**`.reviewed` 的写入点精确放在现有 `writeMetaQuietly(...)`（BisubManager.java:1218）之后、`atomicWriteCache(doneFile, "")`（:1219）之前**，用 try/catch 包住（写失败只日志、`.done` 仍落地）；失败保留初译 + auto-failed toast；`isDone` stale 与 `listCachedSubtitles` 不完整分支删 `.reviewed`；`notifyReady` 改 2 参数中性文案（两 locale 同步）。
- [x] `startProofread` worker `catch Throwable` + `finally` 清理 + 必然回调，`Error` 回调后重抛；完成顺序写盘→remove in-flight→notify（listener 先 remove 再 post）；fresh start 不额外 post `onProofreadStarting`（由 `registerListener` 投递）；`busy` 状态不在此层。
- [x] 静态检查/编译错误排查；提交 `0082: Add atomic full-text proofread engine and reviewed-state lifecycle`。
- [x] 验收：CI 编译通过；`BisubProofreadLogicTest`/`SubtitleTranslatorTest` 回归；静态审查原子性/清理/顺序/并发路径。

### Task 5：详情页菜单、校对/重译交互与显示模式渲染（Controller + View + Player）

**交付物：** 四选项菜单、确认/toast、重新翻译守卫、完成副作用分离、style-only 显示模式刷新、只显示译文渲染（alpha 1f）、点词禁用。

**文件：** `BisubDetailController.java`、`BisubSubtitleView.java`、`PlayerTracksController.kt`、`Player.java`、`BisubUiStateTest.java`（若新增 helper 补测）。

**步骤：**
- [x] `BisubSubtitleView`：`setTranslationOnly`；单层译文（fallback 原文）alpha 1f；无 hitLayers；`onTouchEvent` false；预览双语。
- [x] `PlayerTracksController`：`applyBisubStyleIfSelected` 设 mode；新增 style-only `applyBisubDisplayMode(tracks)` 与 `getCurrentTextTrackLanguage(tracks)`；`Player.refreshBisubDisplayMode()`、`getCurrentCaptionLanguage()`（不调完整 `onTextTracksChanged`、不写 caption key）。
- [x] `BisubDetailController`：
  - 使用 `BisubUiState.ButtonFlags` 作为唯一状态；每次 `attach` detach 旧 listener + generation++ + 新 listener + `resetForAttach`；所有回调检查 `alive && gen==generation`；`busy` 仅在真正 start 前置位/失败或回调清除；`optionsDialogShowing` 防重复打开并在所有 dismiss 路径清除；
  - 使用 `flags.resolve` 设置按钮文案/启用/可见；`onFinished(true)` 用 `flags.onFinished(true)` 返回值（observedTranslation||observedProofread）决定刷新；`onProofreadFinished` 用返回值；终态必须清 proofreading/translating/busy/observed/failed（R-2/R-3）；
  - 无译文→`showProfileDialog(bisub_picker_title)`；有译文→`showTranslationOptionsDialog` 四项顺序/当前 ✓；
  - 模式选择：写偏好 + `refreshBisubDisplayMode()`（仅播放中本视频）+ toast（全局/点词提示）+ 更新 label；不切轨/不写 caption key；
  - 全文校对：支持性/已缓存/校对中检查 → 始终确认（未校对用含成本/耗时/不可取消/失败回退的 confirm，已校对用 again 文案同样含成本/不可取消/失败回退）→ `startProofread`；菜单项按 `isProofread` 显示「全文校对（已校对）」；`onProofreadStarting/Progress/Finished` 与 `onFinished` 刷新规则（§4.7；仅匹配 selected active bisub 轨刷新；否则 style-only；无 legacy fallback）；
  - 重新翻译：校对中阻止；profile picker；`confirmRetranslate` 查校对中/删除返回值/`startTranslationWithProfile` 返回值；自动校对开启时确认文案追加提示；所有 dismiss 清 `optionsDialogShowing/busy`；
  - `attach` 重放不触发完成副作用；controller 不直接写 caption key（仅 A9 Player 路径）；`onFinished(true)` 仅 observed 时刷新；`onProofreadFinished(true)` 按 §4.7。
- [x] 静态检查（菜单顺序、字符串、回调、状态矩阵 helper）；提交 `0083: Add detail options menu, proofread UX and translation-only rendering`。
- [ ] 验收：CI 编译 + 全部单测；独立 code review；手动 smoke 清单（§6.3）待真机。（CI、单测与独立 review 已过；真机 smoke 仍待做，见 §6.3）

### Task 6：补丁生成、文档、CI 与验收

**交付物：** `patches/` 重新生成（81 个；新提交对应 `0077-0079-…` … `0081-0083-…`）；`git am` 干净；README/ARCH 更新；分支 CI 绿；独立 code review PASS；APK 静态检查；计划执行记录。

**步骤：**
- [x] 确认 `bypipe-rebase` 提交顺序 0079–0083；`git format-patch --start-number=1 994c63d..HEAD -o new-client-patches`；替换 `patches/`；在干净 `994c63d` 上 `git am patches/*.patch` 成功且树与 `bypipe-rebase` HEAD 一致；确认 `patches-extractor/` 4 个不变。
- [x] 更新 `README.md`：功能（全文校对/显示模式/译注/重译/只显示译文）、默认关/成本/只 LLM/旧缓存可手动校对、显示模式全局与不查词限制、补丁计数 81；`docs/ARCHITECTURE.md`：管线、`.reviewed`、窗口/守卫/原子性、显示模式/Player 刷新、测试索引、补丁计数。
- [x] 提交 `patches/` 与 docs 到功能分支；push 触发 CI validation；修复编译/单测/资源错误直至全绿。
- [x] 独立 code review（功能/并发/缓存/提示词/UI 状态/边界）→ 修复 → 复评 PASS。
- [x] 下载 validation APK 静态检查（包名/版本/签名/关键类/资源）；记录结果。
- [x] 更新计划执行记录/checkboxes；提交文档。
- [x] 验收：CI 绿、单测全绿、独立 review PASS、APK 静态检查通过；明确未验证项（真机、真实 LLM 译注/校对质量、播放器交互、旋转）。

### Task 7（需另行授权）：合并与发布 bypipe-5

- [x] 用户明确批准执行并另行批准发布后：
  - 合并实现 PR 到 main（GitHub 网页/API "Create a merge commit" → web-flow 签名，绿色 ✅）；**合并即视为发布授权**（因会改动 `patches/**` 指纹触发 schedule 自动发布）；合并前检查 queued/in-progress schedule；合并后立即 dispatch `publish_release=true` 并取消抢跑 run。
  - 验证 release/APK/签名/`.upstream-state`；发布说明包含全文校对/显示模式/译注、默认关/成本、已知限制。
- 未获发布授权前**只保留功能分支与 CI 产物**，不合并 main、不发布。

## 6. 验收标准与测试矩阵

### 6.1 自动测试（CI 执行，`testDebugUnitTest --tests "org.schabi.newpipe.bisub.*"`）

| 测试 | 覆盖（权威矩阵同 §4.9） |
|---|---|
| `BisubUiStateTest` | `resolveButton` 全矩阵（hidden/idle/translating/auto-proofread/manual-proofread/done×2/failed）；`shouldApplyCompletionSideEffects`；`OPTION_*` 顺序/COUNT；`normalizeDisplayMode`；**ButtonFlags 顺序转换**（auto-proofread attach→finish 返回 activity 且 DONE、fail→retry→success 清 failed、`onProofreadFinished(false/true)` 清 proofreading/busy、`onIdle`/`onUnavailable` 清空、`busy` 置位/回调清除） |
| `BisubProofreadLogicTest` | 窗口（30 行/500 字→1 窗、61 行→2、1200 短行→多窗≤60、长字符→多窗、上下文≤10、首行必进、每行只校一次）；守卫（合法/空/等值/回退源/150+250 字 draft 合法修正接受、2× 扩写拒绝/越界/多条注/半全角/CJK>24 或总>60/混合）；快照 round-trip/原文隔离/内联译注/坏缓存；译注 marker/count/limit/目标语言 token |
| `SubtitleTranslatorTest` | 译注 prompt 中/英（含长度/首次出现/不站队/规则 4/6 不冲突）；proofread prompt（changed-only+`src` echo/不改写正确行）；`buildProofreadUserMessage`（Map：title/before/lines/after、i 从 1、src、顺序）；`parseProofreadChanges(content, sources)`（blank/缺 t/别名/顶层数组/缺 i/非整数/i=0/越界/重复/缺 src/src 不匹配/空 r/空 t 合法/合法改动含 i=2 on 3 行+匹配 src）；现有 4 项回归 |

> 本地无 Gradle/JDK25；以上由分支 CI 执行。若测试发现新的 Android 依赖，按“把纯逻辑抽到 Android-free helper”处理并在计划修订记录，不删除测试、不伪造本地通过。

### 6.2 CI/构建门禁

1. 分支 validation run：`check-upstream`、`build`、`Verify release APK signature`、`Run bisub unit tests`、`Upload APK artifact` 全 success；`publish_release=false`。
2. 干净 `git am`：`994c63d` + `patches/*.patch`（81 个）= `bypipe-rebase` HEAD；`patches-extractor/` 4 个不变。
3. XML/资源：全部 `app/src/main/res/**/*.xml` 解析；新字符串 default + zh-rCN 均存在；无重复 `</resources>`；`bisub_toast_ready` 参数个数与 `notifyReady` 匹配。
4. 独立 code review PASS（无 BLOCKER/MAJOR）。

### 6.3 手工 smoke（需用户真机/模拟器；本环境无 adb/emulator）

1. 无译文：按钮「双语」→ 点击弹服务选择；选 LLM 翻译 → 进度 → 完成；按钮「双语」；**不**因 attach 重放而自动切轨。
2. 完成态点击：菜单四项顺序与当前 ✓；「只显示译文」→（若正在放本视频且选中 bisub 轨）立即只显示译文，alpha 正常不暗；不强制切轨；无 bisub 轨时仅保存偏好并 toast；「双语」切回。
3. 译注：含双关/术语/生僻词/争议术语的行有简短 `（译注：…）`/`(TN: …)`，每行最多 1 条、长度符合 CJK≤24/总≤60、可见上下文内不重复、不泛滥；跨窗远处重复属已知限制（见 §7）；只显示译文时译注仍显示；点词查词在只显示译文时禁用且有提示，双语模式可用。
4. 手动「全文校对」：先确认（成本/耗时/开始后不可取消；已校对用 again 文案也含成本/不可取消/失败回退）→ 进度 → 成功后菜单显示已校对、播放器（若选中 active bisub 轨）重载新译文；断网/429/坏 JSON/空回复/缺 src 后原译文与 `.reviewed` 不变、toast 失败；已校对缓存重校失败仍保留原 `.reviewed`。
5. 自动校对开关（默认关）：开启后新翻译显示校对进度；失败保留初译 + toast「已保留初译，可手动重试」；无 `.reviewed`；关闭后无额外调用。
6. 「重新翻译」：选缓存 profile → 确认（开启自动校对时注明追加校对）→ 删除 `.vtt/.done/.meta/.reviewed` → 重译；选未缓存 profile → 直接启动并切 active；校对中点击被阻止；`startTranslationWithProfile` 返回 false 时 toast busy 且 active 不变；删除失败不启动。
7. 免费引擎：翻译可用；「全文校对」提示仅 LLM；无译注。
8. 旧缓存（bypipe-4，无 `.reviewed`）：直接手动全文校对，不重译；成功后 `.reviewed` 写入；重译/删除缓存后无 `.reviewed` 残留；不完整缓存被清理时 `.reviewed` 同步删除。
9. 多 profile/播放器其他视频：菜单作用于 active profile；模式切换只 style-only 刷新，不切轨/不重载；校对完成只在播放器正放本视频且选中 active bisub 轨时重载，其余仅刷新样式；**A9 用例**：播放器正放本视频、当前选中普通/其他字幕轨时翻译完成 → 自动切到 active bisub 轨并由 Player 写 `caption_user_set_key`（下次播放可能优先 bisub，属既有行为）；校对完成且当前选中非 active 轨 → 不切轨/不写 key；controller 不直接写 caption key；旋转/重进/切换视频后状态正确（attach detach 旧 listener、generation 丢弃旧回调、不触发副作用）。
10. 自动校对中旋转/重进：按钮显示校对中（不是翻译百分比），attach 仅重放校对进度；完成后按钮恢复 DONE 且（observedProofread=true）刷新播放器；校对中不能重译/删除缓存。
11. 设置页切换显示模式：保存偏好；对已显示 bisub 轨在下次选轨/重进播放器生效（summary 明示）；再次进入详情页按钮文案符合当前偏好。

### 6.4 静态/产物检查

- 包名 `com.bypipe.app`；版本按发布任务推导；签名证书 `8B:53:F9:…:9E:05`；dex 含 `BisubDetailController`/`BisubProofreadLogic`/`BisubUiState`/`SubtitleTranslator`/`BisubManager`/`BisubSubtitleView`/`BisubCacheFragment`；MainActivity 无 `configChanges`。

## 7. 风险与回滚

| 风险 | 缓解 |
|---|---|
| 校对改坏正确译文/扩写/退化成源语言 | 严格 changed-only 解析（无位置/0-based 修正）；只应用合法改动；空/回退源/超长/注过多/注超长拒绝；失败原子回退；默认关 |
| 空/坏回复被当「无改动」写 `.reviewed` | 不用 `extractTranslations`；严格 parser：blank/缺 t/别名/顶层数组/缺 i/越界/重复均抛错；只有显式 `{"t":[]}` 才无改动 |
| 部分窗口成功导致半套改动/状态不一致 | 只在 `complete` 时原子写 VTT/meta/reviewed；失败丢弃副本；原 `.reviewed` 不动 |
| 校对中任务异常导致状态卡死/线程泄漏 | worker `try/catch/finally` 清理并发回调；daemon 窗口 pool + `shutdownNow`；future 异常/中断处理；完成顺序写盘→remove→notify |
| 校对中删除/重译竞争/active 错位 | `REVIEW_IN_FLIGHT` 阻止；`delete*` 返回 false；`startTranslationWithProfile` 返回 boolean 且切 active 前检查；controller 检查返回值并 toast |
| 校对完成刷新到错误/legacy 轨 | `getCurrentCaptionLanguage()` 比对 active 轨；仅匹配时刷新该轨；否则 style-only；绝不依赖 null→legacy fallback |
| 自动校对失败静默/已校对不可见 | 自动失败 toast；菜单显示「全文校对（已校对）」；README 说明 |
| 显示模式副作用（写 caption key/强制切轨/重建 source） | 不写 caption key；只 style-only `refreshBisubDisplayMode`；不调用 `refreshSourcesAndSelect...`；非 bisub 轨不劫持；设置页可切换 |
| 只显示译文变暗/点词异常 | alpha 1f；单层不建 hitLayers；`onTouchEvent` false；toast/README 说明查词限制；预览不受影响 |
| 译注泛滥/超长/变体绕过 | prompt 限制首次/条数/长度/不站队；守卫规范化半全角/大小写/长度 ≤60/每行 ≤1；测试覆盖 |
| 旧缓存/旧 `.reviewed` 残留 | 不 bump CACHE_VERSION；`.reviewed` 在重译开始/不完整清理/删除时清除；校对失败不删；只读旧缓存可手动校对 |
| 窗口切分/索引错位 | 单窗仅 ≤60 行且 ≤12000 字；否则 60/6000；二分偏移合并；每行只校一次；测试 |
| 本地无法编译 | CI-only 门禁；纯逻辑无 Android 依赖；严格测试；独立 review；不伪造本地通过 |
| 校对启动后无取消/10 分钟阻塞 | 启动前确认含成本/耗时/**开始后不可取消（最长约 10 分钟）**/失败回退；10 分钟预算；列非目标；后续可加取消 |
| `src` echo 精确匹配脆弱 | `src.trim()` 精确匹配；模型若规范化空白/标点会拒绝该窗（重试/失败，绝不误应用）；真实模型测试若频繁失配，可放宽为空白折叠比较，但不删除 `src` 校验、不恢复位置/0-based 回退 |
| 跨窗「首次出现」无法严格保证 | prompt/README/smoke 明确为「尽量首次 + 可见上下文已注不重复」；守卫只硬限每行条数/CJK≤24/总≤60；跨窗远处可能重复，列为已知限制，后续可评估全局术语表 |
| 提交阶段 `.reviewed` 写失败 | `.vtt` 已更新但少标记（保守）；返回完成、toast done、菜单不显示已校对；下次可重校；不会误标已校对 |
| 设置页改显示模式后当前轨未即时刷新 | summary 明示下次选轨/重进播放器生效；smoke 11 验证；后续可在 Fragment 回调加 style-only |
| 旧视频/旧 attach 的排队回调误触发 | 每次 attach detach 旧 listener + generation++ + 新 listener + `resetForAttach`；回调校验 generation |
| 合并即触发 schedule 自动发 bypipe-5 | 未获发布授权不合并 main；合并即视为发布授权；合并后立即 dispatch 并取消失控 schedule run |

回滚：新增补丁 `0079`–`0083` 可整体 revert 并重新生成 `patches/`；`.reviewed`/显示模式偏好为新增 sidecar/key，旧版本忽略且不影响旧缓存；失败校对不破坏旧缓存；可关闭自动校对/改回双语。

## 8. 执行与发布流程（门禁）

1. 计划 rev.2 独立 review（技术 + 功能/UX）→ 修复 → 复评 PASS。
2. 交用户审阅本计划；用户明确批准后才开始 Task 1–6；若修改 A1–A11/范围，先更新计划再执行。
3. 实现分支基于当前 main；在 `bypipe-rebase` 追加提交 0079–0083；重新生成 `patches/`（81 个）；push 功能分支触发 CI validation；独立 code review；修复至 PASS；APK 静态检查。
4. **未获发布授权不合并实现 PR**；发布授权后按 Task 7：PR 合并（web-flow 签名）→ 立即 dispatch `publish_release=true` → 验证 release/APK/`.upstream-state`。
5. 发布后更新计划执行记录与 README/ARCH；说明未真机验证项。

## 9. 评审记录

### 第一轮（rev.1，commit ca389e6）

| Reviewer | 结果 | 关键意见 | rev.2 处理 |
|---|---|---|---|
| proofread-plan-ux | **BLOCK**（1 BLOCKER、7 MAJOR、4 MINOR） | B1 部分写盘破坏「失败回退首译」且 `.reviewed` 规则矛盾；M1 写 `caption_user_set_key` 全局副作用；M2 模式切换强制切轨/重建；M3 只显示译文用 `translationAlpha` 变暗；M4 译注无有效长度/重复限制；M5 UI 状态机不可测；M6 成本/确认不足；M7 已校对不可见/自动失败静默；minors：m1 全局模式不可发现、m2 文案不一致、m3 缺结论、m4 查词提示 | 全部采纳：原子校对；不写 caption key、不切轨、style-only 刷新；alpha 1f；译注≤60/每行 1/首次出现/规范化守卫 + 争议词澄清；新增 `BisubUiState` + 测试；校对启动确认/重译追加提示；菜单显示已校对 + 自动失败 toast；设置页显示模式 + toast/查词提示；§1 结论；中性 ready 文案 |
| proofread-plan-tech | **BLOCK**（4 BLOCKER、6 MAJOR、若干 MINOR） | BL-1 Config 私有导致 Task 2 测试不可编译；BL-2 `BisubManager` 静态 `Handler` 使 JVM 测试类初始化失败；BL-3 org.json 不在 test runtime；BL-4 复用 `extractTranslations` 对 changed-only 解析不严谨（空=无改动、缺 t、位置/0-based 回退）；M-5 startProofread 无 finally/pool 非 daemon；M-6 完成顺序/deleteCachedSubtitle key；M-7 重译守卫层/忽略删除返回；M-8 校对完成 legacy fallback/错轨刷新；M-9 单窗破坏 60 行不变量；M-10 旧 `.reviewed` 残留；minors 补丁命名/计数、schedule 竞争、字符串 arity、构造器/checkstyle、marker 归一化、规则 4 冲突、prune、startTranslation 行为、busy、ready 文案 | 全部采纳：prompt 改 String targetLanguage 不构造 Config；纯逻辑移入 Android-free `BisubProofreadLogic` + `BisubUiState`；`buildProofreadUserMessage` 纯 Map、parser 用真实 org.json 测试依赖；严格 `parseProofreadChanges`；daemon pool/finally/异常处理；写盘→remove→notify、cacheKey 还原；`startTranslationWithProfile` 返回 boolean 并先检查；校对完成比对当前 caption 轨、无 legacy fallback；单窗仅 ≤60 行；`.reviewed` 全失效路径清理；补丁 81 与 `0077-0079` 命名、schedule/合并授权、字符串同提交、构造器/checkstyle、marker token、规则 4 改写、prune 文档、startTranslation 不回调、busy 同步、ready 文案 |

### 第二轮（rev.2，commit cc779ef）

| Reviewer | 结果 | 关键意见 | rev.3 处理 |
|---|---|---|---|
| proofread-plan-ux | **BLOCK（narrow）**：rev.2 修复全部旧项；剩 1 MAJOR + 5 MINOR | MAJOR：controller flags 转换未定义（校对完成不清 proofreading、失败后 retry 不清 failed、busy 跨对话框、observation 规则不一致）；minors：caption key 表述与 A9 矛盾、已校对再校缺成本/不可取消提示、无取消未在确认中说明、译注 CJK 长度 prompt/guard 不一致 + 跨窗首次出现不可保证、设置页模式不刷新当前轨、§4.7 未写已校对菜单标签 | 全部采纳：`ButtonFlags` 状态机+顺序转换测试；终态清 flags；`onFinished/onProofreadFinished` 返回 observed activity（translation\|proofread）；busy 只在 start 前置位；attach detach+generation+reset；caption key 边界表述修正；再校确认含成本/不可取消/失败回退；确认含「开始后不可取消（最长约 10 分钟）」；译注 guard CJK≤24 且总≤60；首次出现改为「可见上下文已注不重复 + 远处限制」；设置页 summary/smoke 11；菜单按 `isProofread` 显示已校对 |
| proofread-plan-tech | **BLOCK**：rev.2 修复旧 BLOCKER/MAJOR；剩 3 BLOCKER（R-1/2/3）+ 4 MAJOR（R-4/5/6/7）+ minors | R-1 `target.title` 应为 `target.videoTitle`；R-2/R-3 终态 flags/observed 清理导致校对中卡死/自动校对重进不刷新；R-4 attach 不清 observed/旧 listener 回调；R-5 `min(200,draft+100)` 冻结长 draft；R-6 测试 `i=2` on count 3 自相矛盾且 0-based 无 0 无法识别；R-7 `executeChat` 丢 per-call timeout；minors：`.reviewed`/`.done` 顺序两写、写盘保证过强、重复 `onProofreadStarting`、`Error` 不回调、`startTranslationWithProfile` 需同时查 profile key、residual 0-based | 全部采纳：`target.videoTitle`；`ButtonFlags` 状态机 + 终态清理 + observed 合并 + attach detach/generation/reset；长度上限改 `min(600,max(200,draft+100))`；响应加 `src` echo 严格校验并更新测试（接受 `i=2`+匹配 src；`i=0`/src 不匹配拒绝）；`executeChat(cfg,payload,label,lineCount)` 保留 `max(60,lineCount*2)`；`.vtt→.meta→.reviewed→.done` 统一；写盘保证改为「提交前零写入、提交阶段只少标不误标」；`startProofread` 不重复 post；catch Throwable 后回调再重抛 Error；`startTranslationWithProfile` 查 active+所选 profile key |

### 第三轮（rev.3，commit 99a54ad）

| Reviewer | 结果 | 关键意见 | rev.4 处理 |
|---|---|---|---|
| proofread-plan-tech | **PASS**（无 blocker；4 个非阻塞 nit） | R-1…R-7 与 minors 均已解决；nit：译注 prompt「汉字≤24 或拉丁≤60」与 guard「CJK≤24 且总≤60」措辞、§6.1 矩阵未同步、`src` 精确匹配脆弱性、`.reviewed` 精确写入点 | 全部采纳：prompt/§2.1 统一为「CJK≤24 且总≤60」；§6.1 同步 §4.9；§7 增加 src 脆弱性说明；Task 4 明确 `.reviewed` 写在 `writeMetaQuietly` 与 `.done` 之间并 try/catch |
| proofread-plan-ux | **BLOCK（narrow）**：仅 A9 caption-key 表述不精确 | §10.1/L22/L414/smoke 9 把 A9 保留路径说成「选中 active bisub 轨时」；实际翻译完成路径无论此前选中哪条轨都会切到 active bisub 并写 caption key（改变全局偏好）；校对完成才要求 selected 已是 active 轨 | 全部采纳：§10.1/L22/L414 精确描述 A9 既有路径（用户在场观察到翻译完成 + 播放器正放本视频 → 无论原选中轨，切 active bisub + 写 key，改变全局偏好；显示/attach/校对完成不写）；smoke 9 增加 A9 正反用例；待 UX 复核 PASS |

### 第四轮（rev.4，commit 8a76851）

| Reviewer | 结果 | 关键意见 | 处理 |
|---|---|---|---|
| proofread-plan-ux（最终确认） | **PASS** | rev.4 的 A9 caption-key 表述（L22/§4.7/§10.1/smoke 9）、译注长度 CJK≤24 且总≤60、§6.1 同步均已一致；仅 1 个非阻塞措辞建议（A9 假设 bullet 开头先说“不写”再讲例外） | 采纳并调整 A9 bullet 措辞；无 BLOCKER/MAJOR |
| proofread-plan-tech（第三轮） | **PASS** | R-1…R-7 与 minors 均解决；4 个非阻塞 nit（译注长度措辞/§6.1 同步/src 脆弱性/.reviewed 写入点） | 已在 rev.4 全部处理；无 BLOCKER/MAJOR |

**结论：计划 review 通过，可交用户审阅；未获用户批准前不执行。**

## 10. 待用户确认（审阅时）

1. 设计假设 A1–A11（尤其 A1 显示模式全局偏好、A2 不新增译文轨、A8 内联译注、A10 只显示译文禁用点词、A11 争议词含敏感/争议性术语）是否接受。**A9 精确含义**：显示模式选择、attach 重放、校对完成不直接写 `caption_user_set_key`；但保留既有行为——用户在场观察到翻译完成且播放器正放本视频时，无论此前选中哪条字幕轨，都会自动切到 active bisub 轨并写 `caption_user_set_key`，从而改变全局字幕偏好（下次播放可能优先选该 bisub 轨）。是否接受保留该既有行为？
2. 方案 A：自动校对默认关 + 手动「全文校对」+ 预启动确认（成本/耗时/**开始后不可取消，最长约 10 分钟**/失败回退）是否符合预期；是否接受首版不做中途取消。
3. 译注格式/上限/首次出现（可见上下文去重，跨窗远处不保证）/内联显示是否接受；是否需要独立小字注（非目标）。
4. 设置页提供全局显示模式切换（对已显示轨下次选轨/重进生效）是否接受。
5. 是否批准按本计划执行（Task 1–6）；发布 bypipe-5 另行确认。


## 11. 执行记录（2026-12-29）

- **实现提交**（`/root/Projects/.cache/sync-571/PipePipeClient`，分支 `bypipe-rebase`）：`1fd0bf435`（0079）、`3c1ad36da`（0080）、`23448b572`（0081）、`643188424`（0082）、`553f35c04`（0083）。
- **补丁与验证**：`patches/` 81 个（新补丁 `0077-0079` … `0081-0083`），`patches-extractor/` 4 个未变；在干净 `994c63d` 上 `git am` 81 个补丁成功，树 `251e51ee1172253cdea4c3462f852aaa771e53f7` 与实现 HEAD 一致。主仓库功能分支 `feat/bisub-proofread-display-modes` 的补丁提交为 `030ae94`（文档提交见分支 HEAD）。
- **本地验证**：按计划环境尝试后可用临时 `GRADLE_USER_HOME=/tmp/gradle-home` 跑通（工作区磁盘紧张，未把 Gradle 缓存落在仓库）；`:app:compileDebugJavaWithJavac` BUILD SUCCESSFUL；`:app:testDebugUnitTest --tests 'org.schabi.newpipe.bisub.*'` 38 个测试全绿（`BisubUiStateTest` 10、`BisubProofreadLogicTest` 13、`SubtitleTranslatorTest` 9、`VttParserTest` 6）；全部 XML 可解析，新字符串 default/zh-rCN 齐全且占位符一致。
- **CI 最终验证**：GitHub Actions run `52520689205`（push `030ae94`）**success**：`check-upstream`、`build`（Apply client/extractor patches、Build release APK、Verify release APK signature、Run bisub unit tests、Upload APK artifact）全部成功；`publish_release=false`，未创建 release/tag。此前 run `52515476929`、`52516843839`、`52518091127` 也为 success。
- **APK 静态检查（run `52520689205` 最终 artifact）**：`com.bypipe.app`，版本 `5.7.1-ByPipe5` / versionCode `10000504` / targetSdk `36`；签名证书 SHA-256 `8B:53:F9:A0:3D:F6:E2:5A:81:4A:10:8C:B8:5F:23:0B:EE:36:35:61:97:34:05:2A:22:78:65:36:66:44:9E:05`；dex 含 `BisubDetailController`/`BisubProofreadLogic`/`BisubUiState`/`SubtitleTranslator`/`BisubManager`/`BisubSubtitleView`；新增资源 10 项；`MainActivity` 无 `configChanges`；最新 release 仍为 `bypipe-4`，无 `bypipe-5` tag。
- **独立 code review（两轮）**：
  - 第一轮 reviewer：无 BLOCKER/MAJOR；3 MINOR + 1 NIT 已修复并 PASS：①手动校对 0 改动也刷新/创建 `.meta`；②新增 `bisub_toast_proofread_needs_translation`（中英）替换误用失败文案；③translation worker 捕获 `Throwable` 先回调失败再重抛 `Error`；④proofread 进度路径不再在主线程重读/解析整份 VTT。另自行收紧：parser 拒绝对象/代码围栏后的 trailing 内容、规则 6 明示允许规则 7 译注、`zh_`/`cmn_`/`yue_` token、`noteExceedsLimit(null)` 安全。
  - 第二轮 reviewer2：无 BLOCKER/MAJOR；5 个窄竞争/边界 MINOR 已修复并 PASS：①新增 `LISTENER_LOCK` 串行化监听器注册与进度/终态回调，`registerListener` 在 review 已结束时回放 `onFinished(true)`，手动校对 worker 在 finally 调 `notifyProofreadFinished` 原子清理；②自动校对不再提前清 `REVIEW_IN_FLIGHT`，由 `notifyFinished` 在 `.done` 后统一清理；③`isDone` 缺失标记分支仅在非校对中清孤儿 `.reviewed`；④二分窗口上下文合并父级外层 tail/head 并封顶 10；⑤`attach` 后立即 `applyButtonState()`，`startTranslation` 注册后复核 `isDone` 防重复启动/`onStarting`。残留一个亚毫秒 `startProofread` join 竞争（新 listener 收到 `onFinished(true)` 而非 `onProofreadFinished(true)`，不会卡死，仅少一次刷新/toast），不阻塞。
- **未验证项**：§6.3 真机 smoke 1–11（真实交互、旋转/重进、点词禁用、真实 LLM 译注质量与校对效果、免费引擎提示、播放器选中轨刷新、设置页显示模式在下次选轨生效）；真实 release 发布 `bypipe-5`（Task 7 需另行授权）。


## 12. 发布记录（`bypipe-5`，2026-12-29）

- **授权与合并**：用户批准发布；实现 PR #4（`feat/bisub-proofread-display-modes` → `main`）PR 校验 run `52537951767` success 后，以 **Create a merge commit** 合并：merge commit `aef9a85aa94c8f84d37defccc63a7074dc5d84b6`（committer `GitHub`，`verification.verified=true`，author `Yutsuki`）。
- **发布执行**：合并后 push 校验 run `52539578588` success（`publish_release=false`，验证构建）；随即 dispatch `build.yml` `publish_release=true`（run `52539615039`，ref `main`）success：Build release APK、Verify release APK signature、Run bisub unit tests、Upload APK artifact、Verify release tag is unused、Create release、record-state 全部成功；发布完成于 14:30 UTC，未出现抢跑 schedule（下一 cron 16:17 UTC）。
- **发布产物**：tag `bypipe-5` 指向 `aef9a85aa94c8f84d37defccc63a7074dc5d84b6`（web-flow 签名，Verified ✅）；Release `ByPipe 5.7.1-ByPipe5`（2026-12-29T14:30:40Z）含 4 个 ABI APK；发布说明已补充全文校对/显示模式/译注、默认关、成本与不可取消、已知限制、构建与证书信息。
- **发布 APK 验证**（下载 release 的 `arm64-v8a` 资产）：`com.bypipe.app`，`5.7.1-ByPipe5` / versionCode `10000504` / targetSdk 36；证书 SHA-256 `8B:53:F9:A0:3D:F6:E2:5A:81:4A:10:8C:B8:5F:23:0B:EE:36:35:61:97:34:05:2A:22:78:65:36:66:44:9E:05`；dex 含 6 个关键类；新增资源 10 项；与 validation APK 一致。
- **上游状态**：`record-state` 提交 `1471251` 更新 `.upstream-state`：client `994c63ddd3596e713557ba0db6caec796c705f24`、extractor `3f0e7424adbfa2656668c7055dcbfe7aa81f1b27`、`status=success`、`patch_hash=c58870ab73506a58e94e2952f18980f0ecec5bb90edde804e412075c31be6ca6`。
- **仍未验证**：真机 smoke 1–11（旋转/重进、点词禁用、播放器选轨刷新、设置页显示模式下次生效）、真实 LLM 译注质量与校对效果、真实免费引擎提示交互。
