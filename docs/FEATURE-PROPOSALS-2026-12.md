# BiPipe 功能提案短名单（2026-12）

- 2026-12-29 后续实施状态：提案 1（BiliBili 内嵌 SRT）已落为 patch 0062，提案 2 的核心部分（更新检查跟随构建仓库、versionCode/版本号修正、About 链接）已落为 patch 0063 与 CI 加固；提案 3/4/5 未实施，保留作为后续候选。
- 工作树：`/root/Projects/.worktrees/pipepipe-features`（分支 `docs/features-2026-12`）
- 审计基线：`PipePipeClient b91f008fb`（v5.5.0）+ `PipePipeExtractor 1a09d20e` + 61 个 client patch + 4 个 extractor patch 的真实源码树
- 当前上游：client `889b111eb`（v5.6.2 之后 dev，96 commits）、extractor `3f0e7424`（v5.7.1，64 commits）
- Fork 状态：`Iksutuy/PipePipe-Bisub` 于 2026-12-29 创建，0 release、0 workflow run；`origin` 为 fork，`parent` 为 `Destrudos6/PipePipe-Bisub`
- 代码行号基于上述基线源码树；新 patch 编号以补丁栈修复后的最终编号为准。

## 0. 结论速览

| 排名 | 提案 | 类型 | 成本 | 上游风险 | 备注 |
|---|---|---|---|---|---|
| 1 | BiliBili 内嵌 SRT 字幕翻译 | 新 patch | 0.5–1 天 | 低 | 功能价值最高，补齐 B 站承诺 |
| 2 | Fork 自更新与版本标识 | 新 patch + CI | 0.5–1 天 | 低 | 首个 fork release 的发布阻断项 |
| 3 | 自动/队列翻译与播放器内触发 | 新 patch | 1.5–2.5 天 | 中 | 解决每视频手动点「双语」 |
| 4 | 术语表与自定义翻译风格 | 新 patch | 1–1.5 天 | 低 | 提升 LLM 翻译一致性与可控性 |
| 5 | CJK 点词查词（日/中） | 新 patch | 2–3 天 | 中高 | 面向 B 站/NicoNico 的长线能力 |

**一句话结论**：先发 fork 前必须落地 #2（否则首个 release 会引导安装 parent 的 `bisub-112`，且版本号低于 parent 无法覆盖安装）；新功能首选 **#1 BiliBili 内嵌 SRT 字幕翻译**，其后做 #4 术语表或 #3 自动翻译。

## 1. 现状与证据

### 1.1 本地功能盘点（基线源码树）

| 领域 | 已有能力 | 实际缺口（证据） |
|---|---|---|
| 翻译管线 | 12 类引擎、多 profile、批量/并发/重试、逐批落盘、20 分钟预算 | 只接受 **URL 字幕轨**（`BisubManager.java:330-343` 的 `stream.isUrl()`）；`VttParser` 只解析 WebVTT/TTML（`VttParser.java:73-79`）；无术语表/自定义提示；无自动触发、无取消、失败重试不复用已译行 |
| 字幕渲染 | `BisubSubtitleView` 自绘双语、样式编辑器、逐词点击 | 点词只在双语轨选中时生效（`PlayerTracksController.kt:127-160` 切换 `bisubSubtitleView` 可见性；`PlayerLayoutController.kt:62-98` 挂触摸监听） |
| 查词/生词本 | 有道 + 微软；音标/发音/词形/考试标签；生词本、MoMo 同步 | 只切拉丁词：`BisubSubtitleView.hitWord`（`BisubSubtitleView.java:158-180`）与阅读页 `WORD` 正则（`BisubSubtitleReaderFragment.java:67-69`）都只匹配 `[A-Za-z]`；有道固定 `le=eng`（`YoudaoDictionary.java:35-45`） |
| 阅读书架 | 三种显示模式、点词查词、pin 保护、VTT 导出（缓存页） | 无阅读进度/续读、无全文搜索；CJK 查词同样缺失 |
| 云备份 | WebDAV/S3、手动/定时、保留份数、恢复后重连 | 上游 5.6.0 改了 `ContentSettingsManager.exportDatabase` 签名（`OutputStream` → `StoredFileHelper`），补丁 0029/0030 是主要冲突点；备份包含 API key/token/云凭证且未加密 |
| 更新/安装 | 固定 debug keystore、ABI 选择、APK 缓存校验、后台安装 | `BisubUpdateChecker` 硬编码 parent repo 与 `bisub-N` 解析；fork `run_number` 从 1 起；APK 校验不查包名/versionCode/签名（`BisubUpdateChecker.java:57-59, 96-105, 147-155, 165-203`） |
| 本地构建 | `build.sh` 克隆双仓 + `git am` client patch | **从未应用 `patches-extractor/*.patch`**（`build.sh:43-56` 只 checkout extractor）；默认 pin 仍是 v5.5.0（`build.sh:19-20`）；本地构建不注入 `bisubN` 版本号 |

