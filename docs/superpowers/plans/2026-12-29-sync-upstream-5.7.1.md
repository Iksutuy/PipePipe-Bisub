# 同步上游 PipePipe v5.7.1 实现计划

> **面向 AI 代理的工作者：** 必需子技能：使用 subagent-driven-development（推荐）或 executing-plans 逐任务实现此计划。步骤使用复选框（`- [ ]`）语法跟踪进度。

**目标：** 把 ByPipe 的基线从 PipePipe 5.6.2（Codeberg client `889b111` + extractor `60fbf00`）同步到官方 v5.7.1（GitHub client `994c63dd` + extractor `3f0e7424`），保留全部本地 ByPipe 改动，同时保留上游 5.7.1 的新功能。

**架构：** 不改上游历史：在完整历史克隆上重建本地 74 个补丁提交，`git rebase --onto 994c63dd 889b111` 逐个重放并解冲突；extractor 以 `3f0e7424` 为新基线重做 6 个补丁；补丁文件重新生成；CI 源改为 GitHub 并以官方 release tag → submodule pin 的方式探测上游。冲突裁决以本地 ByPipe 行为为准，上游新功能在不冲突时全部保留。

**技术栈：** Java/Kotlin Android（Gradle）、PipePipeExtractor、Git patch 栈、GitHub Actions、Bash。

**规格：** 用户指令（2026-12-29）："先plan再review，无误后开始同步，保留本地的改动为准"；目标版本为 GitHub `v5.7.1`（`main` 仅比 v5.7.1 多文档/发布脚本提交，client 仍为 5.7.1）。

## 全局约束

- **本地改动优先**：冲突时保留 ByPipe 行为、文案、包名、更新源、签名与全部功能；上游 5.7.1 新功能在不冲突时保留，能适配就适配，不得静默丢弃。
- **稳定版不受影响**：只在分支 `sync/upstream-5.7.1` 和 `.cache/sync-571` 工作区操作；合并前不修改 `main`、不覆盖 `bypipe-3` release。
- **ByPipe 身份不变**：`applicationId com.bypipe.app`、`versionName 5.7.1-ByPipe4`、`baseVersionCode 100004`、release tag `bypipe-4`、签名证书 SHA-256 `8B:53:F9:...:9E:05`、更新检查指向 `Iksutuy/PipePipe-Bisub`。
- **必须保留的本地功能**：双语字幕全链路（流式翻译/多引擎/profile/缓存/阅读器/样式编辑器/断点续译与严格完成判定/原音轨 auto 选源）、标题·简介·评论翻译与 LLM/免费回退、云备份（WebDAV/S3/坚果云）、生词本/学习中心/点词查询/Maimemo、B 站 SponsorBlock 镜像 `bsb.prts.cc`、B 站内嵌 SRT、应用内更新与安装兼容、调试日志、R8 keep、ByPipe 品牌/图标/启动页。
- **必须保留的上游 5.7.1 功能**：评论排序、YouTube Stable Volume、下载内嵌标题/上传者/封面、下载 YouTube SponsorBlock 章节、插件系统与账号、SABR/DRC 音频改进、feed 刷新性能与只抓频道视频、全屏/详情页修复、异步 DNS 重试、原音轨优先（`6beb168c`）等（完整 48 个提交见基线）。
- **不引入新运行时依赖**；不改变发布签名密钥；不新增网络端点（除已验证的 `bsb.prts.cc`）。
- **验证先于完成**：每个任务以可检查的构建/测试/`git am` 验证结束；最终必须有 CI 全绿 + APK 校验证据。

## 审查重点（Review Focus）

