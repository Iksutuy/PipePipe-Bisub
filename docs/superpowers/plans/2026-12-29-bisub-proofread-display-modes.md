# ByPipe 双语字幕：全文校对、译文/双语显示与译注 实现计划

> **面向 AI 代理的工作者：** 必需子技能：使用 `subagent-driven-development`（推荐）或 `executing-plans` 逐任务实现此计划；步骤使用 `- [ ]` 复选框跟踪进度。本计划经独立 review 通过并交用户审阅后，才允许开始执行（当前状态：**仅计划，未改产品代码**）。

**目标：** 在现有 LLM 双语字幕管线之后增加可选的全文校对，在详情页「双语」按钮上提供「只显示译文 / 双语 / 全文校对 / 重新翻译」选项，并让对争议词、专业名词、生僻词、双关语等必要内容带简短译注。

**架构：** 不改变 VTT 两行结构（原文行 + 译文行）与按原文去重的缓存模型；译注内联在译文行末尾。新增 `.reviewed` sidecar 与「全文校对」第二遍（窗口 + 上下文 + 只返回改动行），默认关闭、LLM-only、失败回退初译。「只显示译文」作为全局显示偏好，由 `BisubSubtitleView` 跳过原文层，复用现有单条 bisub 字幕轨。详情页按钮根据是否存在译文切换「翻译服务选择」与「已翻译选项菜单」。

**技术栈：** Android Java（`org.schabi.newpipe.bisub`）、Kotlin 播放器控制（`PlayerTracksController.kt`）、ExoPlayer 2.x、OkHttp、`org.json`、JUnit 4；构建/单测门禁为 GitHub Actions；patch 工程（`patches/` 为唯一事实来源）。

**规格：** 本计划即规格；需求来自 2026-12-29 用户确认：选方案 A（LLM 可选开关、默认关、只校字幕、失败回退首译）；译文已存在时显示「只显示译文、双语、全文校对、重新翻译」；对争议词/专业名词/生僻词/双关语等加译注；先写计划、独立 review 后交用户审阅，再决定执行。

**状态：** 待独立 review + 用户审阅；未开始实现；未生成新补丁；未发布。

## 全局约束

- 用户明确：全文校对采用 **方案 A**——LLM 专用、可选开关、**默认关**、首版只针对字幕；校对失败/超时不得破坏已完成的初译。
- 不改变已有 `patches/0001`–`0076`；新功能以新提交/新补丁（`0079` 起）追加，最后重新 `format-patch`、验证干净 `git am` 并更新补丁计数。
- 不改变 VTT 两行结构与按唯一原文去重的 `translationMap`；译注内联在译文行，不新增第三行/不改 `VttParser` 格式。
- 免费/传统 MT 引擎（google/microsoft/deepl/libre/baidu/niutrans）不执行全文校对，也不生成译注；菜单点击时给出明确提示。
- 现有缓存（`CACHE_VERSION = 7`）保持有效；不因加校对/显示模式而整库失效；`.reviewed` 只是新增 sidecar。
- 所有新用户可见文案同时提供 `values/strings.xml`（英文）与 `values-zh-rCN/strings.xml`（中文）。
- 本地环境无 JDK 25 / Android SDK / adb / emulator：编译、单测、签名校验由分支 CI 执行；不得声称本地 Gradle 通过。纯逻辑测试必须进入 `app/src/test/java/org/schabi/newpipe/bisub/` 并由 CI `testDebugUnitTest --tests "org.schabi.newpipe.bisub.*"` 执行。
- 发布 `bypipe-5` 不在本计划自动执行范围；实现/CI/独立代码 review 通过后，发布需另行授权，且按已验证流程走 PR 合并（GitHub web-flow 签名）后 dispatch `publish_release=true`。

## 审查重点（Review Focus）

1. **长视频窗口边界**：全文校对按 60 行/6000 字符切窗并带 10 行前后上下文；跨窗句子可能被拆开，不能因窗口切分造成漏校或索引错位。期望：每个唯一行恰好被校一次，越界/空行/错位返回一律丢弃并保留初译。
2. **校对失败不毁缓存**：429/5xx/超时/输出截断/JSON 损坏/模型返回空/预算耗尽时，`.done` 与初译仍可用；不得把「已校对」标错或把译文写空。期望：只有全部窗口成功才写 `.reviewed`；部分成功可落盘但不得标记已校对。
3. **译文/双语切换与播放器状态**：选择「只显示译文」后，当前播放立即只显示译文；旋转/重建/重新进播放器仍保持模式；切回普通字幕/关闭字幕后不被 bisub 样式劫持；译注随译文显示且不破坏点词查词（只显示译文时查词禁用）。
4. **菜单状态竞争**：翻译中、校对中、已校对、已缓存多 profile、播放器正在放本视频/别的视频时，按钮文案与可点击项必须一致；校对中不能同时删除/重翻缓存；重复点击不得启动第二个任务。
5. **译注滥用与长度**：模型可能给普通词加注、把注写进原文或漏译；校对必须能补充/纠正/删除不必要译注。期望：每行最多 1 条、短注、只在必要时出现；超长/空/回退成源语言的「修订」被拒绝。
6. **旧缓存与多 profile**：`bypipe-4` 已有缓存（无 `.reviewed`）可直接手动全文校对，不需重译；不同 profile 的缓存/active profile 切换后菜单行为正确；重译/删除缓存时 `.reviewed` 不残留。

## 1. 背景与现状（证据）

当前字幕管线（`/root/Projects/.cache/sync-571/PipePipeClient`，`bypipe-rebase` 0078；与 main 的 `patches/` 一致）：

1. 解析/清洗/去重：`BisubManager.generateAndCache`（`BisubManager.java:1014`）→ `VttParser.parse` → 合并重叠、去重叠、合并句子碎片 → 以 `cue.joinedText()` 为 key 建立 `translationMap`（`1046`–`1057`），上限 `MAX_UNIQUE_LINES = 2000`（`89`）。
2. 分批翻译：默认 `BATCH_SIZE_DEFAULT = 40`、`CONCURRENCY_DEFAULT = 12`（`BisubPrefs.java:34`–`37`）；每批只把本批行传给 LLM（`SubtitleTranslator.buildPayload` `1592`，`buildSubtitlePrompt` `1616`）；prompt 第 2 条声称「用周围行做上下文」，实际跨批不可见。
3. 缺失修复：仅对空译文行做 5 行/批、最多 2 轮的 `repair`（`BisubManager.java:1154`–`1191`），不做语义质量检查。
4. 完成写入：全满后写 `.meta`、`.done`（`1218`–`1220`）；`isCompleteCache` 只检查每 cue 是否有非空译文（`411`–`436`）；缓存 key 只含 `CACHE_VERSION/videoId/源语言/auto/provider/model/targetLanguage`（`373`–`375`）。
5. 现有缓存读取能力：`recoverCompletedTranslations` 能从双语 VTT 恢复 `source → translation`（`1247`–`1277`）；`VttParser.parse` 可用于读回缓存。
6. 详情页：当前按钮点击始终 `showProfileDialog()`（`BisubDetailController.java:148`–`152`、`260`–`308`）；完成时直接 `refreshSourcesAndSelectBilingualTrack(activeBilingualTrackLanguage)`（`117`–`131`）；`confirmRetranslate` 已有「删除缓存并重译」流程（`310`–`324`）。
7. 字幕轨：每个 profile 一条 `Bilingual（profile）` 轨（`BisubManager.listCompletedBilingualTracks` `599`–`649`）；`VideoPlaybackResolver` 把这些轨插在字幕区最前（`VideoPlaybackResolver.java:175`–`197`）；`PlayerTracksController.applyBisubStyleIfSelected` 对 `bilingual` 前缀切到自绘 `BisubSubtitleView`（`PlayerTracksController.kt:111`–`162`）。
8. 渲染：`BisubSubtitleView` 固定把 cue 第一行当原文、第二行当译文（`BisubSubtitleView.java:432`–`445`）；当前无「只显示译文」模式，也无译注样式/字段。
9. 文本翻译（标题/简介/评论）：`BisubTextTranslator` 3000 字分块顺序翻译（`BisubTextTranslator.java:238`–`255`），不在本次范围。

