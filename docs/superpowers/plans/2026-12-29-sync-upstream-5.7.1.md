# 同步上游 PipePipe v5.7.1 实现计划（rev.2）

> **面向 AI 代理的工作者：** 必需子技能：使用 subagent-driven-development（推荐）或 executing-plans 逐任务实现此计划。步骤使用复选框（`- [ ]`）语法跟踪进度。

**目标：** 把 ByPipe 的基线从 PipePipe 5.6.2（Codeberg client `889b111` + extractor `60fbf00`）同步到官方 v5.7.1（GitHub client `994c63dd` + extractor `3f0e7424`），保留全部本地 ByPipe 改动，同时保留上游 5.7.1 的新功能。

**架构：** 不改上游历史：在完整历史克隆上重建本地 74 个补丁提交，`git rebase --onto 994c63dd 889b111` 逐个重放并解冲突；因 v5.7.x 回退了 Kotlin 详情页重构，9 个详情页补丁在重放到对应提交时**直接移植**到 5.7.1 的 Java `VideoDetailFragment` + 新建 `BisubDetailController`；extractor 以 `3f0e7424` 为新基线重做补丁（删除过时 2 个、重写 SponsorBlock 能力与音频标记）；补丁重新生成；CI 源改为 GitHub，以官方 release tag → meta submodule pin 探测上游。冲突裁决以本地 ByPipe 行为为准，上游新功能在不冲突时全部保留。

**技术栈：** Java/Kotlin Android（Gradle，JDK 25 / Android SDK）、PipePipeExtractor、Git patch 栈、GitHub Actions、Bash。

**规格：** 用户指令（2026-12-29）："先plan再review，无误后开始同步，保留本地的改动为准"；目标版本为 GitHub `v5.7.1`（meta `main` 仅比 v5.7.1 多 8 个文档/发布脚本提交，client/extractor pin 相同）。

## 全局约束

- **本地改动优先**：冲突时保留 ByPipe 行为、文案、包名、更新源、签名与全部功能；上游 5.7.1 新功能在不冲突时保留，能适配就适配，不得静默丢弃。
- **稳定版不受影响**：只在分支 `sync/upstream-5.7.1` 和临时工作区 `/root/Projects/.cache/sync-571` 操作；合并前不修改 `main`、不覆盖 `bypipe-3` release。
- **ByPipe 身份不变**：`applicationId com.bypipe.app`、`versionName` 由 CI 自动推导为 `5.7.1-ByPipe4`、`versionCode` 自动推导为 `10000404`（arm64；不硬编码 `BASE_VC`）、release tag `bypipe-4`、签名证书 SHA-256 `8B:53:F9:...:9E:05`、更新检查指向 `Iksutuy/PipePipe-Bisub`。`BUILD_NUM` 从现有 `bypipe-*` tag 推导，若 schedule 抢先生成 `bypipe-4` 则按实际 tag 调整。
- **必须保留的本地功能**（逐项验收，不能只按组检查）：
  - 双语字幕全链路：流式翻译、多引擎（LLM + Google/Microsoft/DeepL/LibreTranslate/百度/Niutrans）、provider profile、缓存浏览器、阅读器、样式编辑器、断点续译、严格完成判定、原音轨 auto 选源、标题·简介·评论翻译与 LLM/免费回退；
  - 经典弹幕默认、去首启公告/捐赠/上游更新弹窗、sleep-timer 反馈、字幕下载 ReCaptcha 回退、debug APK 签名、每个缓存译文一条字幕菜单项、备份确认/大小显示、百度/niutrans 鉴权回退、生词本未同步筛选/懒渲染、点词查询/学习中心/Maimemo；
  - 云备份（WebDAV/坚果云/S3）、B 站 SponsorBlock 镜像 `bsb.prts.cc`（含 B 站 tab 与首 P/直播门控）、B 站内嵌 SRT、应用内更新与安装兼容（含 HarmonyOS）、调试日志、R8 keep、ByPipe 品牌/图标/启动页；
  - 上游新功能：评论排序、Stable Volume、下载内嵌标题/上传者/封面、下载 YouTube SponsorBlock 章节、插件系统与账号、SABR/DRC 音频改进、feed 刷新性能与只抓频道视频、全屏/详情页修复、异步 DNS 重试、原音轨优先（`6beb168c`）、直播/播放列表/字幕等修复（完整矩阵见附录 A）。
- **不引入新运行时依赖**；不改变发布签名密钥；除已验证的 `bsb.prts.cc` 外不新增网络端点。
- **环境约束**：本机只有 JDK 21、无 `ANDROID_HOME`（SDK 在 `~/Android/Sdk`，build-tools `36.1.0`），上游 client/extractor 均要求 JDK 25；extractor 测试任务默认禁用。**本地无法跑 Gradle 编译/测试，CI 是唯一编译/单测门禁**；`/tmp` 是**每次 bash 调用重建的临时 tmpfs**（已实测跨调用不保留），不能作为工作区；`/root/Projects` 只剩 2.2G，重放工作区放 `/root/Projects/.cache/sync-571`（完整克隆实测约 352MB + 80MB = 432MB；清理旧探测目录释放约 185MB）。
- **验证先于完成**：每个任务以可检查的 `git am`/diff/grep/脚本验证结束；最终必须有 CI 全绿 + APK 静态校验证据；运行态设备测试受环境限制（无 adb/emulator），按"已知未真机验证"明确记录并提供用户 smoke 清单。

## 审查重点（Review Focus）