1. **本地行为被冲突解决吞掉**：例如 `0072` 全屏补丁按计划丢弃后，必须确认上游 `Revert detail refactor` + `3bcf7302` 已真正修复横屏全屏半黑屏；`0005` 重写后 B 站 SponsorBlock 仍显示并能取到 `bsb.prts.cc` 片段。
2. **上游 5.7.1 新功能丢失**：评论排序、Stable Volume、下载元数据/章节、插件系统、feed/播放器修复在冲突合并后仍需存在且可编译；不能为了保留本地旧结构把上游新代码整段回退。
3. **源与 pin 不一致**：CI 探测、`build.sh`、`.upstream-state` 三处必须同时指向 GitHub client `994c63dd` + extractor `3f0e7424`；探测不能再从 GitHub `dev`（当前 `61f7579`，已超出 v5.7.1）取头。
4. **extractor 5.7.1 重构适配**：异常层级重构、DRC 音频变体、HLS `audioTrackAconts`、B 站 SponsorBlock 移除都会影响 `0005`/`0006`；原音轨标记必须在 DASH/SABR/HLS 三条路径都写入 `AudioStream`。
5. **版本与发布链**：`5.7.1-ByPipe4`、`baseVersionCode 100004`、APK `versionCode 10000404`、tag `bypipe-4`、更新检查版本比较、R8 keep、签名证书必须全部正确；旧 `bypipe-3` 与历史 release 不受影响。

---

## 基线（Plan 前已核实，2026-12-29）