## 2. 需求与决策

### 2.1 已确认需求

1. **全文校对（方案 A）**
   - 设置项「翻译完成后全文校对」，默认关；仅 LLM profile 生效。
   - 也可在译文已存在时从按钮菜单手动触发「全文校对」（包括对旧缓存升级校对，不重译）。
   - 校对失败/超时/限流不阻塞、不破坏初译；可重试。
2. **已翻译后的详情按钮菜单**
   - 无译文：按钮为「双语」，点击后弹出翻译服务选择（现有流程）。
   - 译文已存在：按钮点击弹出选项：**只显示译文 / 双语 / 全文校对 / 重新翻译**。
   - 「重新翻译」复用现有 profile 选择 + 缓存覆盖确认流程。
3. **显示模式**
   - 「只显示译文」：播放器内该 bisub 轨只显示译文行（含内联译注），原文层隐藏；点词查词禁用。
   - 「双语」：原样显示原文 + 译文（含译注）。
   - 选择后若播放器正在播放本视频：立即刷新并生效；否则写入偏好，下一次播放自动采用；按钮文案反映当前模式。
4. **译注**
   - 在翻译 prompt 与校对 prompt 中增加约束：对有争议的译法、专业/技术名词、生僻词、双关/文字游戏、文化典故/习语等，在译文中内联一条简短译注。
   - 格式：中文目标 `译文（译注：…）`；非中文目标 `translation (TN: …)`。
   - 每行最多 1 条；只解释原文含义/取舍；不替代译文；普通词、清晰专名、上下文已说明的不加注。
   - 首版内联显示（随译文同字号），不新增 VTT 第三行/独立注释字段；独立小字注留作后续增强。

### 2.2 关键设计假设（用户可在审阅时否决）

- **A1 显示模式是全局偏好**（`bisub_display_mode`，默认 `bilingual`），不是逐视频/逐 profile 记忆；任一视频的按钮菜单切换后对所有 bisub 轨生效。
- **A2 保留每个 profile 单条 bisub 轨**（`Bilingual（profile）`），不新增「译文（profile）」重复轨；显示模式只改变 `BisubSubtitleView` 的绘制。这样播放器字幕菜单不膨胀、不改 resolver。
- **A3 菜单选项作用于当前 active profile 的缓存**；其他 profile 的缓存仍通过播放器字幕菜单选择；「重新翻译」可切到/覆盖所选 profile。
- **A4 自动校对只作用于启用后新完成的翻译**；已有完成缓存不自动后台重校，由用户点「全文校对」升级。
- **A5 菜单的「全文校对」对已校对缓存允许再次校对**（点击时先确认）；`.reviewed` 仅表示最近一次完整校对成功。
- **A6 校对使用当前 active LLM profile（与首译同一模型）；本次不做独立校对模型 profile。
- **A7 本轮只做字幕；标题/简介/评论的文本翻译不校注、不校译。
- **A8 译注内联显示，不改 `VttParser`/缓存 schema；「只显示译文」时译注随译文显示。

### 2.3 非目标（YAGNI）

- 不做人工逐条编辑/校对界面。
- 不做逐次出现（同一原文不同语境不同译法）的缓存结构重构。
- 不做标题/简介/评论的全文校对或译注。
- 不做独立校对模型 profile、术语表导入/导出、GLOSSARY 设置 UI。
- 不做 VTT 第三行/小字号译注渲染、译注单独弹出查看。
- 不做实时/流式校对、增量翻译中校对。
- 不改播放器字幕轨选择 UI、不改 resolver 轨顺序、不改显示模式为逐视频。

## 3. 文件结构（锁定修改面）

| 文件 | 职责 / 改动 |
|---|---|
| `app/src/main/java/org/schabi/newpipe/bisub/BisubPrefs.java` | 新增 `Config.autoProofread`（读 `bisub_auto_proofread_key`）、显示模式常量/读写（`bisub_display_mode_key`）、`setPreferredCaptionLanguage` 辅助；`configOf`/`freeEngineConfig` 适配构造器。 |
| `app/src/main/res/xml/bisub_settings.xml` | 新增「翻译完成后全文校对」SwitchPreference（默认关，summary 说明仅 LLM、成本、失败回退）。 |
| `app/src/main/res/values/settings_keys.xml` | 新增 `bisub_auto_proofread_key`、`bisub_display_mode_key`。 |
| `app/src/main/res/values/strings.xml`、`values-zh-rCN/strings.xml` | 新设置/菜单/按钮/toast/确认文案；更新 `bisub_toast_ready`（不再提示旧轨道名）。 |
| `app/src/main/java/org/schabi/newpipe/bisub/SubtitleTranslator.java` | 字幕 prompt 增加译注约束；新增校对 prompt/payload/响应解析/`proofreadBatch`；抽取共享 chat 请求执行 helper（不改翻译行为）；暴露包内可见纯 helper 供单测。 |
| `app/src/main/java/org/schabi/newpipe/bisub/BisubManager.java` | `.reviewed` sidecar；`hasCompletedTranslation`/`isProofread`/`isProofreading`/`isProofreadSupported`/`startProofread`；`runProofread` 窗口/并发/预算/守卫/落盘；自动校对 hook；`ButtonListener` 增加 `onProofreadStarting/Progress/Finished` 默认方法；`attachButton` 兼容校对中；`deleteTranslationCache`/`deleteCachedSubtitle` 删 `.reviewed`；`notifyReady` 文案适配。 |
| `app/src/main/java/org/schabi/newpipe/bisub/BisubDetailController.java` | 按钮状态机与菜单：无译文 → 服务选择；有译文 → 选项菜单；模式选择写偏好/刷新/按钮文案；全文校对启动/确认/进度/失败回退/刷新；重新翻译复用 profile picker；校对中禁止重译。 |
| `app/src/main/java/org/schabi/newpipe/bisub/BisubSubtitleView.java` | `setTranslationOnly(boolean)`；只绘译文层（fallback 原文）；禁用 hitLayers/点词；预览保持双语。 |
| `app/src/main/java/org/schabi/newpipe/player/PlayerTracksController.kt` | 选中 bisub 轨时按 `BisubPrefs.isTranslationOnly` 设置视图模式；诊断日志补充 mode；非 bisub 轨保持原逻辑。 |
| `app/src/test/java/org/schabi/newpipe/bisub/SubtitleTranslatorTest.java` | 译注 prompt/标记/校对 prompt/payload 解析的单测。 |
| `app/src/test/java/org/schabi/newpipe/bisub/BisubProofreadTest.java`（新增） | 窗口切分、上下文、改动守卫、译注计数、缓存读回/重组的单测。 |
| `README.md`、`docs/ARCHITECTURE.md` | 新功能、成本/限制、缓存 sidecar、显示模式、译注、文件/测试索引、补丁计数；计划执行记录。 |