1. **本地行为被冲突解决吞掉**：`0072`/`0058` 删除后，最终 `AndroidManifest.xml`/`MainActivity.java` 必须**无** `configChanges`（这是横屏全屏半黑屏的真正修复条件；上游 `3bcf7302`/`fc09344d` 只是相关修复）；B 站 SponsorBlock 必须同时恢复 `SPONSORBLOCK` capability、三条请求路径的 headers、`bsb.prts.cc` 与首 P/直播门控，否则 tab 静默消失。
2. **上游 5.7.1 新功能丢失**：`VideoPlaybackResolver` 被上游重写（`+118/-91`，拆 `selectVideo`/`selectAudio`、`AudioStreamSelector`、SABR/HLS/DRC），不能为了保留本地 hook 回退；评论排序/长评论、Stable Volume、下载元数据/章节、插件/旧服务替换、feed 行为必须在最终树中可验证；验收矩阵见附录 A。
3. **源与 pin 不一致**：CI 探测、`build.sh`、`.upstream-state` 三处必须同时指向 GitHub client `994c63dd` + extractor `3f0e7424`；探测不能再从 GitHub `dev`（当前 `61f7579`，已超出 v5.7.1）取头；探测失败时必须输出固定 pin（不能留空导致回退到旧的 `889b111` 状态）；`build.sh` 的 fallback SHA 也要改。
4. **extractor 5.7.1 重构适配**：异常层级重构、DRC 音频变体、HLS 两条音频构建路径、B 站 SponsorBlock 移除；原音轨标记必须在 **SABR / DASH / HLS 两条循环** 全部写入 `AudioStream`，且保留 `isOriginalAudio()`/`isAutoDubbed()` 公共名（client `0073` 依赖）。
5. **顺序/发布/环境**：详情页移植必须在 commit `0004` 处完成（不能等 Task 4），最终补丁数按 `git format-patch` 实际输出（预计 72）；push validation 默认**不跑**签名校验（仅 publish=true 跑；本计划将改为有签名密钥时也跑 + 本地校验）；merge 后 schedule 可能抢先发 `bypipe-4`，dispatch 前必须检查 tag/release；本机不能编译，不能声称本地构建通过。

---

## 基线（已核实，2026-12-29）