- 当前 `main`：`f302aac`（after `bypipe-3`），工作树干净；发布 [bypipe-3](https://github.com/Iksutuy/PipePipe-Bisub/releases/tag/bypipe-3) 成功，`.upstream-state` = `client=889b111...` `extractor=60fbf00...`。
- 补丁栈：`patches/` 74 个（0001–0074），`patches-extractor/` 6 个（0001–0006）。
- 上游基线关系：Codeberg client `889b111` 与 GitHub v5.6.2 `bd446b96` 只差 5 个启动图标 PNG；即本地补丁栈实质基于 v5.6.2。
- 上游目标：GitHub meta repo `InfinityLoop1308/PipePipe` **v5.7.1** 固定 `PipePipeClient=994c63dd`、`PipePipeExtractor=3f0e7424`；meta `main` 也固定同一对（只多 8 个文档/发布脚本提交）。GitHub client `dev` 已到 `61f7579`、extractor `main` 已到 `8c06357`，均超出 v5.7.1，不能直接跟。
- 上游差异：client 自 v5.6.2 起 **48 个提交 / 226–231 个文件**；extractor **16 个提交 / 63 个文件**。
- **详情页架构回退（关键）**：v5.7.x 执行了 `Revert "dev: videodetailfragment refactor"`，删除 Kotlin 版详情页与 tabs 重构文件（`DetailActions.kt`、`DetailTabsController.kt`、`DetailPlayerViewHost.kt`、`MiniPlayerSheetController.kt`、`video_detail_content.xml` 等 20 个文件），恢复 Java `VideoDetailFragment.java` + `fragment_video_detail.xml`。本地 9 个补丁直接触及这些被删文件：`0004/0015/0018/0019/0028/0058/0065/0068/0069`；其余补丁多数仍能对应到 5.7.1 文件。
- 冲突探测（非正式，`git apply --reject` 顺序重放）：client 74 个中 31 个干净、43 个出现冲突或依赖缺失（含连锁）；`.rej` 命中 `build.gradle`、`MainActivity.java`、`RouterActivity.java`、`ErrorPanelHelper.kt`、`strings.xml`、`settings_keys.xml`。extractor 6 个中 0001/0003/0004 干净，0002 已过时（上游仍保留 `SoundCloudGoPlusContentException`），0005 与 0006 冲突。
- 已识别的过时/需重写项：
  - client `0072`（旋转重建 Activity 修复全屏）：上游 commit `05` 回退 detail 重构 + `46`/`9` 修全屏，预期删除；若验证仍有问题再重做。
  - extractor `0002`（删除 `SoundCloudGoPlusContentException`）：上游 5.7.1 仍存在且无编译影响，预期删除。
  - extractor `0005`：上游已移除 B 站 SponsorBlock 与 `getSponsorBlockHeaders`，需**重新加回** `bsb.prts.cc` + Origin 头支持，而不是简单改 URL。
  - extractor `0006`：5.7.1 的 `AudioStream` 增加 DRC 变体、extractor 增加 HLS `audioTrackAconts`；标记需覆盖 DASH/SABR/HLS。
  - client `0058`（mini-player 恢复掉帧）：目标文件 `DetailPlayerViewHost.kt`/`MiniPlayerSheetController.kt` 在 5.7.1 已删除，且其 `MainActivity` configChanges 改动已被 0072 撤销；上游 5.7.1 无 `MainActivity` configChanges，另有播放器/详情页修复。预期**删除**，仅在验证发现回归时按新 Java 详情页重做。
  - client `0004/0015/0018/0019/0028/0065/0068/0069`（详情页按钮/provider 弹窗/字幕菜单/cached 菜单/标题·简介·评论翻译/翻译 UI）：**不是简单解冲突，而是从 Kotlin 详情页移植到 5.7.1 的 Java `VideoDetailFragment` + `fragment_video_detail.xml`**；需新建 `BisubDetailController.java` 承接 `DetailActions.kt` 中的双语控制逻辑，并保留 0019 的去服务/更新开关与 0065 的标题/简介/评论翻译入口。

## 文件结构

| 文件/目录 | 职责 |
|---|---|
| `docs/superpowers/plans/2026-12-29-sync-upstream-5.7.1.md` | 本计划与审查记录 |
| `patches/` | 重新生成的 client 补丁序列（删除 0058/0072 后预计 72 个；按实际编号更新文档） |
| `patches-extractor/` | 重新生成的 extractor 补丁（预计 5 个：0001/0002/0003/0004/0005 重编号） |
| `.github/workflows/build.yml` | GitHub 源、release tag→submodule pin 探测、构建/发布/测试 |
| `build.sh` | 本地构建 URL/默认 ref 同步到新源 |
| `.upstream-state` | 发布成功后由 CI 写入新 client/extractor/patch_hash |
| `README.md`、`docs/ARCHITECTURE.md` | 补丁数、上游版本、同步流程与新功能说明 |
| `/root/Projects/.cache/sync-571/PipePipeClient` | client 重放/解冲突工作区（不入库） |
| `/root/Projects/.cache/sync-571/PipePipeExtractor` | extractor 重放/解冲突工作区（不入库） |
| `/root/Projects/.cache/sync-571/patches-*` | 重新生成的补丁暂存（审查后复制回仓库） |

## 补丁处置总表

| 组 | 补丁 | 处置 | 重点冲突/动作 |
|---|---|---|---|
| 双语核心 | 0001–0015 | 保留 | `strings/settings`、`VideoPlaybackResolver`、`DetailActions`、provider profile、debug log |
| 详情页移植 | 0004、0015、0018、0019、0028、0065、0068、0069 | **移植到 Java 详情页** | 新建 `BisubDetailController.java` + 修改 `VideoDetailFragment.java`/`fragment_video_detail.xml`；`DetailActions.kt`/`DetailTabsController.kt`/`video_detail_content.xml` 已不存在 |
| 双语 UI/缓存 | 0016–0023 | 保留（0019 见上） | `MainActivity`/`RouterActivity` 全屏与旋转、菜单、阅读器、样式编辑器；`0019` 去服务/更新检查与上游插件/服务清单合并 |
| 品牌与资源 | 0024–0027、0066 | 保留并重放 | `strings.xml` 多语言、图标、启动页、`applicationId`、ByPipe/`bypipe-`；上游图标/strings 更新不能覆盖本地品牌 |
| 备份/引擎 | 0028–0038 | 保留 | `settings_keys`、`BisubPrefs`、WebDAV/S3/坚果云、百度/niutrans；上游设置分组变更 |
| 查词/学习 | 0039–0051 | 保留 | 阅读器/词典/生词本/Maimemo；上游详情重构回退后布局冲突 |
| 更新/调试/兼容 | 0052–0059 | 保留，`0058` **删除** | 上游 exception refactor、ErrorPanelHelper、HarmonyOS、更新下载安装；0058 目标文件已删除 |
| 审计/签名/SRT/翻译 | 0060–0071 | 保留 | 异常层级、R8 keep、B 站 SRT、auto 原音轨、标题/简介/评论翻译、LLM/免费回退 |
| 近期修复 | 0073–0074 | 保留（合并清理） | 断点续译/严格完成、Retry-After、JSON 解析、prompt 拼接 |
| 全屏 | 0072 | **删除**（待验证上游修复） | 验证 `Revert detail refactor` + 全屏修复；若仍有半黑屏则重做 |
| extractor | 0001/0003/0004 | 保留 | 5.7.1 异常重构、评论/插件代码可能影响上下文 |
| extractor | 0002 | **删除** | 上游仍保留该类 |
| extractor | 0005 | **重写** | 移除后的 B 站 SponsorBlock：`bsb.prts.cc`、Origin 头、无 `userAgent` 查询参数、投票端点 |
| extractor | 0006 | **重做** | `AudioStream` DRC 字段/构造器、DASH/SABR/HLS 全路径标记 |

---

## 任务

### 任务 1：重建可工作区与本地补丁基线

**交付物：** 两个完整上游克隆 + 可复现的本地 74 提交分支；确认本地补丁在旧基线 `889b111` 上 100% 可应用。

- [ ] 清理旧的探测目录 `/root/Projects/.cache/upstream-571*`、`upstream-ext-571`，保留当前 `.cache/bypipe-src` 不动。
- [ ] `git clone https://github.com/InfinityLoop1308/PipePipeClient.git /root/Projects/.cache/sync-571/PipePipeClient`（完整历史）；确认 `994c63dd` 存在。
- [ ] `git fetch https://codeberg.org/NullPointerException/PipePipeClient.git 889b111...`；`git checkout -b bypipe-rebase 889b111`；`git am /root/Projects/PipePipe-Bisub/patches/*.patch`，确认得到 74 个提交且 HEAD 与当前补丁栈一致（`git range-diff` 或 diff 当前 `bypipe-src` 树为空）。
- [ ] `git clone https://github.com/InfinityLoop1308/PipePipeExtractor.git` 并 checkout `3f0e7424`；确认当前提取器补丁 0001/0003/0004 可干净 `git am`，0002/0005/0006 留待任务 2。
- [ ] 记录基线：`git rev-parse`、补丁数、文件哈希；写入本计划"执行记录"。

**验证：** `git log --oneline 889b111..bypipe-rebase | wc -l == 74`；`git diff --stat` 与当前发布补丁树一致。

### 任务 2：Extractor 补丁适配到 5.7.1

**交付物：** 新 `patches-extractor/`（0001–0005）在干净 `3f0e7424` 上可 `git am`；`SponsorBlockExtractorHelper` 支持 B 站镜像；`AudioStream` 带原始/自动配音标记且三条音频路径均填充。

- [ ] 删除 0002。保留 0001/0003/0004，按 5.7.1 异常层级与评论/插件改动解冲突。
- [ ] 重写 0005：在 5.7.1 的 `SponsorBlockExtractorHelper` 重新支持 `ServiceList.BiliBili`；`getApiUrl` 返回 `https://bsb.prts.cc/api/`；请求省略 `userAgent` 但带 `Origin: PipePipe`（在 helper 内建 header map，或在 `BilibiliService` 恢复 `getSponsorBlockHeaders()`）；投票端点同样带 header。验证对 `https://bsb.prts.cc/api/skipSegments/...` 的请求格式与现有 bypipe-3 一致（可对照当前补丁 0005 与旧 extractor）。
- [ ] 重做 0006：在 `AudioStream` 5.7.1（含 DRC 构造器/Builder）加入 `autoDubbed`、`originalAudio` 与 getter；`ItagInfo` 加 flags；`YoutubeStreamExtractor` 在 DASH 直接格式、SABR、HLS（利用 `audioTrackAconts` 或 xtags）三条路径设置；保留 `extractAudioTrackTypeFromXtags` 启发式并适配 5.7.1 新增 DRC 分支。
- [ ] 编译验证：优先在本地 `./gradlew compileJava`（JDK 可用时）；否则以 CI 首次构建作为编译门禁并记录原因。
- [ ] 提交并 `git format-patch --start-number=1 3f0e7424..HEAD` 生成 0001–0005；复制到 `patches-extractor/` 前暂存审查；在干净 `3f0e7424` 上 `git am` 复验。

**验证：** `git am` 5 个补丁全通过；`SponsorBlockExtractorHelper.getApiUrl(BiliBili)` 返回 `bsb.prts.cc`；`AudioStream` 构造/Builder 调用点全部编译（`javac`/Gradle/CI）。

### 任务 3：Client 补丁 rebase 到 5.7.1（核心与低冲突补丁）

**交付物：** 在 `994c63dd` 上重放 0001–0038 等前端/核心补丁，冲突解决并记录；保留上游新功能。

- [ ] 在 `bypipe-rebase` 上执行 `git -c rerere.enabled=true rebase --onto 994c63d 889b111`；按顺序处理前段（0001–0038），每解决一个提交 `git add -A && git rebase --continue`。
- [ ] `strings.xml`/`values-*/strings.xml`/`settings_keys.xml`：合并策略为"两边并集"——保留上游新增 key 与本地 ByPipe key；同名 key 本地文案优先；重复/失效 key 清理并确认无资源编译错误。
- [ ] `MainActivity`/`RouterActivity`/`DetailActions`/`VideoDetailFragment`：以上游 5.7.1 全屏修复为基础，不强加 0072；保留本地双语按钮、旋转/全屏相关改动中仍需要的部分；冲突时以本地行为为准。
- [ ] `app/build.gradle`：保留本地 `applicationId`/签名/版本注入/ProGuard 配置，同时接受上游新依赖与构建配置（插件、Stable Volume、下载元数据等）。
- [ ] 每完成 5–10 个提交检查：`git status` 无未解决冲突、无 `.orig`/`.rej` 残留、无空提交（`git rebase --skip` 需记录原因）。

**验证：** 到 0038 结束无 rebase 冲突残留；`git diff --check` 无空白错误；资源 key 无同名重复（`grep` 检查）。

### 任务 4：Client 补丁 rebase 后半与冲突重灾区

**交付物：** 0039–0074 全部重放；`0072`/`0058` 删除；详情页逻辑移植到 Java；B 站 SponsorBlock、更新检查、品牌、查词、备份等本地功能保留。

- [ ] 继续 rebase 0039–0074；重点处理：`DetailTabsController`/`VideoDetailFragment`（上游 B 站 SponsorBlock 移除仅发生在已回退的 refactor，需确认最终代码仍显示 B 站 tab 并能调用新 extractor）、`ErrorPanelHelper.kt`、`MainActivity.java`、`app/build.gradle`。
- [ ] `0072`：`git rebase --skip` 并记录；在最终代码中确认上游全屏修复存在（`skip detail pager layout in fullscreen`、`Video stays black...`）。
- [ ] `0058`：`git rebase --skip` 删除（目标文件 `DetailPlayerViewHost.kt`/`MiniPlayerSheetController.kt` 在 5.7.1 不存在，configChanges 已被 0072 撤销）；确认上游播放器修复覆盖其性能意图。
- [ ] **详情页 Java 移植（本任务核心）**：在 5.7.1 的 `VideoDetailFragment.java` + `fragment_video_detail.xml` 上实现本地详情页行为：
  - [ ] 新建 `app/src/main/java/org/schabi/newpipe/bisub/BisubDetailController.java`，承接 `DetailActions.kt` 中的 `attachBisubButton`、`showBisubProfileDialog`、`startTranslationWithProfile`/`startTranslation`、provider 选择与进度回调；
  - [ ] `fragment_video_detail.xml` 增加 `detail_controls_bisub` 按钮（复用 `fragment_video_detail.xml`/`layout-large-land/` 兼容），`VideoDetailFragment.java` 初始化/销毁时绑定/解绑；
  - [ ] `0018`/`0028`：把 cached 双语字幕菜单条目、置顶逻辑移植到 5.7.1 的 `VideoPlaybackResolver`/`Player`/`PlayerTracksController`；
  - [ ] `0019`：在 Java 详情页/设置中保留去服务、更新检查与首启项；与 5.7.1 插件/账号/feed 设置合并；
  - [ ] `0065`：标题/简介/评论翻译入口接到 5.7.1 的 `DescriptionFragment.java`、`CommentsMiniInfoItemHolder.java` 与旧版详情页标题区，确保评论排序/回复 UI 不被破坏；
  - [ ] `0068`/`0069`：翻译按钮状态/渲染与 checked exception 处理按 5.7.1 的 Java 详情页/异常 API 适配；
  - [ ] 保留上游 5.7.1 全屏修复（`skip detail pager layout in fullscreen`、`Video stays black...`），不恢复 0058 的 `configChanges`。
- [ ] 适配上游 `6beb168c` 原音轨优先与 `AudioStreamSelector`/`StreamFilters`：保留本地 `0064` auto 逻辑，优先用 extractor flags，回退到上游 `audioTrackName` 含 original/default 的判定；显式源语言行为不变。
- [ ] 适配上游异常层级重构：本地 `BisubTextTranslator`/`SubtitleTranslator` 的异常捕获与 `ErrorPanelHelper` 引用按 5.7.1 API 调整（保留本地 0069 的 checked exception 修复语义）。
- [ ] 结束 rebase：确认 `git log --oneline 994c63d..HEAD` 数量 = 74 − 删除数；`git format-patch --start-number=1 994c63d..HEAD` 生成新 client 补丁，暂存待审。

**验证：** 所有补丁提交在 5.7.1 树上；本地功能 grep/代码走查清单全部命中；`git diff 994c63d..HEAD --stat` 与预期补丁文件集一致。

### 任务 5：功能保留与上游集成审查

**交付物：** 独立 reviewer 审查 diff；本地功能/上游功能双清单通过；必要回归测试/文档更新。

- [ ] 启动独立 code review（subagent 或 requesting-code-review）：逐项核对"必须保留的本地功能"与"必须保留的上游 5.7.1 功能"，找缺失/回退/死代码；输出分级问题。
- [ ] 修复所有 blocker/major；对 `0072` 删除、`0058` 删除、`0005` 重写、`0006` 重做给出证据（diff/代码行/命令）。
- [ ] 若新逻辑可纯函数测试（例如 audio flags 判定、版本/更新比较、JSON 解析已有测试），补/跑单测；保持 CI 运行 `org.schabi.newpipe.bisub.*`。
- [ ] 更新 `README.md`、`docs/ARCHITECTURE.md` 的版本、补丁数、上游 pin、同步说明；记录本计划执行结果。

**验证：** review 无未解决 blocker；文档与补丁数一致；`git status` 干净。

### 任务 6：CI / 本地构建 / 版本与发布配置

**交付物：** CI 与 `build.sh` 使用 GitHub 源并正确探测 v5.7.1；版本号/标签/更新链就绪。

- [ ] `.github/workflows/build.yml`：
  - `CLIENT_URL=https://github.com/InfinityLoop1308/PipePipeClient.git`；`EXTRACTOR_URL`/clone URL 改 GitHub `InfinityLoop1308/PipePipeExtractor.git`。
  - 探测逻辑改为**官方最新稳定 release tag**：`git ls-remote --tags --refs https://github.com/InfinityLoop1308/PipePipe.git 'v*'` 取稳定 `vX.Y.Z`（排除 beta/RC），浅克隆该 tag 的 meta repo，用 `git ls-tree` 取 `PipePipeClient`/`PipePipeExtractor` 两个 submodule SHA；失败则回退固定 pin `CLIENT_REF=994c63dd...` / `EXTRACTOR_REF=3f0e7424...`。不要探测 client `dev`（已到 `61f7579`）。
  - 默认输入/workflow_dispatch 空输入仍解析为探测到的 pin；`check-upstream` 注释同步更新；验证 `patch_hash` 仍覆盖新补丁。
  - 版本注入：`UPSTREAM_VERSION=5.7.1`、`VERSION_NAME=5.7.1-ByPipe4`、`BASE_VC=100004`；tag `bypipe-4`；更新检查仍指向本仓库 release。
- [ ] `build.sh`：URL 改 GitHub；注释/默认 ref 说明；本地 clone 能使用 `.upstream-state` 或参数。
- [ ] 检查 `README`/docs 的源 URL、补丁数、版本说明；暂不手工写 `.upstream-state`（发布成功后 CI 写入）。
- [ ] 在干净克隆上验证补丁可应用性（`git am` client/extractor）。

**验证：** 探测命令本地 dry-run 输出 `994c63dd`/`3f0e7424`；`grep` 无残留 Codeberg client URL；版本/标签字符串一致。

### 任务 7：分支 CI 验证与 bypipe-4 发布

**交付物：** 分支 CI 全绿 → 合并 main → `bypipe-4` release → APK 本地校验通过。

- [ ] 把新补丁、workflow、`build.sh`、文档提交到 `sync/upstream-5.7.1` 并推送分支；等待 push 触发的 validation（`publish_release=false`）：`check-upstream` 解析 v5.7.1 pin、`assembleRelease` 成功、签名校验、bisub 单测通过、artifact 上传。
- [ ] 若构建/测试失败：按日志修，直到分支 CI 绿；记录失败轮次与修复。
- [ ] 分支 CI 绿后，将 `sync/upstream-5.7.1` 合并到 `main`（保留历史，不 force push），推送 main；取消 push 触发的重复 validation（若需要）并 dispatch `build.yml -f publish_release=true`，发布 `bypipe-4`。
- [ ] 等待 `record-state` 成功；`git pull --ff-only`；确认 `.upstream-state` = `client=994c63dd...` `extractor=3f0e7424...` `status=success`。
- [ ] 下载 arm64 APK：`apksigner` 验证签名证书 SHA-256 一致；`aapt dump badging` 验证 `com.bypipe.app`、`5.7.1-ByPipe4`、`versionCode 10000404`；dex strings 验证 `BisubCacheFragment`/`SubtitleTranslator`/`BisubManager`；manifest 无 `configChanges` 回退（或按实际验证全屏修复路径）。
- [ ] 发布说明补齐：上游 5.7.1 变更摘要 + 保留的 ByPipe 功能 + 已知限制；更新 README/ARCHITECTURE 补丁数与版本。
- [ ] 清理 `.cache/sync-571` 临时大目录（保留 `bypipe-src` 或按需重建）；记录最终状态与验证证据。

**验证：** CI run `success`；release `bypipe-4` 资产 4 个 ABI；APK 校验输出；`.upstream-state` 更新；`git status` 干净。

---

## 风险与回滚

- **主要风险**：74 个补丁中有多个深度耦合 5.6.2 的 `VideoDetailFragment`/播放器/下载/设置结构；上游 5.7.1 回退了 Kotlin 详情页重构（恢复 Java `VideoDetailFragment`）并重构异常层级，9 个补丁目标文件已删除，必须**移植**而非仅解冲突；可能出现"解冲突后功能仍在、但行为细节退化"。
- **缓解**：逐提交 rebase（不一次性 squash）；每个功能组完成后 `git range-diff`/diff 核查；独立 feature audit；分支 CI 先验证；APK 本地校验后再 merge/release。
- **停止条件**：若某本地功能在 5.7.1 上无法在合理时间内等价实现（例如播放器 overlay 与新播放器架构冲突），停下来报告选项（保留 5.6.2、分阶段发布、或重做该功能），不强行发布半成品。
- **回滚**：`main` 在 merge 前不动；`bypipe-3` release 与历史 tag 不改；同步失败可直接丢弃 `sync/upstream-5.7.1` 分支，用户继续用 bypipe-3。

## 执行记录

- [ ] 计划审查：reviewer A（技术/rebase/CI）通过
- [ ] 计划审查：reviewer B（功能保留/验收）通过
- [ ] 计划修订：补充 v5.7.1 详情页回退（Kotlin→Java）移植范围、删除 0058、0072 处置（2026-12-29，待复评）
- [ ] 任务 1 完成
- [ ] 任务 2 完成
- [ ] 任务 3 完成
- [ ] 任务 4 完成
- [ ] 任务 5 完成
- [ ] 任务 6 完成
- [ ] 任务 7 完成