不改：`VttParser.java`、`VideoPlaybackResolver.java`、`Player.java`、`PlayerMenuController.kt`、`BisubTextTranslator.java`（除非实现时发现必要，需在计划修订中说明）。

## 4. 详细设计

### 4.1 缓存与 `.reviewed` 标记

- 保持 `CACHE_VERSION = 7`、VTT 两行格式、`translationMap` 去重模型。
- `CacheTarget` 增加 `File reviewedFile = sibling(cacheFile, ".reviewed")`；`isReviewed(target) = target.reviewedFile.exists()`。
- 完成新翻译：
  - 若 `cfg.autoProofread && LLM`：在缺失修复完成且 `translatedCount == totalTarget` 后、写 `.meta/.done` 前运行 `proofreadTranslations(...)`；全部窗口成功才写 `.reviewed`；校对失败/部分完成仍写 `.done`（初译/部分改进可用），不写或删除 `.reviewed`。
  - 未启用自动校对：行为与现在一致（`.done`，无 `.reviewed`），旧缓存完全兼容。
- 手动 `startProofread`：从已完成缓存读回（第 4.3 节），校对后原子重写 `.vtt`；全部窗口成功写 `.reviewed`；若部分改动落盘但未全部成功，删除 `.reviewed`；若失败且无改动，保留原 `.reviewed` 状态。
- `deleteTranslationCache` 与 `deleteCachedSubtitle` 同时删除 `.reviewed`；`confirmRetranslate` 复用 `deleteTranslationCache`，无需另改删除逻辑。
- 缓存列表/播放器只需 `.vtt` 与 `.done`；`.reviewed` 不影响 `isDone`/`isCompleteCache`/resolver 轨。
- `recoverCompletedTranslations` 不需要改（`.reviewed` 不参与恢复）。

### 4.2 偏好与显示模式

`BisubPrefs`：
- `Config` 新增 `public final boolean autoProofread`；`configOf` 读取 `bisub_auto_proofread_key`（默认 false）；`freeEngineConfig` 传 false；`isUsable()` 不变。
- 显示模式常量：
  - `DISPLAY_MODE_BILINGUAL = "bilingual"`
  - `DISPLAY_MODE_TRANSLATION_ONLY = "translation_only"`
- `getDisplayMode(Context)`：读 `bisub_display_mode_key`，非法/缺失回退 `bilingual`。
- `setDisplayMode(Context, String)`：只接受两值。
- `isTranslationOnly(Context)` 便捷方法。
- `setPreferredCaptionLanguage(Context, String language)`：写默认 SharedPreferences 的 `caption_user_set_key`（与 `Player`/`PlayerMenuController` 同一 prefs），用于「播放器未打开时提前选择 bisub 轨」；`Player.refreshSourcesAndSelectBilingualTrack` 已在播放时自行写该 key。
- `normalizeDisplayMode(@Nullable String)` 包内可见纯 helper 供单测。

说明：显示模式是全局偏好（A1）；不新增设置页控件，只由按钮菜单切换。按钮文案据 `isTranslationOnly` 显示「译文」或「双语」。

### 4.3 校对引擎（BisubManager + SubtitleTranslator）

#### 4.3.1 API 与状态

`BisubManager` 新增公开方法：

```java
public boolean hasCompletedTranslation(@NonNull StreamInfo info);   // active profile 已 done
public boolean isProofread(@NonNull StreamInfo info);                // done && .reviewed
public boolean isProofreading(@NonNull StreamInfo info);             // REVIEW_IN_FLIGHT 含 cacheKey
public boolean isProofreadSupported(@NonNull StreamInfo info);       // active cfg 非传统 MT
public boolean startProofread(@NonNull StreamInfo info,
                              @NonNull ButtonListener listener);
```

- `startProofread`：target 不存在/未完成/传统引擎 → 返回 false（不回调）；已有校对任务 → `registerListener` + replay 校对进度（无进度则 `onProofreadStarting`），返回 true；否则 `REVIEW_IN_FLIGHT.putIfAbsent`、`registerListener`、`MAIN.post(listener::onProofreadStarting)`、提交 `WORKER` 执行 `proofreadTarget`；完成后 `REVIEW_IN_FLIGHT.remove`、`notifyProofreadFinished(key, success)`；返回 true。
- `REVIEW_IN_FLIGHT`：`ConcurrentHashMap<String, Boolean>`；键同 cacheKey。
- `ButtonListener` 新增默认方法（不破坏现有实现）：
  - `default void onProofreadStarting() {}`
  - `default void onProofreadProgress(int done, int total) {}`
  - `default void onProofreadFinished(boolean success) {}`
- `notifyProofreadProgress`：更新 `LAST_REVIEW_PROGRESS` 并向 `LISTENERS` 发 `onProofreadProgress`（主线程）；`notifyProofreadFinished`：清 `LAST_REVIEW_PROGRESS`，向 listener 发 `onProofreadFinished(success)`，移除 listener 列表。
- `registerListener`：若目标处于 `REVIEW_IN_FLIGHT`：`LAST_REVIEW_PROGRESS` 存在则重放 `onProofreadProgress`，否则投递 `onProofreadStarting`；否则重放 `LAST_PROGRESS` 的 `onProgress`；避免 attach 时误显示翻译百分比或按钮停留在错误状态。
- `attachButton`：
  1. `isDone(target)` 且 `REVIEW_IN_FLIGHT` 含 key → `registerListener`（重放校对进度）并返回（不调用 `onFinished`）；
  2. `isDone` → `onFinished(true)`；
  3. 翻译 in-flight → `registerListener`；
  4. 否则 `onIdle`。
- `startTranslation`：若 `REVIEW_IN_FLIGHT` 含 key → `listener.onUnavailable()` 或直接返回（controller 已禁止；manager 兜底返回不启动）。
- `deleteTranslationCache` / `deleteCachedSubtitle`：若 `REVIEW_IN_FLIGHT` 含 key 则拒绝删除并返回 false（controller 已有提示）；否则删 `.done/.meta/.reviewed/.vtt`。
- 自动校对期间：设置 `REVIEW_IN_FLIGHT`、发 `onProofreadProgress`；完成后移除；最终由 `notifyFinished(true)` 结束翻译会话（不调用 `onProofreadFinished`，避免在 `.done` 写入前刷新播放器）。若自动校对失败仍 `notifyFinished(true)`，初译可用。

#### 4.3.2 从缓存读回（手动校对）

新增包内可见纯逻辑（便于单测），例如：

```java
static final class ReviewSnapshot {
    final List<VttParser.Cue> cues;          // 每 cue 只含原文一行，保留 start/end
    final List<String> sources;              // 唯一原文顺序
    final Map<String, String> translations; // 原文 -> 当前译文
}

@Nullable static ReviewSnapshot loadReviewSnapshot(@NonNull String vttContent);
```

- 用 `VttParser.parse` 解析已完成缓存；每 cue 取 `lines.get(0)` 作原文，`lines.subList(1, ...)` 用空格连接作译文（内联译注保留）。
- 空原文/空译文/source 重复但译文不同 → 视为损坏返回 `null`（调用方报错保留原缓存）。
- `cues` 重组为只含原文一行的 `VttParser.Cue`（同时间戳），供 `VttParser.composeBilingual` 使用；不能直接把含两行的缓存 cue 传给 compose（否则 `joinedText()` 会把译文拼进原文）。
- 手动校对成功/部分改动后：`atomicWriteCache(cacheFile, VttParser.composeBilingual(snapshot.cues, updatedMap))`；再 `writeMetaQuietly(target, updatedMap.size(), snapshot.cues.size())`。

#### 4.3.3 窗口、并发与预算