- 当前 `main`：`f302aac`（after `bypipe-3`），工作树干净；发布 [bypipe-3](https://github.com/Iksutuy/PipePipe-Bisub/releases/tag/bypipe-3) 成功；`.upstream-state` = `client=889b111...` `extractor=60fbf00...`。
- 补丁栈：`patches/` 74 个（0001–0074），`patches-extractor/` 6 个（0001–0006）。
- 上游基线关系：Codeberg client `889b111` 与 GitHub v5.6.2 `bd446b96` 只差 5 个启动图标 PNG；本地补丁栈实质基于 v5.6.2。
- 上游目标：GitHub meta `InfinityLoop1308/PipePipe` **v5.7.1** 固定 client `994c63dd`、extractor `3f0e7424`；meta `main` pin 相同。GitHub client `dev=61f7579`、extractor `main=8c06357` 已超出 v5.7.1，不能跟。
- 上游差异：client **48 提交 / 231 文件**；extractor **16 提交 / 63 文件**。
- **详情页架构回退（关键）**：v5.7.x 执行 `Revert "dev: videodetailfragment refactor"`，删除 `DetailActions.kt`、`DetailTabsController.kt`、`DetailPlayerViewHost.kt`、`MiniPlayerSheetController.kt`、`video_detail_content.xml` 等 20 个文件，恢复 Java `VideoDetailFragment.java` + `fragment_video_detail.xml`。本地 9 个补丁触及被删文件：`0004/0015/0018/0019/0028/0058/0065/0068/0069`。
- 上游其他关键变化：`VideoPlaybackResolver` 重写（209 行 diff）；异常层级/`ErrorPanelHelper`/`RouterActivity` 重构；B 站 SponsorBlock 能力与 `getSponsorBlockHeaders()` 被移除；extractor 新增 DRC 变体、HLS `audioTrackAconts`；client `MainActivity` 无 `configChanges`；上游图标比例修复 `8af99d2b1`（ByPipe 图标有意覆盖）。
- 冲突探测（非正式 `git apply --reject`）：client 74 个中 31 个干净、43 个冲突/依赖缺失（含连锁）；extractor 6 个中旧 0003/0004 干净，旧 0001 仅 6 行注释（上游已内置同样服务清单，**可删**）、旧 0002 过时（异常类仍在，**可删**）、旧 0005/0006 冲突（需重写/重做）。
- 环境：JDK 21（无 25）、无 `ANDROID_HOME`、`~/Android/Sdk/build-tools/36.1.0` 存在、无 adb/emulator；`/tmp` 7.8G free、工作区 2.2G free。
- 已确认 `git am` 74 个补丁在 `889b111` 上得到 74 提交且树与当前 `bypipe-src` 一致（ reviewer 验证），`git rebase --onto 994c63dd 889b111` 是正确形式。

## 计划审查与修订记录

初审（commit `5fea7b8`）两位独立 reviewer 均 **BLOCK**；rev.2 已处理全部 blocker/major：

| 编号 | 审查问题 | 修订 |
|---|---|---|
| B1 | B 站 SponsorBlock 只改 URL 不够：`BilibiliService` 缺 `SPONSORBLOCK` capability、缺三条路径 headers、client 缺首 P/直播门控，tab 会消失 | Task 2 恢复 capability + `Origin: PipePipe` headers 覆盖 GET/submit/vote；Task 4 保持 `shouldShowSponsorBlock()` 仅 capability（`initTabs()` 先调用），在 `updateTabs(info)` 加直播/首 P 排除并验证首屏不 NPE |
| B2 | extractor 0006 未覆盖 DASH 直接格式与 HLS 两条循环；可能静默破坏 auto 原音轨 | Task 2 明确 SABR/DASH/HLS（`#EXT-X-MEDIA` + `audioTrackUrls/audioTrackAconts`）逐路径写 flags；保留公共 getter；验证脚本/CI 编译 |
| M1 | 详情页移植放 Task 4 与 commit 0004 冲突；`VideoPlaybackResolver` 是隐藏大改 | 移植提前到 Task 3 的 commit 0004；新增 resolver-port 子任务保留 5.7.1 音视频选择；单独列异常重构适配 |
| M2 | 上游 5.7.1 验收未逐项、缺运行态门禁 | 新增附录 A（48 提交→用户可见验收矩阵）、附录 B（本地功能 + 场景清单）；环境无设备，明确静态/CI 门禁 + 用户真机 smoke 与已知限制 |
| M3 | `0019` 与插件/旧服务语义未定义；extractor 0001 冗余 | 明确策略：内置仅 YT/B站/Nico，插件提供的旧服务仍可用；extractor 旧 0001/0002 删除，旧→新编号映射 |
| M4 | `0072`/`0058` 删除理由写成上游修复半黑屏，不准确 | 改为"最终 MainActivity 无 configChanges"验证 + 旋转全屏测试；记录 0058 掉帧意图放弃 |
| M5 | 本地无 JDK25/Android SDK、磁盘紧张、无法编译 | 工作区改 `/root/Projects/.cache/sync-571`；CI 唯一编译/单测门禁；本地只做 git/静态/APK 工具验证 |
| M6 | `build.sh` fallback 仍为 5.6.2 | Task 6 更新 fallback 到 `994c63dd`/`3f0e7424` 并验证 |
| push 签名门禁 | push validation 不跑签名校验 | 计划改为：workflow 在签名密钥可用时也跑签名校验（fork PR 仍跳过），并在本地对 artifact/publish APK 复核；不误称 push 一定校验 |
| 探测 fallback | 失败留空会回退旧 state；未处理新 tag 漂移；clone 位置 | Task 6 明确失败输出固定 pin、`changed` 对比、`$RUNNER_TEMP`、稳定 tag 正则、push 前检查最新 tag 与 dispatch input 覆盖 |
| 发布序号竞争 | schedule 可能抢先发 bypipe-4，dispatch 变 bypipe-5 | Task 7 merge 后先查 tag/release，若已发布则跳过 dispatch；版本按实际 `BUILD_NUM` 记录 |
| 其它 minor | 补丁编号/计数、`git add -A`、空提交、resolver、图标比例、字符串并集、AudioStream equals | 纳入对应任务与验收清单 |

## 文件结构

| 文件/目录 | 职责 |
|---|---|
| `docs/superpowers/plans/2026-12-29-sync-upstream-5.7.1.md` | 本计划、审查与执行记录 |
| `patches/` | 重新生成的 client 补丁序列（预计 72 个：删除 0058/0072；按实际编号/数量更新文档） |
| `patches-extractor/` | 重新生成的 extractor 补丁（4 个；old→new 映射见任务 2） |
| `app/src/main/java/org/schabi/newpipe/bisub/BisubDetailController.java` | **新增**：承接旧 `DetailActions.kt` 的双语按钮/provider 弹窗/翻译启动逻辑；由 `VideoDetailFragment.java` 调用 |
| `app/src/main/java/org/schabi/newpipe/fragments/detail/VideoDetailFragment.java` | 接入 ByPipe 按钮、进度回调、`updateTabs(info)` 首 P/直播门控（`shouldShowSponsorBlock()` 保持 capability-only）、评论/标题翻译入口 |
| `app/src/main/res/layout/fragment_video_detail.xml` | 加 `detail_controls_bisub` 按钮（与 `layout-large-land/` 兼容） |
| `app/src/main/java/org/schabi/newpipe/player/resolver/VideoPlaybackResolver.java` | **保留 5.7.1 新解析逻辑**，只加 BISUB 字幕源/缓存轨 hook |
| `app/src/main/java/org/schabi/newpipe/player/Player.java`、`PlayerTracksController.kt` | cached 双语菜单条目/置顶、翻译状态 |
| `.github/workflows/build.yml` | GitHub 源、release tag→submodule pin 探测、签名校验门禁、构建/发布/测试 |
| `build.sh` | GitHub URL 与 fallback SHA 更新 |
| `.upstream-state` | 发布成功后由 CI 写入新 pin/patch_hash（不手写） |
| `README.md`、`docs/ARCHITECTURE.md` | 版本、补丁数、上游 pin、详情页移植与同步说明 |
| `/root/Projects/.cache/sync-571/PipePipeClient`、`/root/Projects/.cache/sync-571/PipePipeExtractor` | 重放/解冲突工作区（不入库，临时） |

## 补丁处置总表

| 组 | 补丁 | 处置 | 重点 |
|---|---|---|---|
| 双语核心 | 0001–0003、0005–0015 | 保留 | `strings/settings`、`VideoPlaybackResolver`、`BisubManager`、provider profile、debug log |
| 详情页移植 | **0004**、0015、0018、0019、0028、0065、0068、0069 | **在对应提交上直接移植到 Java 详情页**（不新增补丁） | 0004 建 `BisubDetailController` + `fragment_video_detail.xml` + `VideoDetailFragment.java`；后续补丁改 helper/Java；`0019` 保留去服务/更新并兼容插件；`0065` 标题/简介/评论；`0068/0069` UI/异常 |
| 双语 UI/缓存 | 0016–0023 | 保留（0019 见上） | 阅读器、样式编辑、菜单、MainActivity/RouterActivity；不改回 Kotlin 详情页 |
| 品牌与资源 | 0024–0027、0066 | 保留 | strings 并集、ByPipe 图标/启动页、`com.bypipe.app`；上游图标比例修复被 ByPipe 图标覆盖（记录） |
| 备份/引擎 | 0029–0038 | 保留 | WebDAV/S3/坚果云、百度/niutrans；`0038` sleep-timer 反馈 |
| 查词/学习 | 0039–0051 | 保留 | 阅读器/词典/生词本/Maimemo；`0049` 懒渲染/未同步筛选 |
| 更新/调试/兼容 | 0052–0057、0059 | 保留 | 更新检查、debug log、安装/HarmonyOS、ReCaptcha（0054）；上游异常重构 |
| 审计/签名/SRT/翻译 | 0060–0071 | 保留 | R8 keep、B 站 SRT、auto 原音轨、标题/简介/评论翻译、LLM/免费回退、checked exception |
| 清理/修复 | 0073–0074 | 保留（合并整理） | 断点续译/严格完成、Retry-After、JSON 解析、prompt |
| 全屏/掉帧 | 0058、0072 | **删除** | 0058 目标文件已删除、configChanges 由 0072 撤销；最终验证 MainActivity 无 configChanges + 旋转全屏 |
| extractor | 旧 0001、0002 | **删除** | 0001 仅 6 行注释且上游已同构；0002 上游保留异常类 |
| extractor | 旧 0003→新 0001、旧 0004→新 0002 | 保留，重编号 | 时间戳评论/回退；5.7.1 异常与插件改动解冲突 |
| extractor | 旧 0005→新 0003 | **重写** | `BilibiliService` 加回 `SPONSORBLOCK`；`getApiUrl(BiliBili)=bsb.prts.cc`；GET/submit/vote 三路径无 `userAgent`、带 `Origin: PipePipe` |
| extractor | 旧 0006→新 0004 | **重做** | AudioStream 5.7.1 DRC 构造器/Builder + flags；SABR/DASH/HLS 两循环；ItagInfo；`extractAudioTrackTypeFromXtags` |

## 任务

### 任务 1：重建可工作区与本地补丁基线

**交付物：** `/root/Projects/.cache/sync-571` 两个完整上游克隆 + 可复现的 74 提交分支；确认旧基线 100% 可应用。

- [ ] 清理旧探测目录（`/root/Projects/.cache/upstream-571*`、`upstream-ext-571`，约 185M）与不再需要的 `out*` 临时目录，释放磁盘；保留 `.cache/bypipe-src` 作为旧补丁栈对照。`/tmp` 跨调用不保留，所有工作区/补丁暂存都放 `/root/Projects/.cache/sync-571`。
- [ ] `git clone https://github.com/InfinityLoop1308/PipePipeClient.git /root/Projects/.cache/sync-571/PipePipeClient`（完整历史，供 3-way 冲突与 rebase）；`git fetch https://codeberg.org/NullPointerException/PipePipeClient.git 889b111...`；确认 `994c63dd`、`bd446b96`、`889b111` 均存在。
- [ ] `git checkout -b bypipe-rebase 889b111`；`git am /root/Projects/PipePipe-Bisub/patches/*.patch` → 74 提交；`git rev-parse HEAD^{tree}` 与当前 `bypipe-src` 树一致。
- [ ] 克隆 extractor 到 `/root/Projects/.cache/sync-571/PipePipeExtractor` 并 checkout `3f0e7424`；确认旧 0003/0004 可按序 `git am`；不修改旧补丁文件。
- [ ] 记录基线：两个 `git rev-parse`、补丁数、树哈希；写入执行记录。

**验证：** `git log --oneline 889b111..bypipe-rebase | wc -l == 74`；树 diff 为空；不运行 Gradle（JDK 21 不支持）。

### 任务 2：Extractor 补丁适配到 5.7.1（新 0001–0004）

**交付物：** `patches-extractor/` 4 个补丁在干净 `3f0e7424` 上可 `git am`；B 站 SponsorBlock 能力/三路径 headers/镜像完整；AudioStream flags 覆盖 SABR/DASH/HLS。

- [ ] 删除旧 0001/0002；重编号：旧 0003→新 0001、旧 0004→新 0002、旧 0005→新 0003、旧 0006→新 0004；清空旧 `patches-extractor/` 后再复制，避免残留。
- [ ] 新 0001/0002（评论）：按 5.7.1 异常/插件/评论改动解冲突；保留原行为。
- [ ] 新 0003（B 站 SponsorBlock）：
  - [ ] `BilibiliService.java` 构造函数恢复 `SPONSORBLOCK` capability（`Arrays.asList(VIDEO, COMMENTS, BULLET_COMMENTS, SPONSORBLOCK)`）；确认 `getMediaCapabilities()` 可被 client `shouldShowSponsorBlock()` 读取；
  - [ ] `SponsorBlockExtractorHelper.getApiUrl` 对 BiliBili 返回 `https://bsb.prts.cc/api/`；
  - [ ] 恢复 headers（helper 内 `Origin: PipePipe` map 或 `BilibiliService.getSponsorBlockHeaders()`），**覆盖 GET `getSegments`、POST `submitSponsorBlockSegment`、POST `submitSponsorBlockSegmentVote` 三条路径**；B 站镜像请求**不带** `userAgent` 查询参数，YouTube 保持 `userAgent`；
  - [ ] `isBiliBiliSponsorServer` 兼容 `bsb.prts.cc`/`bsbsb.top`；保留 vote URL；
  - [ ] 对照 bypipe-3 的 `0005` 与旧 extractor 行为，确保片段解析/跳过/提交/投票语义一致。
- [ ] 新 0004（原音轨/自动配音标记）：
  - [ ] `AudioStream` 5.7.1：在私有构造器（含 `drc` 参数）与 Builder 中加 `autoDubbed`/`originalAudio` + `setAutoDubbed`/`setOriginalAudio` + getter `isOriginalAudio()`/`isAutoDubbed()`；检查 `equals`/`hashCode`/`toString` 是否需包含 flags；保留 DRC 字段与 `setIsDrc`；
  - [ ] `ItagInfo` 加 flags + `setAudioTrackFlags`/getter；
  - [ ] SABR：`format.isOriginalAudio()` + `extractAudioTrackTypeFromXtags(format.getXtags())` → builder flags；
  - [ ] DASH 直接格式：从 `ItagInfo` 把 flags 写入 `AudioStream.Builder`（当前旧 0006 只写 `ItagInfo` 未写 DASH builder，必须补）；
  - [ ] HLS 两条路径：`#EXT-X-MEDIA:TYPE=AUDIO` 循环用 `extractHlsXtagsValue(uri,"acont")`/NAME 判定；`audioTrackUrls`/`audioTrackAconts` 循环用 `audioTrackAconts.get(trackId)` 判定；`original`→original，`dubbed-auto`→autoDubbed；
  - [ ] 保留 `extractAudioTrackTypeFromXtags` 启发式（Base64/base64url 解码 `acont`：original/dubbed-auto/dubbed/descriptive/secondary），处理 null/异常。
- [ ] 验证脚本（不入库）：用 Python 构造 `acont=original`、`acont=dubbed-auto` 的 base64 xtags fixture，与 helper 逻辑比对；grep 三路径 flags；`git diff --check`。
- [ ] 提交并 `git format-patch --start-number=1 3f0e7424..HEAD` → 新 0001–0004；在干净 `3f0e7424` 上 `git am` 复验。
- [ ] 本地不跑 Gradle（JDK25 缺失、extractor test 任务禁用）；编译由 CI 任务 7 验证并记录。

**验证：** `git am` 4 个全通过；`BilibiliService` 含 `SPONSORBLOCK`；`SponsorBlockExtractorHelper` 三条路径引用 headers/无 userAgent；`AudioStream` 构造点编译由 CI 门禁；flags 在 SABR/DASH/HLS 两循环代码走查通过。

### 任务 3：Client 补丁 rebase（0001–0033，含详情页移植起点）

**交付物：** 在 `994c63dd` 上重放 0001–0033；commit 0004 在重建时直接完成 Java 详情页移植；`0003` resolver 适配保留上游新逻辑。

- [ ] 在 `/root/Projects/.cache/sync-571/PipePipeClient` 的 `bypipe-rebase` 上执行 `git -c rerere.enabled=true rebase --onto 994c63dd 889b111`；逐个提交解决；**不要 `git add -A`**，显式 `git add <resolved files>`，每次 `git rebase --continue` 前清理 `*.rej`/`*.orig`。
- [ ] **commit 0003（resolver）**：先读懂 5.7.1 `VideoPlaybackResolver` 的 `selectVideo`/`selectAudio`、`AudioStreamSelector.getFilteredAudioStreams`、SABR/HLS post-live、DRC/原音轨逻辑；保留上游选择逻辑，仅把本地 BISUB 字幕源/缓存轨 hook 接到新结构；不得回退上游音视频选择。
- [ ] **commit 0004（详情页移植）**：
  - [ ] 新增 `BisubDetailController.java`：从旧 `DetailActions.kt` 迁移 `attachBisubButton`、`showBisubProfileDialog`、`startTranslationWithProfile`/`startTranslation`、`BisubManager.ButtonListener` 状态、进度/Toast/完成后重建字幕源；
  - [ ] `fragment_video_detail.xml`（及 `layout-large-land/` 若需要）增加 `detail_controls_bisub`，样式与 bypipe-3 一致；`VideoDetailFragment.java` 在绑定/销毁生命周期调用 controller；
  - [ ] 不引入 Kotlin 详情页文件；不恢复 `DetailPlayerViewHost`/`MiniPlayerSheetController`/`DetailTabsController`。
- [ ] **commit 0015/0018/0028**：`BisubManager`/`BisubPrefs` 正常合并；provider 弹窗、cached 菜单条目/置顶、每缓存译文一条菜单项等逻辑，在重放到 0015/0018/0028 时直接移植到 `BisubDetailController.java`、`Player.java`、`PlayerTracksController.kt`、`VideoPlaybackResolver`；保持 5.7.1 菜单与音频逻辑（0028 在 Task 3 范围内完成移植，不拖到 Task 4）。
- [ ] **commit 0019（去服务/更新/首启）**：
  - [ ] 保留本地行为：移除内置 SoundCloud/media.ccc/PeerTube/Bandcamp 残留 UI/更新路径、去首启公告/捐赠/上游更新弹窗、经典弹幕默认；
  - [ ] **插件策略**：内置服务仅 YT/B站/Nico（5.7.1 已如此）；**插件提供的旧服务/账号/设置仍可安装、路由和替换**（`PluginManager`/`MissingPluginHelper` 等不得被禁用）；`RouterActivity`/`ErrorPanelHelper` 合并时保留插件路由；验证插件账号/旧服务替换场景；
  - [ ] 上游 `ErrorPanelHelper`/`RouterActivity`/`MainActivity` 异常重构适配，保留本地调试/错误 UI 行为。
- [ ] **字符串/资源并集**：`values*/strings.xml`、`settings_keys.xml`、`xml/*settings*.xml` 保留上游新 key 与本地 key；同名本地优先；清理重复/失效 key。
- [ ] 每 5–10 个提交检查 `git status` 无残留冲突/未跟踪垃圾；空提交用 `git rebase --skip` 并记录原因。
- [ ] 记录每个冲突提交的解决摘要（文件/决策）到执行记录。

**验证：** 到 0033 无未解决冲突；`git diff --check` 干净；`grep` 确认 `DetailActions.kt` 等 Kotlin 详情文件未被重新引入；`VideoPlaybackResolver` 仍含 5.7.1 `selectVideo`/`selectAudio`/`AudioStreamSelector` 调用。

### 任务 4：Client 补丁 rebase 后半（0034–0074，详情页其余移植）

**交付物：** 0034–0074 全部重放；0058/0072 删除；0018/0028/0065/0068/0069 详情页行为完整；B 站 SponsorBlock 门控、更新/查词/备份等保持。

- [ ] 继续 rebase；按需在 `BisubDetailController.java`/`VideoDetailFragment.java`/`Player.java`/`PlayerTracksController.kt` 完成 `0065`（标题/简介/评论翻译入口）、`0068`（翻译 UI 状态/渲染）、`0069`（checked exception 语义）；`0028` 已在 Task 3 移植，此处只做后续补丁对它的适配。
- [ ] `0058`：`git rebase --skip`（目标文件不存在）；记录其掉帧优化意图被放弃，依赖上游播放器修复。
- [ ] `0072`：`git rebase --skip`；最终确认 `AndroidManifest.xml` 的 `MainActivity` **没有** `android:configChanges`、`MainActivity.java` 无 `onConfigurationChanged` override（横屏全屏修复的真正条件）。上游 `3bcf7302`/`fc09344d` 仍保留。
- [ ] **B 站 SponsorBlock 客户端门控（位置关键）**：`shouldShowSponsorBlock()` 保持**只查 capability**，供 `initTabs()` 在 `handleResult` 之前添加占位 tab（此处 `currentInfo` 为 null，不能解引用）；门控放到 `updateTabs(info)` 现有 `isLiveStream` 分支：
  - [ ] `final boolean hideSponsorBlock = info.getStreamType() == StreamType.LIVE_STREAM || (info.getServiceId() == ServiceList.BiliBili.serviceId && !utils.isFirstP(info.getId()));`
  - [ ] `hideSponsorBlock` 为真时执行现有 remove 逻辑；否则创建/更新 `SponsorBlockFragment(info)`；`info.getId()` 为 `BV...?p=N`，`isFirstP` 在 5.7.1 extractor 仍存在；
  - [ ] 可改为 `shouldShowSponsorBlock(StreamInfo)` 重载但仅在 `updateTabs` 调用；禁止在无参 `shouldShowSponsorBlock()` 中读 `currentInfo`/`info`；
  - [ ] 验证首 P B 站普通视频 tab 出现且无 NPE、直播/非首 P 不出现（与 bypipe-3 行为一致）。
- [ ] **0065 评论/简介**：接到 5.7.1 的 `DescriptionFragment.java`、`CommentsMiniInfoItemHolder.java` 与旧 Java 详情标题区；保留上游评论排序/长父评论/回复/翻译后布局行为；若上游评论 UI 结构变化，以本地翻译入口适配、不以破坏上游评论功能为代价。
- [ ] **0064 auto 原音轨**：`BisubManager` 优先用 extractor flags（`isOriginalAudio`/`isAutoDubbed`），回退到 5.7.1 上游 `audioTrackName` 含 `original/default` 的判定；显式源语言行为不变；与上游 `6beb168c` 原音轨优先共存。
- [ ] **0069/异常重构**：`BisubTextTranslator`/`SubtitleTranslator`/`ErrorPanelHelper`/`RouterActivity` 捕获 5.7.1 新异常层级；保留 checked-exception 修复语义；不得 catch 过宽吞错。
- [ ] `ErrorPanelHelper.kt`/`MainActivity.java`/`RouterActivity.java` 冲突以"保留本地功能 + 上游新错误处理"合并；验证 debug log/错误面板文案。
- [ ] 结束 rebase：`git log --oneline 994c63dd..HEAD` 数量 = 实际保留数（预期 72 = 74 − 0058 − 0072，空提交/额外过时项按实际）；`git format-patch --start-number=1 994c63dd..HEAD` 生成新 `patches/`（先清空旧文件，避免 0072/0058 残留）。

**验证：** 生成补丁数量与 `git log` 一致；重新在干净 `994c63dd` 上 `git am` 全部新补丁通过；grep 无 `DetailActions.kt`/`DetailTabsController.kt` 引用；`MainActivity` 无 configChanges；`shouldShowSponsorBlock()` 仅 capability、`updateTabs(info)` 有直播/首 P 排除；`VideoPlaybackResolver` 5.7.1 逻辑仍在。

### 任务 5：功能保留与上游集成审查

**交付物：** 独立 review + 验收矩阵/清单走查；必要时补充测试；文档更新；阻断问题修复。

- [ ] 启动独立 code review（新 subagent 或 `requesting-code-review`）：核对附录 A 上游功能、附录 B 本地功能与场景；输出 BLOCKER/MAJOR/MINOR；重点查 `VideoPlaybackResolver`、详情页移植、评论翻译 vs 评论排序、B 站 SponsorBlock、更新/插件、设置并集。
- [ ] 修复所有 blocker/major；对删除项（0058/0072/旧 extractor 0001/0002）给出代码/证据；确认没有静默丢失。
- [ ] 可测试纯逻辑补测试（若适用）：auto 源选择辅助、更新版本解析、xtags/JSON 已有测试；客户端单测 `org.schabi.newpipe.bisub.*` 保持；extractor 测试任务被上游禁用，不强行改。
- [ ] 更新 `README.md`、`docs/ARCHITECTURE.md`：补丁数（实际）、上游 pin、v5.7.1、详情页移植说明、B 站 SponsorBlock 恢复说明、已知未真机验证。
- [ ] 运行静态验证命令（无本地 Gradle）：`git diff --check`、资源 key 重复检查、`grep` 功能清单、`git am` 复验、补丁计数一致。

**验证：** review 无未解决 blocker；附录 A/B 每项有代码/CI/用户验收归属；文档与实际一致；工作树干净。

### 任务 6：CI / 本地构建 / 版本与发布配置

**交付物：** CI 与 `build.sh` 使用 GitHub 源并正确探测 v5.7.1；版本/标签/更新链就绪；探测失败安全。

- [ ] `.github/workflows/build.yml`：
  - [ ] `CLIENT_URL=https://github.com/InfinityLoop1308/PipePipeClient.git`；extractor clone URL 改 `https://github.com/InfinityLoop1308/PipePipeExtractor.git`；移除 Codeberg client URL/旧注释；
  - [ ] `Probe upstream heads` 改为官方 release tag：
    - [ ] `META_URL=https://github.com/InfinityLoop1308/PipePipe.git`；`git ls-remote --tags --refs "$META_URL" 'v*'` 取稳定 tag（正则 `^v[0-9]+\.[0-9]+\.[0-9]+$`，排除 beta/RC），`sort -V | tail -1`；
    - [ ] `rm -rf "$RUNNER_TEMP/pipepipe-meta"` 后 `git clone --depth 1 --branch "$TAG" "$META_URL" "$RUNNER_TEMP/pipepipe-meta"`；`git ls-tree HEAD -- PipePipeClient PipePipeExtractor` 取两个 SHA；
    - [ ] 固定 fallback：`PIN_CLIENT=994c63ddd3596e713557ba0db6caec796c705f24`、`PIN_EXTRACTOR=3f0e7424adbfa2656668c7055dcbfe7aa81f1b27`；**任何探测失败都必须输出 pin 作为 `client_sha`/`extractor_sha`**（不能留空导致回退旧 state）；所有网络/解析步骤容错（`|| true` + 校验）；
    - [ ] `changed` 对比 state：pin 与 state 不同或 patch_hash 不同 → changed=true；同则 false（沿用现有"坏补丁栈不每 2 小时重试"语义，不因上次失败强制重建）；保留 `valid_sha` 与跳过逻辑；
    - [ ] 更新 `check-upstream` 输出/注释/步骤名；`Resolve upstream refs` 仍允许 dispatch inputs 覆盖，便于固定验证；
  - [ ] 签名校验门禁：`Prepare release signing` 增加 `id: signing` + 输出 `configured=true/false`；`Verify release APK signature` 条件改为 `publish_release == 'true' || steps.signing.outputs.configured == 'true'`（fork PR 无密钥仍跳过；publish 无密钥仍硬失败）；验证 push 仓库运行会执行签名校验；
  - [ ] 版本：不硬编码 `BASE_VC`；确认 `UPSTREAM_VERSION=5.7.1`、`MAX_TAG=3` → `BUILD_NUM=4`、`BASE_VC=100004`、`VERSION_NAME=5.7.1-ByPipe4`；`bypipe-4` tag 未占用；检查 `MAX_TAG` 若为 4 则实际版本为 ByPipe5（见发布竞争处理）；
  - [ ] `PATCH_HASH` 仍覆盖新补丁与 workflow；`record-state` 条件不变；push validation 不写 state/不发 release。
- [ ] `build.sh`：URL 改 GitHub；fallback SHA 改 `994c63ddd...`/`3f0e7424...`；注释说明与当前补丁栈匹配；保留 `.upstream-state` 优先/env override；记录本地构建需要 JDK25+Android SDK（本机不可用）。
- [ ] 上游漂移防护：push 分支前执行 `git ls-remote --tags --refs https://github.com/InfinityLoop1308/PipePipe.git 'v*'` 确认最新稳定 tag 仍为 `v5.7.1`；若出现更新 tag，暂停并决定 rebase 或使用 dispatch inputs 固定到 v5.7.1 做验证（不静默用新 tag）。
- [ ] 文档：更新 README/ARCHITECTURE 中的源 URL、补丁数、版本、同步说明；`.upstream-state` 不手改。
- [ ] 静态验证：本地 dry-run 探测命令得到 `994c63dd`/`3f0e7424`；`grep` 无残留 Codeberg client URL；`bash -n build.sh`；`python3` 解析 YAML 或 `actionlint`（若可用）。

**验证：** 探测 dry-run 输出正确 pin；失败路径模拟（无效 META_URL/克隆失败）输出固定 pin 且 changed 正确；YAML 语法通过；`build.sh` fallback 正确；版本数学正确（bypipe-4/10000404）。

### 任务 7：分支 CI 验证、合并与 bypipe-4 发布

**交付物：** 分支 CI 全绿 → 合并 main → bypipe-4 release → APK 本地校验通过；或按发布竞争实际版本记录。

- [ ] 提交新补丁、workflow、`build.sh`、文档到 `sync/upstream-5.7.1`；推送到 origin 触发 push validation（`publish_release=false`）：`check-upstream` 解析最新稳定 tag（应为 v5.7.1）、`assembleRelease` 成功、bisub 单测通过、签名校验（密钥可用时）、artifact 上传。
- [ ] 若失败：按日志修复并重推，直到分支 CI 绿；记录每轮错误/修复。CI 是唯一编译门禁。
- [ ] 下载 validation artifact（若存在）做静态 APK 校验：`~/Android/Sdk/build-tools/36.1.0/apksigner`（或现有工具）验签、`aapt` 验包名/版本/versionCode、dex strings 验 `BisubCacheFragment`/`SubtitleTranslator`/`BisubManager`/`BisubDetailController`、manifest 验 MainActivity 无 `configChanges`。
- [ ] **发布前确认**：检查 `git ls-remote --tags origin 'refs/tags/bypipe-*'` 与 `gh release view bypipe-4`：
  - [ ] 若 `bypipe-4` 尚未存在：将 `sync/upstream-5.7.1` 合并到 `main`（保留历史，不 force push），推送 main；**立即**检查 schedule 是否已触发/排队/正在发布（`gh run list --status queued` 与 `in_progress`；排队中的 schedule 也要等或取消，避免 dispatch 后出现 ByPipe5）；避免在 `:17 */2` 临近时刻 merge；若 schedule 抢先生成 `bypipe-4`，等待/校验其产物，不再重复 dispatch；否则 dispatch `publish_release=true`（必要时取消重复 validation，让 release 先跑）；
  - [ ] 若 `bypipe-4` 已存在：校验其状态/产物；若失败或产物错误，修复后发布下一个可用 tag，不用 force 移动 tag；
  - [ ] 若用户未授权发布或要求先真机验证：止于分支 CI/产物与 APK 校验，等待确认；不合并/不发布。
- [ ] 等待 publish run 成功（含 `record-state`）；`git pull --ff-only origin main`；确认 `.upstream-state` = `client=994c63dd...` `extractor=3f0e7424...` `status=success`。
- [ ] APK 校验（按实际发布版本）：`apksigner verify --print-certs` 证书 SHA-256 一致；`aapt dump badging`：`com.bypipe.app`、`5.7.1-ByPipe4`、`versionCode 10000404`（若 ByPipe5 则相应）；dex 关键类；manifest MainActivity 无 configChanges；4 个 ABI 资产。
- [ ] 发布说明：上游 5.7.1 变更摘要（评论排序/Stable Volume/下载元数据/插件/播放器修复/详情页回退等）+ 保留 ByPipe 功能 + B 站 SponsorBlock 恢复 + 已知限制（无真机验证）；更新 README/ARCHITECTURE 补丁数与版本。
- [ ] 清理 `/root/Projects/.cache/sync-571`（或保留按需），清理临时 APK/工具；记录最终状态与验证证据到执行记录。

**验证：** 分支 CI 成功；publish run 成功；release 资产 4 个；APK 校验输出；`.upstream-state` 更新；`git status` 干净；无未解决 review blocker。

---

## 风险、限制与回滚

- **主要风险**：详情页架构回退导致 9 个补丁需移植到 Java 详情页；`VideoPlaybackResolver`/异常层级重构需保留上游新逻辑；B 站 SponsorBlock 需同时改 extractor 能力/headers 与 client 门控；评论翻译与上游评论排序/长评论可能互相影响。
- **环境限制**：本机无 JDK25/Android SDK/设备/模拟器，**无法本地编译或真机验证**；编译/单测完全依赖 CI，运行态依赖用户真机 smoke。若 CI 编译失败需多轮修复（预留时间）。
- **停止条件**：若某本地功能无法在 5.7.1 等价实现（如播放器 overlay/评论 UI 深度冲突），停下来报告选项，不发布半成品；分支 CI 连续失败且无法定位时回退到 bypipe-3。
- **回滚**：`main` 在合并前不动；`bypipe-3` 与历史 tag 不改；同步失败可丢弃 `sync/upstream-5.7.1` 分支继续用 bypipe-3。若合并后发布失败：优先修 forward；若结构不可用，可在 main 上 revert 合并提交（不 force push）并保留 bypipe-3；已创建的 `bypipe-4` tag 不移动，必要时发布 `bypipe-5` 修复。
- **发布授权**：同步、分支 CI、APK 静态校验按用户"开始同步"指令执行；**合并 main 与创建 release 前确认用户已授权**（沿用前序发布授权；若未明确则停在分支验证并询问）。

## 附录 A：上游 5.7.1 提交 → 用户可见验收矩阵（48 提交分组）

| 上游提交组 | 用户可见验收 | 验证方式 |
|---|---|---|
| SponsorBlock 章节下载（#129） | 下载的 YouTube 视频含 SponsorBlock 章节 | 代码走查/下载测试 |
| Cast 设备名（#135）、音频切换回放（#133） | 投屏设备名正确；切换播放器不重复数秒 | 代码走查/播放测试 |
| 回退 detail refactor（#111）、全屏黑屏/缓冲（#9）、全屏控制（#28/#46） | 横屏全屏无半黑屏/裁切；全屏控制可滚动 | **MainActivity 无 configChanges** + 旋转全屏真机测试 |
| 评论排序/长父评论/回复（#6/#26） | 评论排序切换、长评论回复可见；翻译入口不破坏布局 | 代码走查 + 评论页测试 |
| 移除 Compose list UI（#7）、feed 性能/只抓频道/可见刷新/组选择（#18–#21/#30/#34） | feed 刷新更快、只抓频道、刷新时列表可见、分组/头像正确 | 代码走查 + feed 测试 |
| Stable Volume（#10）、DRC 变体、SABR 音质/恢复（#16/#24/#25/#38/#40） | 高级设置 Stable Volume；播放列表切集音质不降；后台恢复位置正确 | 代码走查 + 播放测试 |
| 下载内嵌元数据/封面（#14）、下载崩溃修复（#17/#35） | 下载文件带标题/上传者/封面；批量下载失败可恢复 | 代码走查 + 下载测试 |
| 插件系统、账号设置、旧服务替换（#22/#23/#37） | 插件安装/账号/select 设置可用；旧服务由插件提供 | 代码走查 + 插件测试 |
| 异常处理重构（#36）、DNS 重试（#8）、登录/PO token（#39/#40） | 错误面板显示正常；DNS 失败会重试；登录/播放可用 | 代码走查 + 错误场景 |
| 通知音后后台静音（#31）、直播速度（#27）、频道排序（#29）、竖图裁切（#34） | 对应场景无回归 | 代码走查/真机 |
| v5.7.1 hotfix（#47/#48）、翻译/字符串（#11/#33/#41） | 无崩溃、RSS 默认关闭、翻译 key 并集完整 | CI + 字符串检查 |

## 附录 B：本地功能与场景验收清单

**本地功能（逐项 grep/代码走查 + 真机 smoke）**：1) 双语按钮/provider 弹窗/手动翻译/进度/失败重试；2) 字幕菜单双语置顶 + 每缓存译文条目；3) 阅读器/样式编辑器/透明度/位置/预览；4) 断点续译/严格完成/旧缓存降级；5) auto 原音轨（DASH/SABR/HLS，原音 vs 自动配音）+ 显式源语言；6) 标题/简介/评论翻译 + LLM/免费回退；7) 经典弹幕默认、去首启/捐赠/上游更新、sleep-timer 反馈；8) 云备份/坚果云/S3/恢复/确认/大小；9) 生词本/学习中心/点词/Maimemo/未同步筛选/懒渲染；10) B 站内嵌 SRT、SponsorBlock 首 P/直播门控、提交/投票；11) 应用内更新（bypipe-4 解析）/APK 下载安装/HarmonyOS/ReCaptcha；12) 调试日志/错误面板/R8 keep/ByPipe 品牌图标启动页；13) 插件服务/账号/旧服务替换；14) 上游功能见附录 A。