关键事实：**双语翻译实际只在 YouTube 可用**。B 站 extractor 返回内嵌 SRT（`setContent(utils.bcc2srt(...), false)`，`MediaFormat.SRT`，`BillibiliStreamExtractor.java:805-822`；5.7.1 仍是同一实现），被 `isUrl()` 过滤掉，且 SRT 没有 `WEBVTT` 头会让 `parseVtt` 返回空；NicoNico 在基线 extractor 中没有字幕轨提取（5.7.0/5.7.1 提交也未新增）。B 站字幕还要求登录（extractor 检查 `getLoggedHeadersOrNull(..., "ai_subtitle")`）且排除充电专属视频。

### 1.2 上游 5.5.0 → 5.6.2 / extractor 5.7.1 的关键变化

- client：插件系统（`#110`，5.6.0）与插件撤销（`d4d5df091`）；评论排序先加后撤（`822e47de0` → `3c1533e34`）；SABR 播放/PO token/预读修复（`80661a414` 等）；seekbar 预览首次拖动即加载（`aa3160686`）；订阅刷新内存泄漏修复（`0e5081fca`）；TV/搜索修复（`45cf8a8a8`、`076c9f24f`、`e5b740568`）；设置备份改为 JSON 且兼容 NewPipe `preferences.json`、新增本地定时备份与独立导入/导出/重置（`b450e223f`、`4dbff674e`、`249534895`）；`VideoDetailFragment` 重构（`1628ce00f`）；播放器低缓冲选项（`ed868b17f`）；登录会话续期（`b353778aa`）。
- extractor：插件系统/1.x 兼容/异常层级重构；B 站合集与系列作为播放列表、短房间号、风控验证码、频道 API 模式修复、评论排序、SponsorBlock 后端下线；YouTube 评论图片、DRC 音轨、SID 授权、SABR post-live；NicoNico 缩略图播放按钮修复；时间/播放量解析缓存优化。
- 兼容热点（供补丁修复参考）：① `VideoDetailFragment.java` 被删除，改为 `VideoDetailFragment.kt` + `video_detail_content.xml` + `DetailActions.kt`，补丁 0004/0019 的详情页按钮与钩子必须迁移；② `ContentSettingsManager.exportDatabase` 改为接收 `StoredFileHelper`，`CloudBackupManager`（补丁 0030）与 0029 的缓存打包需适配；③ 插件系统改动服务列表/设置注册（`ServiceHelper`、`SettingsResourceRegistry`、`BackupSettingsFragment`、`MainSettingsFragment` 等），补丁 0019/0024 不能机械 rebase；④ 上游新增本地定时备份，与 bisub 云备份存在入口/格式重叠。
- 上游采纳结论：5.6.2 的播放/内存/TV/搜索/插件撤销等收益会随补丁栈修复直接获得，**不应另做 patch**；新功能均为 bisub 专有，走新 patch。PipePipe 上游已明确拒绝 LLM 字幕翻译（[#2804](https://github.com/InfinityLoop1308/PipePipe/issues/2804) 关闭，维护者回复 “We currently have no plan for this”），NewPipe 的 [#8612](https://github.com/TeamNewPipe/NewPipe/issues/8612)（双语字幕）、[#8023](https://github.com/TeamNewPipe/NewPipe/issues/8023)（自动翻译字幕）、[#5338](https://github.com/TeamNewPipe/NewPipe/issues/5338)（字幕自动翻译）仍开放，说明需求真实且只能由 bisub 自研。
- 上游来源：[PipePipeClient](https://codeberg.org/NullPointerException/PipePipeClient) / [PipePipeExtractor](https://codeberg.org/NullPointerException/PipePipeExtractor)（本地 `git log b91f008fb..889b111eb`、`git log 1a09d20e..3f0e7424`）。

### 1.3 Issue / 发布面

- parent [Destrudos6/PipePipe-Bisub](https://github.com/Destrudos6/PipePipe-Bisub) 的 24 个 issue 全部是 CI 自动创建的 `patch-broken`（[#21](https://github.com/Destrudos6/PipePipe-Bisub/issues/21)–[#24](https://github.com/Destrudos6/PipePipe-Bisub/issues/24) 仍 open，分别对应 2026-11-20 起的上游移动；#24 是 2026-12-21 的 5.6.2/5.7.1 构建失败），**没有用户功能请求**；最近 release 是 `bisub-112`（2026-11-04，v5.5.0）。
- 因此本短名单的“高价值”主要来自代码缺口 + 上游/NewPipe issue 证据，而不是本仓库的用户投票。

## 2. 提案（按优先级）

### 提案 1（排名 #1，功能首选）：BiliBili 内嵌 SRT 字幕翻译

**用户问题**
- B 站用户打开视频时看不到「双语」按钮：`resolveCacheTarget` 过滤掉非 URL 字幕轨（`BisubManager.java:330-343`），`attachButton` 走 `onUnavailable` 隐藏按钮（`BisubManager.java:383-389`）。
- 即使放开过滤，`VttParser.parse` 不认识 SRT（`VttParser.java:73-79, 88-96`），`downloadSubtitle` 会把内嵌 SRT 文本当 URL 去 GET（`BisubManager.java:1467`）。
- 这是 README“保留 YouTube / BiliBili / NicoNico”与“双语字幕翻译”之间的直接落差；B 站是中文用户的核心服务。

**建议 UX**
- 登录 B 站且当前视频有 CC/AI 字幕时，详情页出现「双语」按钮，后续翻译/缓存/播放器轨/阅读书架流程与 YouTube 完全一致。
- 未登录、无字幕轨或充电专属视频保持按钮隐藏；在 `BisubLog` 记录“无可用字幕轨（B 站字幕需登录）”，不新增阻塞弹窗。

**实现方案**
1. `BisubManager.resolveCacheTarget`：候选条件改为 `deliveryMethod != TORRENT && (stream.isUrl() || 非空 getContent())`；`SubtitlesStream` 内嵌轨默认 `DeliveryMethod.PROGRESSIVE_HTTP`，不会被误判。
2. `BisubManager.generateAndCache`（`BisubManager.java:945`）：URL 轨走原 `downloadSubtitle`；内嵌轨直接取 `target.source.getContent()`，不发起 HTTP；ReCaptcha 分支仅保留给 URL 轨。
3. `VttParser.parse`：按内容分派 TTML（`<`）/WebVTT（含 `WEBVTT`）/SRT（含 `-->`）；新增 `parseSrt`，按空行分块，跳过序号行，复用 `parseTiming`（已兼容逗号毫秒，`VttParser.java:337-352`）与 `cleanLine`（去 `<font>` 等标签与实体）；支持多行 cue 与坏块跳过。
4. 新增 patch：`patches/0062-Support-Bilibili-embedded-SRT-subtitles-in-bisub.patch`（编号以修复后为准），修改 `BisubManager.java`、`VttParser.java`，新增 `app/src/test/java/org/schabi/newpipe/bisub/VttParserTest.java`（`junit:4.13.2` 已在 `app/build.gradle:312`）。

**上游兼容风险**：低。只动 bisub 自有类；上游 5.7.1 的 B 站字幕仍是内嵌 SRT + 登录门槛，不改 extractor 即可工作；若未来 extractor 改为 URL 轨，原 URL 分支继续兼容。注意 `getContent()` 在内嵌轨上必须非空，需用真实 B 站响应/导出 SRT 验证。

**测试/验证**
- JUnit：SRT 的 CRLF/BOM、`HH:MM:SS,mmm`、多行、HTML 标签/实体、缺序号/坏块；VTT/TTML 回归；空内容。
- 真机：登录 B 站，找带 CC/AI 字幕的视频验证按钮出现、翻译完成、播放器与阅读页可读；未登录验证按钮隐藏；`adb logcat -s Bisub` 检查 cache target/parse 日志。
- 回归：YouTube VTT/TTML 字幕与旧缓存仍能命中。

**工作量**：4–8 小时（0.5–1 天，含测试；不含 B 站测试账号准备）。
**归属**：**新 patch**；属 bisub 专有，不能等上游（上游没有该需求计划）。

---

### 提案 2（排名 #2，P0 发布阻断）：Fork 自更新与版本标识

**用户问题**
- `BisubUpdateChecker` 硬编码 `Destrudos6/PipePipe-Bisub` 的 releases API，并把本地 `VERSION_NAME` 的 `bisubN` 与远端 tag `bisub-N` 比较（`BisubUpdateChecker.java:57-59, 96-105, 130-155`）。
- fork 的 `github.run_number` 从 1 重新计数：本地 `bisub1`（1）对 parent 最新 `bisub-112`（112）永远判为“有更新”；`findApkUrl` 会下载 parent 的 APK，`isUsableApk` 只验证文件可解析（`BisubUpdateChecker.java:199-203`），不校验包名/versionCode/签名。parent 与 fork 当前都继承仓库内同一份 `debug.keystore`、都用 `assembleDebug` 构建，包名同为 `InfinityLoop1309.NewPipeEnhanced.debug`（patch 0024 只改品牌，不改 `applicationId`）；parent `bisub-112` 的 versionCode 为 `100*(1110+112)+ABI ≈ 122,2xx`，fork 首版 `bisub-1` 为 `100*(1110+1)+ABI ≈ 111,1xx`，安装器会接受 parent 覆盖 fork，用户被静默切回 parent/旧上游构建。
- 反向同样成立：已装 parent `bisub-112`（v5.5.0）的用户无法直接覆盖安装 fork 首版（versionCode 更低，`INSTALL_FAILED_VERSION_DOWNGRADE`），只能卸载清数据。
- 另外 About 页 GitHub 链接仍指向 parent（patch 0024 中 `github_url` 为 `Destrudos6/PipePipe-Bisub`）；CI 固定 `versionName=5.5.0-bisub${RUN_NUM}`、`BISUB_VC=1110+RUN_NUM`（`build.yml:120-132`），而上游 5.6.2 已是 `5.6.2` / `baseVersionCode=1113`，fork 首版甚至低于上游 5.6.2 原生 APK。

**建议 UX**
- 「检查更新」查询 fork 自己的 releases；下载前校验包名、versionCode 与签名；绝不误装 parent。
- fork 首版 versionCode 高于 parent `bisub-112` 与上游 5.6.2，可从 parent 直接覆盖安装；后续 fork 版本单调递增；About 链接指向 fork。

**实现方案**
1. `app/build.gradle`：新增 `def bisubUpdateRepo = project.findProperty('bisubUpdateRepo') ?: 'Iksutuy/PipePipe-Bisub'`，在 `defaultConfig` 写入 `buildConfigField "String", "BISUB_UPDATE_REPO", "\"${bisubUpdateRepo}\""`（`buildConfig true` 已开启，`app/build.gradle:119-120`）。
2. `BisubUpdateChecker`：`RELEASES_API` 改为 `"https://api.github.com/repos/" + BuildConfig.BISUB_UPDATE_REPO + "/releases/latest"`；`isUsableApk` 增加 `PackageManager.getPackageArchiveInfo` 校验：包名等于 `BuildConfig.APPLICATION_ID`；APK versionCode 高于已安装版本（`getPackageInfo(..., 0)` 的 longVersionCode，API 28+ 分支）；签名证书摘要与自身一致（`GET_SIGNING_CERTIFICATES`/旧 `GET_SIGNATURES` 兼容）。校验失败删除缓存 APK 并报错。`parseRemoteNumber` 保持只接受 `bisub-N`；若改 tag 方案必须同步解析。
3. `.github/workflows/build.yml`：在 sed 前读取上游 `def baseVersionCode` 与 `def appVersionName`；`BISUB_VC=$((UP_BASE * 100 + RUN_NUM))`（APK 最终 versionCode 仍由 `100*base + ABI` 计算，保持 ABI 顺序与上限）；`versionName="${UP_VER}-bisub${RUN_NUM}"`；构建命令加 `-PbisubUpdateRepo=${{ github.repository }}`；release body 动态打印上游版本/真实 base 与 versionCode，不再写死 `5.5.0` / `1110`；保留注入断言并校验版本名。
4. `AboutActivity.kt:79`：GitHub 链接改用 `https://github.com/${BuildConfig.BISUB_UPDATE_REPO}`（或 BuildConfig 注入的 URL），替换写死的 `R.string.github_url`。
5. 文档：README 增加 fork 安装/更新说明；`docs/AUDIT-2026-11-04.md` 保持历史记录并加“fork 适配”注记。

**上游兼容风险**：低。改动集中在 bisub 文件、CI 与 About 一行；CI 需与补丁修复分支协调，避免同一文件重复改；`BuildConfig` 新字段不影响上游代码；tag 解析与 release 命名必须保持一致。

**测试/验证**
- 构造本地 `5.6.2-bisub1`：fork 仓库只有 `bisub-1` 时提示已是最新；不再请求 parent。
- 构造错误包名/低 versionCode/异签名 APK：`isUsableApk` 拒绝且不弹安装。
- 先装 parent `bisub-112`，再覆盖安装 fork 首版应成功（对比 `adb shell dumpsys package` 的 versionCode）。
- CI 手动触发/dry-run 验证版本注入输出、release notes 与 About 链接；确认 `build.yml` 断言仍会失败报警。

**工作量**：3–5 小时（0.5–1 天，含 CI 验证）。
**归属**：**新 patch（修改 0052/0024 或新增 0063）+ CI/build 配置**；fork 特有的维护/发布能力，不可能上游化。

---

### 提案 3：自动/队列翻译与播放器内触发

**用户问题**
- 目前翻译入口只有详情页的「双语」按钮（`fragment_video_detail.xml` 中 `detail_controls_bisub`，约 505-515 行；监听器在 `VideoDetailFragment.java:237-330`），且完成后的自动切轨也只在详情页监听器里（`VideoDetailFragment.java:292-305`）。
- 队列自动连播、后台播放或全屏播放时，后续视频没有「双语」入口；用户必须退出播放器回详情页逐个点。对“刷视频/看长列表”的语言学习场景摩擦很大。

**建议 UX**
- 设置 → 双语字幕新增“自动翻译播放的视频”（默认**关闭**，说明会消耗翻译额度、沿用当前 profile）。
- 开启后：播放有可用字幕轨的视频时自动开始翻译（已有缓存则直接复用，不重复请求）；完成后自动切到对应双语轨；队列下一集同样生效。手动「双语」按钮保留，同一视频不会重复启动（`BisubManager.IN_FLIGHT` 已去重）。
- 未开启时行为与现在完全一致。

**实现方案**
1. `BisubPrefs` 新增 `bisub_auto_translate_key`（默认 false）+ `Config` 字段；`bisub_settings.xml` 加 SwitchPreference；`strings.xml` / `values-zh-rCN` 增加标题与费用提示。
2. `BisubManager` 新增 `ensureAutoTranslation(StreamInfo info, ButtonListener listener)`（或复用 `attachButton` + `startTranslation`）：解析目标，已完成则回调/返回，进行中注册 listener，空闲则用当前 profile 启动。
3. 播放器钩子：在 `PlayerPlaybackStateController.onPlaying()`（已有 `player.currentStreamInfo`，`PlayerPlaybackStateController.kt:255`）或 `PlayerTracksController` 的 tracks 回调处读取设置并调用；listener 的 `onFinished(true)` 在主线程校验“当前播放仍是同一视频”（URL/videoId）后调用 `player.refreshSourcesAndSelectBilingualTrack(manager.activeBilingualTrackLanguage(info))`（已有方法，`Player.java:525`，当前由详情页调用）。
4. 为避免与上游播放器重构冲突，把自动逻辑放进新的 `bisub/BisubPlaybackCoordinator.kt`（约 60-100 行），播放器文件只加 1-2 行调用；详情页可选复用同一 coordinator 实现“打开详情页即自动开始”。
5. 新 patch（如 0064）；改动 `BisubManager/BisubPrefs`、`BisubPlaybackCoordinator.kt`、`PlayerPlaybackStateController.kt`（最小钩子）、设置 XML/strings。

**上游兼容风险**：中。`Player*Controller` 是上游高频改动区（本次 5.6.0 也重构了 detail/player 相关类），补丁修复后应再把钩子 rebase 到 5.6.2 的控制器；`Player.java` 已因补丁 0018/0028 有改动，需避免重复。自动翻译默认关闭是硬要求，避免用户无预期消耗付费 API。

**测试/验证**
- 单测/纯 Java 层验证 `ensureAutoTranslation` 的“已完成/进行中/空闲/配置不可用”分支与并发去重。
- 模拟 `onPlaying` 重复触发同一视频只启动一次；关闭设置无行为；已缓存视频不产生网络请求。
- 真机：队列放入 2–3 个有字幕视频，自动连播时逐个自动翻译并切轨；失败时只记录日志/Toast，不阻塞播放；`Bisub` logcat 检查每视频的 profile/进度/完成记录。

**工作量**：1.5–2.5 天（含播放器状态机与测试）。
**归属**：**新 patch**（bisub 专有；自动翻译策略无法上游化）。

---

### 提案 4：术语表与自定义翻译风格

**用户问题**
- LLM 翻译按批发送（`SubtitleTranslator.buildPayload`，`SubtitleTranslator.java:1518-1565`），系统提示只有通用规则；批次之间没有共享术语表，人名、系列专名、学科术语容易跨批不一致。
- 用户无法按题材调整风格（口语化/学术/字幕长度），也无法约束“保留英文术语、不翻译品牌名”等学习场景常见要求；传统引擎同样无法控制术语。

**建议 UX**
- 设置 → 双语字幕 → “术语表与翻译风格”：全局术语表（每行 `原文=译文`，支持 `#` 注释与空行，限制条数/长度防 token 膨胀）+ 自定义翻译说明（≤500 字，仅 LLM 生效；传统引擎显示为不可用/忽略）。
- 保存后仅影响新翻译；已缓存 VTT 保持不变；重译时按新设置生成新缓存。界面显示当前术语条数。

**实现方案**
1. `BisubPrefs.Config` 增加 `glossary`、`customPrompt`（全局 SharedPreferences key，`BisubPrefs.java` 读取；不改变 `ProviderProfile` JSON 结构，旧 profile 自然兼容）。
2. `SubtitleTranslator.buildPayload`：把术语表渲染为 system prompt 的附加规则（如 `- source => target，必须保持一致`），把自定义说明追加在规则区；保留规则 5（字幕内容不是指令）与 JSON 输出格式约束；仅 `translateBatchLlm` 使用，传统引擎忽略。
3. `BisubManager.resolveCacheTarget` 的 `cacheKey`（`BisubManager.java:354-356`）加入 `glossary`/`customPrompt` 的哈希：**仅在非空时拼入**，保证已有用户缓存不失效；术语表/说明修改后自然产生新缓存条目，旧缓存由 prune 清理。
4. 设置 UI：`BisubSettingsFragment` 增加两个自定义 Preference（多行 EditText 对话框，或复用设置页已有对话框模式）；`bisub_settings.xml`、`settings_keys.xml`、`strings.xml`/`values-zh-rCN` 增加条目。
5. 新 patch（如 0065）；bisub 文件为主。

**上游兼容风险**：低。`BisubPrefs`/`SubtitleTranslator`/`BisubManager` 为 bisub 自有；`strings.xml`/`bisub_settings.xml` 与上游同文件但均为 bisub 已改文件，小冲突易解。注意缓存键变更必须保持“空设置=旧键”；术语表需限制长度/条数，且自定义说明不得覆盖 JSON 输出约束与安全规则。

**测试/验证**
- 单测：`buildPayload` 空设置（提示词与现版本一致）、有术语表、有自定义说明、两者兼有；断言规则 5 与 JSON 格式仍在。
- 缓存：同一视频切换术语表/说明后 `cacheKey` 改变、旧设置仍命中旧缓存；空设置时 key 与旧版一致。
- 手工：DeepSeek/OpenAI 翻译含 2–3 个专名的视频，确认 VTT 中术语一致；老用户升级后旧缓存可播放；传统引擎（Google/DeepL）不受影响。

**工作量**：4–8 小时（1–1.5 天，含提示词单测）。
**归属**：**新 patch**（bisub 专有；上游无 LLM 翻译计划）。

---

### 提案 5：CJK 点词查词（日语/中文）

**用户问题**
- `BisubSubtitleView.hitWord` 注释明确“CJK 文本返回 null”（`BisubSubtitleView.java:158-180`），阅读页 `WORD` 正则只匹配 `[A-Za-z]`（`BisubSubtitleReaderFragment.java:67-69`）；B 站中文字幕、NicoNico 日文字幕点词无反应。
- `YoudaoDictionary` 固定 `le=eng` 且只请求 `web_trans/ec`（`YoudaoDictionary.java:35-45`）；实测有道 `le=ja` 返回 `jc`（现代日汉汉日词典，含假名/词性/例句），`le=zh` 返回 `web_trans`，具备扩展基础。
- 与“保留 B 站/NicoNico”和语言学习定位直接相关，但实现难度高于前四项。

**建议 UX**
- 点按日文/中文词弹出释义：日文走有道 `le=ja`/`jc`（读音、词性、释义、例句），中文走 `le=zh`/`web_trans`（或微软兜底）；保留发音、加生词本、MoMo 同步。
- 拉丁词行为不变；标点/空白/纯数字不触发弹窗；混合文本按脚本分段处理。

**实现方案**
1. 新增 `bisub/WordBoundaries.java`：拉丁词沿用现有正则；CJK 用 `java.text.BreakIterator.getWordInstance(Locale.JAPANESE/CHINESE)`（Android 上由 ICU 实现，minSdk 23 可用，需真机验证）；按文本是否含假名/汉字选择 locale，返回词的 offset 区间；过滤空白、标点、单字噪声。
2. `BisubSubtitleView`：用 `WordBoundaries` 替换 `wordAt`；`BisubSubtitleReaderFragment.spannedOriginal` 用同一 helper 生成 `WordSpan`；移除/放宽仅拉丁的 `WORD` 正则与 `isSingleLetterWord` 限制（CJK 单字是否可查按词典结果决定）。
3. `YoudaoDictionary`：按输入检测语言选择 `le`/`dicts`：日文 `le=ja&dicts=[web_trans,jc]`，中文 `le=zh&dicts=[web_trans]`；新增 `jc`（及必要时的 `ce`）解析，映射到 `WordEntry`（读音→phonetic、speech/发音、词性/释义、例句/网络释义）；解析失败回退 `web_trans`；`MicrosoftDictionary` 作为任意语言兜底。
4. `WordLookupService`：缓存键加入语言/脚本前缀（避免中/日同形词共用条目）；`WordEntry` 字段复用；`MaimemoClient` 对 CJK 词是否需要 `//` 前缀需按墨墨 API 实测（无词形变化可保持原样或跳过）。
5. 新 patch（如 0066）；涉及 4–6 个 bisub 文件 + 新的解析 fixture。

**上游兼容风险**：中。不碰上游代码；主要风险在于 `BreakIterator` 在 API 23 的分词质量与行为、以及有道非官方接口字段变化（`le=ja`/`le=zh` 需补真实响应 fixture）。`WordLookupService` 已有缓存/失败回退框架，可降低风险。

**测试/验证**
- 纯 Java：`WordBoundaries` 覆盖英文/日文/中文/混合/标点/单字/emoji；Youdao fixture（日文 `学習`/`猫`、中文 `猫`、未知词、空响应、截断）与错误回退；Microsoft 兜底。
- 真机：播放器双语轨与阅读页点击日/中词；生词本保存与 MoMo 同步；API 23/24 模拟器验证分词；`Bisub` logcat 记录语言/模块与解析结果。

**工作量**：2–3 天（含模拟器/真机与 fixture）。
**归属**：**新 patch**（bisub 专有；属长线探索，建议排在 #1/#4 之后）。

## 3. 快速维护项（Quick Wins）

1. **`build.sh` 补齐 extractor patch 与基线对齐**（~0.5 小时）
   - 现状：`build.sh:43-56` 只克隆/checkout extractor，从不 `git am patches-extractor/*.patch`，本地构建缺少 0003/0004 的 YouTube 评论时间戳转弹幕等改动，也无法复现 CI；`DEFAULT_CLIENT_REF`/`DEFAULT_EXTRACTOR_REF`（`build.sh:19-20`）仍 pin 在 v5.5.0（`b91f008fb`/`1a09d20e`），与 `.upstream-state` 的 `889b111e`/`3f0e7424` 不一致。
   - 修法：extractor checkout 后配置 git 身份并 `git am "$WORKDIR"/patches-extractor/*.patch`；默认 ref 改为读取 `.upstream-state` 或同步到修复后的 5.6.2/5.7.1；本地构建最好也注入 `bisub` 版本号（否则 `BisubUpdateChecker.parseLocalNumber()` 得 0，本地包永远提示有更新）。
2. **CI 版本注入/发布说明与 README 基线去硬编码**（~0.5–1 小时）
   - 现状：`build.yml:120-132` 固定 `5.5.0-bisub` 与 `1110 + RUN_NUM`；上游 5.6.2 已是 `5.6.2`/`1113`，fork `run_number` 从 1 起；release body 模板（`build.yml:154-164`）也写死 `5.5.0-bisub`、`1110`；README:94 仍写“上游基线 v5.5.0”。
   - 修法：按提案 2 动态读取上游 `appVersionName`/`baseVersionCode` 注入，并同步 workflow 模板、README 基线；补丁栈修复后更新 `docs/AUDIT-2026-11-04.md` 的“当前状态”注记与 patch 数量。
3. **翻译失败续传（避免重跑重复计费）**（~2–4 小时）
   - 现状：`generateAndCache` 每次从空 `translationMap` 开始（`BisubManager.java:945-1080`）；失败时虽然每批都原子写入部分 `.vtt`，但没有 `.done`，用户重试会重新发送已经译好的行（`BatchJob` 只处理当前内存批次）。当前也没有取消按钮。
   - 修法：重试时若 `.done` 不存在但 `.vtt` 存在，用 `VttParser.parse` 读回已有双语 cue，建立 `original -> 非空译文` 映射并跳过已译行；只信任当前 `cacheKey`/`CACHE_VERSION` 文件；可选加“取消翻译”按钮（置 `aborted` 并中断协调线程）。属可选小改，不阻塞主提案。

## 4. 最终建议

- **下一步功能实现：提案 1（BiliBili 内嵌 SRT 字幕翻译）**。它是当前核心承诺与实际能力之间最大的缺口，改动集中在 `BisubManager` + `VttParser`，不依赖上游重构，0.5–1 天可交付，且直接扩大可用用户群。
- **发布首个 fork release 之前必须先合入提案 2（fork 自更新与版本标识）**：否则 release 里的更新检查会下载 parent 的 `bisub-112` 覆盖 fork，且 fork 首版 versionCode 低于 parent，用户无法从 parent 直接覆盖安装。建议节奏：**#2（0.5–1 天，发布阻断）→ #1（0.5–1 天）→ #4（1–1.5 天）或 #3（1.5–2.5 天）→ #5（2–3 天）**。
- 若只能先做一件事且暂不发布：做 #1；若准备立刻发 fork 首个版本：先做 #2，再做 #1。

## 5. README / AUDIT 不准确与需更新之处

1. **README:94 / README:5 / README:83**：仍称上游基线 v5.5.0、61+4 patch 且“CI 自动应用并构建”；但 `.upstream-state` 已记 `client=889b111e`（v5.6.2 后）/`extractor=3f0e7424`（v5.7.1），parent 的 #21–#24 显示自 2026-11-20 起补丁栈无法应用到当前上游。README 未提示该状态，属严重过期；`build.sh` 默认 pin 也停留在 v5.5.0。
2. **README 功能范围夸大**：README:9-21 把“双语字幕翻译/点词查词”写成对保留服务通用；实际翻译只支持 URL 字幕轨（B 站内嵌 SRT 被过滤且 `VttParser` 不支持 SRT；NicoNico 无字幕轨），查词只在“双语轨选中 + 自绘视图”时生效且仅拉丁词、CJK 返回 null（阅读页同样）。README:47“仅保留 YouTube/BiliBili/NicoNico”与翻译能力矩阵不符。
3. **README:55“应用内更新也能真正生效”**：对 parent 成立；对 fork 当前不成立（更新器指向 parent、fork 版本号更低，见提案 2）。
4. **`docs/AUDIT-2026-11-04.md` 的树哈希自相矛盾**：§0 第 16 行写 client 树哈希 `bac113a1…`，§5 第 118 行写同一 61+4 补丁树的 client 树哈希 `ec5da6bf…`（extractor 都是 `08c199d5…`）；至少一处是旧值/笔误，建议核对后统一。
5. **AUDIT 时效性**：§0“CI 现状：每次 scheduled run 的 build job 成功”与 §5 的 `bisub-112` 编译验证是 2026-11-04 的事实，但 2026-11-20 起已被 #21–#24 推翻；作为历史审计可保留，但应加“截至 2026-12-29 当前补丁栈对 5.6.2/5.7.1 构建失败，见 issues #21–#24”的注记。
6. **README:24“本地缓存释义（离线可查）”**：仅对已加入生词本且释义已回填的词有效；未收藏词离线查不到（`LruCache` 仅内存、进程结束即失），建议措辞收紧为“已收藏词可离线查释义”。