常量（BisubManager）：

```java
PROOFREAD_WINDOW_LINES = 60;
PROOFREAD_WINDOW_CHARS = 6000;       // 单窗 source + draft 字符上限（至少 1 行）
PROOFREAD_SINGLE_MAX_CHARS = 12000;  // 全片 source + draft 不超过此值则单请求
PROOFREAD_CONTEXT_LINES = 10;        // 每窗前/后各送 10 行上下文
PROOFREAD_BUDGET_MS = 10 * 60_000;   // 独立于翻译的 20 分钟预算
PROOFREAD_MAX_ATTEMPTS = 2;
```

- 输入：`sources`、`translations`（唯一行顺序）、`title`。
- 若总 `source.length + draft.length <= PROOFREAD_SINGLE_MAX_CHARS` → 单窗口（无上下文）；否则顺序切窗：每窗最多 60 行且累计字符 ≤ 6000（首行必进窗）；每窗上下文为前/后各最多 10 行（source + draft）。
- 窗口互不重叠（只校一次），上下文仅作参考；`before`/`after` 不参与返回/写入。
- 并发：`Executors.newFixedThreadPool(Math.min(cfg.concurrency, windows.size()))`，daemon 线程；窗口任务 `ReviewJob` 仿 `BatchJob`：
  - 最多 `PROOFREAD_MAX_ATTEMPTS` 次；429/5xx 使用现有 `TranslationBusyException.pauseMs`/`Retry-After`；`TranslationTruncatedException` 时把当前窗口二分递归（最小 1 行，递归深度上限 3）；`TranslationConfigException` 设置共享 `reviewAborted` 并停止后续窗口。
  - 每次请求前检查 `deadline`；超过则跳过并计为未完成。
- 结果合并：按窗口提交顺序取 `Future`；每个窗口返回 `Map<Integer,String> changes`；用 `applyReviewChanges` 校验后写入 `translations`；进度按已处理窗口数 `notifyProofreadProgress(target.cacheKey, doneWindows, totalWindows)`。
- 全部窗口成功（无异常/无 abort/deadline 未耗尽）→ `complete = true`；任一行失败/截断/预算耗尽 → `complete = false`，但已成功窗口的合法改动仍可应用并落盘；不写 `.reviewed`（若已有则删）。
- 窗口全部成功且无改动 → `complete = true`，写 `.reviewed`，缓存可不变。
- `ProofreadOutcome { boolean complete; int changed; }`；日志记录窗口数、改动行数、耗时、失败原因。

#### 4.3.4 改动守卫（纯 helper，可单测）

```java
static int applyReviewChanges(@NonNull Map<String,String> translations,
                              @NonNull List<String> sources,
                              @NonNull Map<Integer,String> changes);
```

对每个 `i → r`（`i` 为窗口内 1-based 索引）：
- 越界（`i < 1 || i > sources.size()`）→ 忽略。
- `r = r.trim()`；空 → 忽略。
- `r.equals(draft)` → 忽略（无变化）。
- `r.equals(source)` 且 `draft` 不等于 `source` → 忽略（防止校对退化为原文）。
- `r.length() > max(200, draft.length() * 2 + 80)` → 忽略（防止扩写/异常输出；译注额外长度已计入余量）。
- 译注数量：`countTranslatorNotes(r) > 1` 或 `countTranslatorNotes(r) > countTranslatorNotes(draft) + 1` → 忽略（每行最多 1 条，单次最多补 1 条）。
- 接受则 `translations.put(source, r)` 并计数；返回实际应用数。
- 测试覆盖：合法改写、空、等值、回退源、超长、重复/多条译注、越界、多条混合。

#### 4.3.5 自动校对 hook（generateAndCache）

位置：缺失修复完成 + `translatedCount == totalTarget` 校验通过（`1202`–`1214`）之后、`writeMetaQuietly`/`.done`（`1218`–`1220`）之前：

```java
boolean reviewed = false;
if (target.cfg.autoProofread && !SubtitleTranslator.isTraditionalEngine(target.cfg.provider)) {
    REVIEW_IN_FLIGHT.put(target.cacheKey, Boolean.TRUE);
    try {
        final ProofreadOutcome out = runProofread(target, cues, targetTexts,
                translationMap, System.currentTimeMillis() + PROOFREAD_BUDGET_MS);
        reviewed = out.complete;
        if (out.changed > 0) {
            atomicWriteCache(target.cacheFile, VttParser.composeBilingual(cues, translationMap));
        }
    } catch (Exception e) {
        BisubLog.w("Proofread: auto review failed, keeping draft", e);
    } finally {
        REVIEW_IN_FLIGHT.remove(target.cacheKey);
        LAST_REVIEW_PROGRESS.remove(target.cacheKey);
    }
}
// meta/done 照旧；reviewed && 无部分失败 => atomicWriteCache(reviewedFile, "")
```

- 自动校对失败/部分不改变 `generateAndCache` 的成功语义：仍写 `.done`、`notifyFinished(true)`；日志/`BisubLog` 记录；用户可手动重校。
- 若自动校对部分改动落盘但 `complete=false`，不写 `.reviewed`。
- 若 `translatedCount` 不满足、aborted、抛 IOException 等原有失败路径，不进入校对。
- `runProofread` 与手动校对共用窗口/守卫/进度逻辑；自动模式传原始 `cues`、`targetTexts`、`translationMap`；手动模式传 `ReviewSnapshot` 的 cues/sources/map。

### 4.4 翻译 prompt：译注约束

修改 `SubtitleTranslator.buildSubtitlePrompt`（LLM 路径）：

- 在第 4 条「短到一行…」后补充/调整：译文保持简洁，译注仅在必要时附加，不要把注写进原文。
- 新增第 7 条（示意，执行时精简为英文 prompt）：
  - 当一行包含**有争议的译法 / 专业或技术名词 / 生僻词 / 双关或文字游戏 / 文化典故或习语**，直译会让目标语言观众误解或丢失含义时，在译文末尾附一条简短译注。
  - 中文目标格式 `（译注：…）`；其他目标 `(TN: …)`。
  - 每行最多 1 条；注只解释原文含义/翻译取舍，不添加新事实/评论，不替代译文；普通词、清晰专名、上下文已自明的不加注。
  - 例：`（译注：原文双关“…”）`，不要长段落。
- 规则 6「Every r must be a real translation」保留，并明确允许在译文后带译注。
- `proofread` prompt 复用同样的译注规则：补充缺失的合格译注、修正不准确译注、删除多余/重复译注；仍最多 1 条/行、同格式。
- 标记 helper（包内可见，单测）：
  - `static String translatorNoteMarker(@Nullable String targetLanguage)`：目标语言含 `chinese` 或 `zh` → `（译注：`；否则 `(TN:`。
  - `static int countTranslatorNotes(@Nullable String text)`：统计 `（译注：` 与 `(TN:` 出现次数（大小写不敏感匹配 `(TN:`）。
- 翻译 prompt 测试：中文目标含 `（译注：`；英文目标含 `(TN:`；包含「最多一条/仅必要时」语义关键词；普通 prompt 规则仍在。

### 4.5 校对 prompt、payload 与响应

`SubtitleTranslator` 新增（包内/静态）：

```java
static final class ProofreadWindow {
    final List<String> sources;        // 本窗源行（索引 i 从 1 开始）
    final List<String> drafts;         // 本窗初译
    final List<String> beforeSources;  // 上文源行（仅上下文）
    final List<String> beforeDrafts;
    final List<String> afterSources;   // 下文源行（仅上下文）
    final List<String> afterDrafts;
    @Nullable final String title;
}

static Map<Integer,String> proofreadBatch(@NonNull ProofreadWindow window,
                                          @NonNull Config cfg)
        throws IOException, JSONException;
```