**真机场景（环境无设备，由用户在安装后执行）**：
1. 覆盖安装 bypipe-3 → bypipe-4：版本/图标/品牌正确，旧缓存与数据保留；2. 英语视频 auto：选原音轨英文字幕，不再西语；3. 俄语视频续译/修复：不完整不标完成，补译后完成；4. 横屏全屏/旋转/退出/小窗恢复无半黑屏；5. 评论排序 + 评论翻译/长评论；6. Stable Volume/播放列表切集/后台恢复；7. 下载元数据/章节；8. 插件/旧服务；9. B 站 SponsorBlock 首 P 有、直播/非首 P 无；10. 备份/查词/学习/更新安装；11. 错误面板/DNS/下载恢复。

## 执行记录

- [x] 计划审查：reviewer A（技术/rebase/CI）— 初审 BLOCK → rev.4 PASS
- [x] 计划审查：reviewer B（功能保留/验收）— 初审 BLOCK → rev.3 PASS
- [x] 计划修订：rev.2 处理 B1/B2/M1–M6；rev.3 修正 SponsorBlock 门控位置；rev.4 持久化工作区/0028/发布竞争
- [x] 任务 1 完成：`/root/Projects/.cache/sync-571`，client 74 提交重建树与旧补丁栈一致（`4e2596c3`）
- [x] 任务 2 完成：extractor 4 补丁（旧 0001/0002 删除；旧 0003/0004→新 0001/0002；重写 SponsorBlock 0003；重做音频 flags 0004）
- [x] 任务 3 完成：commit 0004 起在重放中直接移植 Java 详情页（`BisubDetailController`）；0003 resolver 保留上游 `selectVideo/selectAudio`；0019 保留插件路由
- [x] 任务 4 完成：0058/0072 删除；0028/0065/0068/0069 移植；0075 补 B 站 SponsorBlock 首 P/直播门控与 `ErrorResolver` 反爬；最终 client 76 补丁（0058/0072 删除，0075–0078 为 5.7.1 适配/CI 修复）
- [x] 任务 5 完成：独立 review PASS；修复 0076 重复 `</resources>`、0077 resolver 作用域、build.sh 旧 state 回退、文档/URL/注释
- [x] 任务 6 完成：CI 切 GitHub 源 + release-tag→submodule pin 探测 + 固定 pin fallback；签名校验在密钥可用时执行；`build.sh` fallback/旧 state 检测；docs 更新
- [x] 任务 7 完成：分支 validation run 52477601058（0077）与 **52479228044（0078 + build.sh/docs）均绿**（编译、签名校验、bisub 单测、artifact 上传）；独立 code review PASS（MAJOR build.sh stale-state 已修）。
  - 已下载 validation artifact 并静态校验：`ByPipe_5.7.1-ByPipe4-arm64-v8a-release.apk`，包名 `com.bypipe.app`、`versionName=5.7.1-ByPipe4`、`versionCode=10000404`、签名 SHA-256 `8b53f9a0…9e05`、MainActivity 无 configChanges、dex 含 `BisubDetailController`/`SubtitleTranslator`/`BisubManager`/`BisubCacheFragment`/`CloudBackupManager`。
  - **已合并并发布 bypipe-4**：`sync/upstream-5.7.1` 合并到 `main`（merge commit `d7bd1d0`，tag `bypipe-4` 同提交）；publish run `52480316868` 成功（含 `record-state`）；`.upstream-state` 已更新为 `client=994c63dd…`、`extractor=3f0e7424…`、`status=success`、`patch_hash=d65d50cc…`。
  - Release APK 复核：`ByPipe_5.7.1-ByPipe4-arm64-v8a-release.apk`，包名 `com.bypipe.app`、`versionName=5.7.1-ByPipe4`、`versionCode=10000404`、签名 SHA-256 `8b53f9a0…9e05`、MainActivity 无 configChanges、dex 关键类齐全；4 个 ABI 资产已发布。
  - 未验证项：无真机/模拟器（环境限制），`bsb.prts.cc` 实际请求、APK 安装/更新链、字幕播放/横屏全屏等需用户真机 smoke；本地未运行 Gradle（JDK25/Android SDK 缺失），构建/单测门禁全部由 CI 完成。