- 单次 HTTP 请求；重试/窗口拆分由 `ReviewJob` 负责（与 `BatchJob` 一致）；内部复用抽取出的 chat 请求执行 helper（现有 `translateBatchLlm` 改用它，保持错误类型/日志/`finish_reason` 检查不变）。`ProofreadWindow` 同时用于 `buildProofreadPayload`/单测，避免 8 参数方法（checkstyle `ParameterNumber`）。
- `buildProofreadPrompt(int count, Config cfg)`（包内可见）：
  - 角色：字幕译文校对者；收到源行、初译、前后上下文、视频标题。
  - 逐行对照原文与上下文，只修：错译/漏译/增译、数字/人名/否定错误、残留源语言/空/乱码、术语/人名前后不一致、影响理解的语法或生硬表达、缺失或不准确的译注；**不要重写正确行、不改语气、不增删内容、不合并/拆分/调序**。
  - 译注规则同 4.4；确保注准确、简短、只在必要时存在，删除多余注。
  - 只返回有改动的行：`{"t":[{"i":1,"r":"..."}]}`；无改动 `{"t":[]}`；`i` 是本窗口 `lines` 的索引（1..count）；不要把上下文行放进返回。
- `buildProofreadPayload(ProofreadWindow window, Config cfg)`（包内可见，JSON 结构，便于单测）：

```json
{
  "title": "视频标题或省略",
  "before": [{"src": "...", "dst": "..."}],
  "lines": [{"i": 1, "src": "...", "dst": "..."}],
  "after": [{"src": "...", "dst": "..."}]
}
```

  - system = `buildProofreadPrompt(count, cfg)`；user content 为上述 JSON 字符串；请求体 `model`、`messages`、`temperature = 0.2`（低于翻译的 0.3）；复用 `normalizeEndpoint`/auth header。
- 响应解析复用 `extractTranslations(extractContent(body))`；返回 `Map<Integer,String>`；空/损坏/缺 `t` → 抛 `JSONException`（ReviewJob 重试/失败）；不要求返回全部行。
- 单测：payload 包含 title/before/lines/after、索引从 1 连续；prompt 含 changed-only、译注、不改写正确行；`translatorNoteMarker`/`countTranslatorNotes`；空响应解析行为。

### 4.6 显示模式与 `BisubSubtitleView`

`BisubSubtitleView`：
- 新字段 `private boolean translationOnly;` + `public void setTranslationOnly(boolean translationOnly)`（invalidate）。
- 绘制：
  - `translationOnly == false`：完全保持现有双行布局/绘制/hitLayers/点词。
  - `translationOnly == true`：从 cue 原文行/译文行中取 `shown = translation != null && !translation.isEmpty() ? translation : original`；单层 `fitTextSize/layout`，按现有 style 的背景/字号/宽度/位置/`translationAlpha` 绘制；不加入 `hitLayers`；不绘制原文、不留 gap；总高只含一层。
  - `onTouchEvent`：`translationOnly` 时直接 `return false`（不消费点击，点词查词禁用）。
  - 预览（`isPreview()`）默认保持双语；不因全局偏好改变设置页预览。
- `PlayerTracksController.applyBisubStyleIfSelected`：
  - 选中轨满足 `BisubManager.isBilingualTrackLanguage(selected)` 时：`binding.bisubSubtitleView.setTranslationOnly(BisubPrefs.isTranslationOnly(context))`，再 `setBisubStyle`、显示 bisub 视图、隐藏系统 `subtitleView`。
  - 非 bisub 轨：隐藏 bisub 视图，恢复系统字幕视图（现有逻辑）；不改变模式。
  - 诊断日志补充 `translationOnly` 值。
- 不需要改 resolver / 轨道列表 / `CachedBilingualTrack`（A2）。
- 模式切换即时刷新：`BisubDetailController` 改偏好后，若播放器正在播放本视频，调用 `Player.refreshSourcesAndSelectBilingualTrack(activeTrackLanguage)`（已有方法；重建 source 触发 `onTextTracksChanged` → 重新应用视图模式）；否则只写偏好 + `setPreferredCaptionLanguage`，下次播放生效。

### 4.7 详情页按钮、菜单与状态机

`BisubDetailController`：
- 按钮点击：
  ```java
  if (currentInfo == null || !alive || busy) return;
  final BisubManager manager = BisubManager.getInstance(appContext);
  if (manager.hasCompletedTranslation(currentInfo)) {
      showTranslationOptionsDialog();
  } else {
      showProfileDialog(R.string.bisub_picker_title);
  }
  ```
- 状态（controller 字段或按回调推导）：
  - 翻译中：`onStarting`/`onProgress` 禁用按钮，文案「准备中…」/「xx%」；点击忽略。
  - 校对中：`onProofreadStarting`/`onProofreadProgress` 禁用，文案「校对中…」/「校对中 xx%」；点击忽略。
  - 完成/空闲：启用；文案：若 `hasCompletedTranslation` → `isTranslationOnly ? 「译文」 : 「双语」`；否则 `onIdle` → 「双语」。
  - 翻译失败：`Retry`（沿用现有）；点击进入 profile picker。
  - 校对失败：恢复完成态文案；toast `bisub_toast_proofread_failed`；不把按钮变 Retry（译文仍可用）。
- `onFinished(true)`（翻译完成/重译完成）：
  - `setDoneLabel()`；
  - 记住首选字幕轨：`manager.activeBilingualTrackLanguage(info)` 非空则 `BisubPrefs.setPreferredCaptionLanguage(appContext, track)`（保证下次播放自动选 bisub 轨）；
  - 若播放器正在放本视频：`player.refreshSourcesAndSelectBilingualTrack(track)`（沿用现有检查）；否则不打断其他播放；
  - 现有 `bisub_toast_ready` 更新为简短提示（由 manager `notifyReady` 发；不再硬编码旧 `Bilingual（双语）` 轨道名）。
- `onFinished(false)`：沿用现有 toast/按钮重试；不写偏好。
- `onProofreadFinished(true)`：`setDoneLabel()`；若播放器正在放本视频：用当前 preferred track language 刷新（`activeBilingualTrackLanguage`）使新 VTT 生效；toast `bisub_toast_proofread_done`。
- `onProofreadFinished(false)`：`setDoneLabel()`；toast `bisub_toast_proofread_failed`；不刷新（缓存可能部分更新；下次播放/重进会读最新；若当前播放器正在放，可选择刷新但保持当前画面；计划：仅在成功时刷新，失败不打断）。
- `showTranslationOptionsDialog()`：
  - `AlertDialog.Builder(context).setTitle(R.string.bisub_options_title).setItems(items, ...)`；items 顺序固定：`只显示译文`、`双语`、`全文校对`、`重新翻译`。
  - 当前模式项加前缀 `✓ `（`bisub_option_current_format` = `"✓ %1$s"` 或直接在代码拼接；用字符串资源）。
  - 选项行为：
    1. **只显示译文 / 双语**：
       - 目标模式：`translation_only` / `bilingual`；
       - `BisubPrefs.setDisplayMode(appContext, mode)`；
       - `track = manager.activeBilingualTrackLanguage(info)`；null → toast 失败并 return；
       - `BisubPrefs.setPreferredCaptionLanguage(appContext, track)`；
       - 若播放器正在放本视频 → `player.refreshSourcesAndSelectBilingualTrack(track)`；否则 toast `bisub_toast_display_mode_saved`（已设置，播放时生效）；
       - `setDoneLabel()`。
    2. **全文校对**：
       - `!manager.isProofreadSupported(info)` → toast `bisub_toast_proofread_unsupported`；return。
       - `!manager.hasCompletedTranslation(info)` → toast 需先翻译；return（正常菜单不会出现）。
       - `manager.isProofreading(info)` → toast `bisub_toast_proofread_busy`；return。
       - 若 `manager.isProofread(info)` → 确认框 `bisub_proofread_again_title/message`；确认后启动；否则直接启动。
       - `manager.startProofread(info, buttonListener)`；成功启动后由回调进入校对中状态；返回 false → toast 失败。
    3. **重新翻译**：
       - `manager.isProofreading(info)` → toast `bisub_toast_proofread_busy`；return。
       - `showProfileDialog(R.string.bisub_retranslate_picker_title)`（复用现有 picker：已缓存 profile → `confirmRetranslate` 确认后删缓存并启动；未缓存 profile → 直接启动并切 active）；`confirmRetranslate` 前无需额外删除（`deleteTranslationCache` 已含 `.reviewed`）。
- `showProfileDialog(@StringRes int titleRes)`：参数化标题，默认行为与原实现一致；现有无译文入口调用传 `bisub_picker_title`。
- `onProofreadStarting/Progress/Finished` 加入 `buttonListener` 实现。
- `attachButton` 在 fragment 重建/旋转后：若完成但正在校对，manager 回调 `onProofreadProgress` → 按钮「校对中 xx%」；若完成未校对 → `onFinished(true)` → 完成态文案；若翻译中 → 现有进度；若空闲 → 「双语」。
- 多 profile：菜单只针对 active profile 的缓存；若 active 无缓存而其他 profile 有缓存，按钮仍是未翻译态（现有 `attachButton` 语义），用户通过服务选择/播放器字幕菜单处理；不在本计划扩展。

### 4.8 文案清单（新增/修改）

默认英文 + `values-zh-rCN` 中文；至少包含：

- 设置：`bisub_auto_proofread_title` / `_summary`（默认关、仅 LLM、约 +50%–100% 成本/耗时、失败保留初译）。
- 菜单：`bisub_options_title`、`bisub_option_translation_only`（只显示译文）、`bisub_option_bilingual`（双语）、`bisub_option_proofread`（全文校对）、`bisub_option_retranslate`（重新翻译）、`bisub_option_current_format`（"✓ %1$s"）。
- 按钮：`bisub_button_bilingual`（双语）、`bisub_button_translation_only`（译文）、`bisub_button_proofreading`（校对中 %1$d%%）、`bisub_button_proofreading_starting`（校对中…）。
- 确认：`bisub_proofread_again_title`、`bisub_proofread_again_message`。
- Toast：`bisub_toast_proofread_done`、`bisub_toast_proofread_failed`、`bisub_toast_proofread_unsupported`、`bisub_toast_proofread_busy`、`bisub_toast_display_mode_saved`。
- Picker：`bisub_retranslate_picker_title`（重新翻译：选择翻译服务）。
- `bisub_toast_ready`：改为「双语字幕已就绪（%1$d/%2$d）。点击「双语」可切换只显示译文/全文校对/重新翻译。」；`notifyReady` 调用相应调整（移除 `%3$s` 旧轨道名）。
- 现有 `bisub_button_done` 可保留不删（避免影响其它引用），但按钮完成态改用新文案。

## 5. 任务分解

> 环境：本地无 JDK 25/Android SDK，无法运行 Gradle；每个任务在 `/root/Projects/.cache/sync-571/PipePipeClient`（`bypipe-rebase`）按 TDD 写测试与实现，本地做 `git diff --check`/静态检查；编译与单测由分支 CI 验证。测试文件与实现同一提交；若 CI 失败按日志修复。每个任务结束提交并记录；全部任务完成后统一重新 `format-patch` 并更新 `patches/`、验证 `git am`。

### Task 1：配置、偏好、文案与设置开关

**交付物：** 新设置项可保存/读取；显示模式偏好可读写；默认关；所有新文案 default + zh-rCN。

**文件：** `BisubPrefs.java`、`bisub_settings.xml`、`settings_keys.xml`、`strings.xml`（两套）。

**步骤：**
- [ ] 在 `settings_keys.xml` 增加 `bisub_auto_proofread_key`、`bisub_display_mode_key`；`bisub_settings.xml` 增加 switch（`defaultValue=false`、title/summary、`app:iconSpaceReserved=false`、`singleLineTitle=false`）。
- [ ] `BisubPrefs.Config` 增加 `autoProofread` 字段与构造参数；`configOf` 读开关；`freeEngineConfig` 传 false；检查所有 `new Config(` 调用点。
- [ ] 增加显示模式常量、`normalizeDisplayMode`（包内纯 helper）、`getDisplayMode/setDisplayMode/isTranslationOnly`、`setPreferredCaptionLanguage`。
- [ ] 增加 4.8 全部字符串（英文 + zh-rCN）；确认 XML 解析通过。
- [ ] 新增 `BisubPrefsTest`（或放 `BisubProofreadTest`）：`normalizeDisplayMode(null/"bilingual"/"translation_only"/非法)` 断言；不依赖 Context。
- [ ] 静态检查：`python3` XML parse 两套 strings/settings；`git diff --check`；提交 `0079: Add proofread and display-mode preferences`。
- [ ] 验收：默认 `autoProofread=false`；显示模式默认 `bilingual`；无资源编译缺失（由 CI 验证）。

### Task 2：翻译 prompt 译注约束 + 校对 prompt/payload/解析

**交付物：** LLM 字幕翻译 prompt 带译注规则；校对 prompt/payload/单请求 API 与纯 helper 完成；单测覆盖。

**文件：** `SubtitleTranslator.java`、`SubtitleTranslatorTest.java`。

**步骤：**
- [ ] 先写测试（`SubtitleTranslatorTest`）：
  - `subtitlePromptRequiresTranslatorNotes`：中文/英文目标 prompt 分别含对应标记与限制关键词；仍含原规则/JSON 格式/count。
  - `translatorNoteMarkerAndCount`：`translatorNoteMarker("Simplified Chinese")` → `（译注：`；`"English"` → `(TN:`；`countTranslatorNotes` 统计中英文标记（含 0/1/2）。
  - `proofreadPromptRequestsOnlyChangedLines`：含 changed-only JSON 示例、译注规则、不重写正确行、count。
  - `proofreadPayloadCarriesContextTitleAndLines`：构造 payload JSON，断言 `title`/`before`/`lines`（i 从 1）/`after`/`temperature` 0.2/用户 content 为 JSON。
- [ ] 修改 `buildSubtitlePrompt`：增加译注规则 7；调整规则 4/6 兼容内联注；`buildSubtitlePrompt` 改包内可见（或抽 `buildSubtitlePromptForTest`）以便测试。
- [ ] `SubtitleTranslator` 增加 `translatorNoteMarker`、`countTranslatorNotes`、`buildProofreadPrompt`、`buildProofreadPayload`、`proofreadBatch`；抽取共享 chat 请求执行 helper，`translateBatchLlm` 行为/错误类型/日志保持不变。
- [ ] 运行静态检查/检查测试引用的方法签名；提交 `0080: Add translator notes and full-text proofread request support`（测试同提交；CI 验证）。
- [ ] 验收：CI 中 `SubtitleTranslatorTest` 全绿；现有 4 个 retry/context-limit 测试仍绿；无 `translateBatch` 行为回归。

### Task 3：校对引擎、缓存 `.reviewed`、自动/手动校对

**交付物：** 手动 `startProofread` + 自动校对 hook；窗口/并发/守卫/预算/失败回退；`.reviewed` sidecar；测试纯逻辑；manager 状态与 listener 扩展。

**文件：** `BisubManager.java`、`BisubProofreadTest.java`（新增）。

**步骤：**
- [ ] 先写测试（`BisubProofreadTest`，纯逻辑）：
  - `buildReviewWindows`：短文本 ≤12000 → 1 窗；长文本按 60 行/6000 字符切分；首行必进；上下文每侧 ≤10 行；索引/顺序正确。
  - `applyReviewChanges`：合法改动应用；空/等值/回退源/超长/越界/多条译注/新增 >1 注被拒；混合场景返回正确计数。
  - `loadReviewSnapshot` + `composeBilingual`：两行 VTT 读回 → 原文/译文/时间戳正确；重组后原文不被译文污染；坏缓存返回 null；带内联译注的译文保留。
  - `countTranslatorNotes` 已测于 Task 2；如放 BisubManager 则此处测。
- [ ] `BisubManager` 增加 `CacheTarget.reviewedFile`、`.reviewed` 读写/删除；`hasCompletedTranslation`、`isProofread`、`isProofreading`、`isProofreadSupported`、`startProofread`；`REVIEW_IN_FLIGHT`/`LAST_REVIEW_PROGRESS`；`ButtonListener` 默认方法；`notifyProofreadProgress/Finished`；`registerListener`/`attachButton`/`startTranslation`/`delete*` 适配。
- [ ] 实现 `ReviewJob`（重试/Retry-After/窗口二分/abort/deadline）与 `runProofread`（窗口并发、进度、按序合并、改动落盘、`.reviewed` 标记、部分失败语义）。
- [ ] 实现 `loadReviewSnapshot`、`proofreadTarget`（手动读缓存→校对→compose→写回→meta/reviewed）。
- [ ] 自动校对 hook：`generateAndCache` 满足完成条件后按 `cfg.autoProofread && LLM` 执行，失败/部分不写 reviewed、不阻挡 done；`notifyReady` 调用更新；`deleteTranslationCache`/`deleteCachedSubtitle` 删 `.reviewed`。
- [ ] 静态检查（`git diff --check`、XML/字符串引用、方法调用点）；提交 `0081: Add full-text proofread engine and reviewed cache state`。
- [ ] 验收（CI）：`BisubProofreadTest` 全绿；既有缓存路径不受影响（编译/已有测试）；`.reviewed` 不影响 `isDone`；手动/自动失败不抛到按钮失败（静态审查 + 代码路径核对）。

### Task 4：详情页按钮菜单、重新翻译与校对交互

**交付物：** 无译文→服务选择；有译文→四选项菜单；校对/重译/模式选择/进度/失败/确认/按钮文案完整；`BisubDetailController` 状态机。

**文件：** `BisubDetailController.java`（可能新增 helper）。

**步骤：**
- [ ] 参数化 `showProfileDialog(@StringRes int titleRes)`；现有行为保持。
- [ ] 点击路由：`hasCompletedTranslation` → `showTranslationOptionsDialog()`；否则 profile picker。
- [ ] 实现 `showTranslationOptionsDialog`：四项顺序、当前模式 ✓、模式选择（写 display mode + preferred caption + 刷新/ toast + 按钮文案）、全文校对（支持性/已校对确认/启动）、重新翻译（校对中阻止、profile picker、确认覆盖）。
- [ ] 实现 `ButtonListener` 新回调：`onProofreadStarting/Progress/Finished`；`onFinished(true)` 写 preferred caption、按模式刷新；`setDoneLabel`（双语/译文）；失败恢复；`onIdle` 文案。
- [ ] `confirmRetranslate` 继续用 `deleteTranslationCache`（已删 `.reviewed`）；校对中不进入。
- [ ] 静态检查（对话框字符串、回调、按钮状态转换）；提交 `0082: Add detail-page translation options, proofread and retranslate actions`。
- [ ] 验收（CI 编译 + 手动/静态审查）：菜单四选项可达；校对中按钮禁用且不能重译；完成/失败状态文案正确；旋转重建后 `attachButton` 路径正确。

### Task 5：只显示译文渲染

**交付物：** 全局显示模式在播放器生效；译注随译文显示；双语模式不变；点词查词在译文模式禁用。

**文件：** `BisubSubtitleView.java`、`PlayerTracksController.kt`；`BisubPrefs`（Task 1）。

**步骤：**
- [ ] `BisubSubtitleView` 增加 `translationOnly` + `setTranslationOnly`；绘制分支只渲染译文（fallback 原文），背景/字号/宽度/位置/alpha 沿用 style；不加入 hitLayers；`onTouchEvent` 译文模式返回 false；预览保持双语。
- [ ] `PlayerTracksController.applyBisubStyleIfSelected`：bisub 轨时设 `setTranslationOnly(BisubPrefs.isTranslationOnly(context))`；非 bisub 轨原逻辑；日志加 mode。
- [ ] 静态审查：`BisubSubtitleView` 所有布局/高度/绘制路径在单层下正确；`hitLayers` clear；无空指针（无译文时 fallback）。
- [ ] 提交 `0083: Render bisub subtitles in translation-only mode`。
- [ ] 验收（CI 编译 + 手动 smoke）：只显示译文无原文残留；双语切换不串；点词仅双语模式可用；旋转/全屏保持模式。

### Task 6：补丁生成、文档、CI 与验收

**交付物：** `patches/` 新增 0079–0083 对应文件（重新 format-patch）；`git am` 干净；README/ARCH 更新；分支 CI 绿；独立 code review；计划执行记录；APK 静态检查（验证构建）。

**步骤：**
- [ ] 在 `bypipe-rebase` 上确认提交顺序/编号；`git format-patch --start-number=1 994c63d..HEAD -o new-client-patches`；替换 `patches/`；在干净 `994c63d` 上 `git am patches/*.patch` 验证成功且树一致。
- [ ] 更新 `README.md`（功能、设置、显示模式、译注、成本/限制、补丁计数）与 `docs/ARCHITECTURE.md`（管线图、`.reviewed`、校对窗口、显示模式、测试索引）；更新补丁数量（76 + 新补丁数）与文件名。
- [ ] 提交 patch 仓库改动到功能分支；push 触发分支 validation CI；修复所有编译/单测/lint/资源错误。
- [ ] 独立 code review（功能保留/边界/并发/提示词/UI 状态），按意见修复并复评 PASS。
- [ ] 下载 validation APK 静态检查：包名/版本/签名/关键类/布局资源；记录结果。
- [ ] 更新计划执行记录；提交文档（如 main 已有改动，按 PR 流程）。
- [ ] 验收：CI 绿、单测全绿、独立 review PASS、APK 静态检查通过；未验证项（真机、真实 LLM 质量/译注、播放器交互）明确列出。

### Task 7（需另行授权）：发布 bypipe-5

- [ ] 用户确认后再执行：PR 合并（GitHub web-flow 签名）→ 在 merge commit 上 dispatch `publish_release=true` → 验证 release/APK/`.upstream-state`；发布说明包含全文校对/显示模式/译注及已知限制。
- 本计划**不自动**创建/推送 tag 或发布。

## 6. 验收标准与测试矩阵

### 6.1 自动测试（CI 执行）

| 测试 | 覆盖 |
|---|---|
| `SubtitleTranslatorTest.subtitlePromptRequiresTranslatorNotes` | 中/英文目标译注标记与约束；原规则/JSON 格式/数量要求仍在 |
| `SubtitleTranslatorTest.translatorNoteMarkerAndCount` | 中/英文标记选择；0/1/2 条计数 |
| `SubtitleTranslatorTest.proofreadPromptRequestsOnlyChangedLines` | changed-only JSON、不改写正确行、译注规则 |
| `SubtitleTranslatorTest.proofreadPayloadCarriesContextTitleAndLines` | title/before/lines/after、索引、temperature、用户 content JSON |
| `SubtitleTranslatorTest` 现有 4 项 | Retry-After/context-limit 行为不回归 |
| `BisubProofreadTest.buildReviewWindows` | 短/长文本窗口、60 行/6000 字符、上下文、索引、首行必进 |
| `BisubProofreadTest.applyReviewChanges` | 合法/空/等值/回退源/超长/越界/译注守卫 |
| `BisubProofreadTest.loadReviewSnapshotRoundTrip` | 缓存读回、时间戳、原文隔离、内联译注、坏缓存 |
| `BisubProofreadTest.normalizeDisplayMode`（或 BisubPrefsTest） | 默认/非法回退 |

> 说明：本地没有 Gradle/JDK25；上表由分支 CI 的 `testDebugUnitTest --tests "org.schabi.newpipe.bisub.*"` 执行。若编译期发现 Android 依赖导致纯 JUnit 不可用，应把纯逻辑进一步抽到无 Android 依赖的静态 helper，而不是删除测试；计划修订需记录。

### 6.2 CI/构建门禁

1. 分支 validation run：`check-upstream`、`build`（编译 release）、`Verify release APK signature`、`Run bisub unit tests`、`Upload APK artifact` 全部 success；不发布（`publish_release=false`）。
2. 干净 `git am`：`994c63d` + `patches/0001…` = `bypipe-rebase` HEAD；`patches-extractor/` 4 个不变。
3. XML/资源检查：所有 `app/src/main/res/**/*.xml` 解析；新字符串 default + zh-rCN 均有；无重复 `</resources>`。
4. 独立 code review PASS（无 BLOCKER/MAJOR）。

### 6.3 手工 smoke（需用户真机/模拟器；本环境无 adb/emulator）

1. 无译文：按钮「双语」→ 点击弹服务选择；选 LLM 开始翻译 → 进度 → 完成；按钮「双语」。
2. 完成态点击：菜单四项；当前模式打勾；「只显示译文」→ 播放只显示译文（含译注）；「双语」→ 两行；旋转全屏保持；点词查词仅双语可用。
3. 译注：挑选含双关/术语/生僻词的行，确认译文带简短 `（译注：…）`（中文目标）且不泛滥；校对能补/修/删注。
4. 手动「全文校对」：显示进度；成功后缓存/`reviewed` 标记；播放器加载新译文；重复点击有确认；429/断网失败保留初译并 toast。
5. 自动校对开关（默认关）：开启后新翻译出现校对进度；失败保留初译、不标 reviewed；关闭后无额外调用。
6. 「重新翻译」：选缓存 profile → 确认 → 删除旧缓存（含 `.reviewed`）→ 重译；选未缓存 profile → 直接启动并切 active；校对中点击被阻止。
7. 免费引擎：翻译可用；「全文校对」提示不支持；无译注。
8. 旧缓存：bypipe-4 的缓存直接手动全文校对，不重译；`.reviewed` 正确；删除/重译后不残留。
9. 多 profile/播放器其他视频：菜单作用于 active profile；播放器不误刷新其他视频；`caption_user_set_key` 使下一次播放自动选 bisub 轨（若用户未手动改选字幕）。

### 6.4 静态/产物检查

- 包名 `com.bypipe.app`；版本按发布任务推导；签名证书 `8B:53:F9:…:9E:05`；dex 含 `BisubDetailController`/`SubtitleTranslator`/`BisubManager`/`BisubSubtitleView`/`BisubCacheFragment`；MainActivity 无 `configChanges`。

## 7. 风险与回滚

| 风险 | 缓解 |
|---|---|
| 校对模型改坏正确译文/扩写 | changed-only 输出；只应用合法改动；空/回退源/超长/译注过多拒绝；失败保留初译；默认关 |
| 校对成本/耗时翻倍 | 默认关 + summary 明确提示；窗口/单请求阈值；独立 10 分钟预算；手动可按需 |
| 长视频窗口边界/索引错位 | 每行只校一次 + 前后 10 行上下文；索引越界丢弃；单测覆盖窗口 |
| 校对中删缓存/重译竞争 | `REVIEW_IN_FLIGHT` 阻止删除/重译；按钮禁用；重复点击幂等 |
| 回退重建丢失进度 | `attachButton` 识别校对中并重放进度；`LAST_REVIEW_PROGRESS`；`onProofreadFinished` 恢复 |
| 显示模式影响所有 bisub 轨/旧偏好 | 全局偏好明示；默认双语；按钮文案/菜单勾选；`caption_user_set_key` 复用既有自动选轨机制 |
| 只显示译文时点词/触控异常 | 单层绘制不建 hitLayers；`onTouchEvent` 返回 false；预览不受影响 |
| 译注过长破坏字幕 | prompt 限制每条/每行；守卫允许额外字符但拒绝异常长度；内联可换行；后续可做小字注 |
| 旧缓存/多 profile 不兼容 | 不 bump CACHE_VERSION；`.reviewed` 仅 sidecar；旧缓存可手动校对；删除路径统一清 `.reviewed` |
| 本地无法编译 | 所有任务经 CI validation；独立 review；纯逻辑测试先行；不伪造“本地通过” |

回滚：功能按新补丁（0079–0083）追加；如需撤回，可 revert 对应补丁/提交并重新生成 `patches/`；缓存 `.reviewed` 与显示模式偏好在旧版本被忽略（未知 key 无害），不会破坏旧缓存/旧行为。

## 8. 执行与发布流程（门禁）

1. 计划 review：两位独立 reviewer（技术/架构 + 功能/UX/提示词）→ 修复 → 复评 PASS。
2. 交用户审阅本计划；用户明确批准后才开始 Task 1–6；若用户修改 A1–A8/范围，先更新计划再执行。
3. 实现分支：基于当前 `main`（含 verified merge 流程）；在 `bypipe-rebase` 追加提交；重新生成 `patches/`；push 功能分支触发 CI validation；独立 code review；修复至 PASS。
4. 用户另行授权合并 PR（GitHub 网页/API 创建 merge commit，带绿色 Verified）与发布（`publish_release=true`）；发布前检查 `bypipe-5` 未被 schedule 抢占。
5. 发布后复核 release/APK/`.upstream-state`，更新计划执行记录与 README/ARCH。

## 9. 评审记录

| 轮次 | Reviewer | 结果 | 关键意见 | 处理 |
|---|---|---|---|---|
| — | 待 review | — | — | — |

## 10. 待用户确认（审阅时）

1. 设计假设 A1–A8 是否接受（尤其 A1 显示模式为全局偏好、A2 不新增 `译文（profile）` 轨、A5 已校对本可再校、A6 同模型校对、A8 内联译注）。
2. 方案 A 的自动校对默认关 + 手动「全文校对」是否符合预期；成本提示是否够清楚。
3. 译注格式（中文 `（译注：…）` / 其他 `(TN: …)`、每行最多 1 条、内联显示）是否接受；是否需要独立小字注（会增加渲染/VTT 改动，本次列为非目标）。
4. 是否确认按本计划执行；发布 bypipe-5 仍需另行确认。
