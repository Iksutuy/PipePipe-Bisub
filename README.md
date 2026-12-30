# ByPipe — 双语字幕视频播放器

基于 [PipePipe](https://github.com/InfinityLoop1308/PipePipe)（NewPipe 分支）的 Android 客户端，叠加双语字幕翻译、点词查词、生词本、云备份等语言学习功能。

不 fork 上游、不长期维护整个项目——只维护 **86 个 client patch + 4 个 extractor patch**，通过 CI 自动应用到上游源码并构建 APK。

## 功能

### 双语字幕翻译
- 详情页「双语」按钮选择 translation profile 后触发，将字幕轨通过大模型或传统机器翻译引擎批量翻译，实时显示进度
- 译文完成后字幕菜单出现双语轨，自绘渲染「原文 + 译文」双层字幕（不依赖系统字幕设置）
- 应用内样式编辑器：字幕大小、颜色、背景模式、内边距、圆角、最大宽度、垂直位置，所见即所得预览
- 译文按视频 + 字幕轨 + 模型 + 目标语言缓存，二次观看零等待
- 多翻译 profile 随时切换，已缓存的翻译在字幕菜单直接选
- 翻译引擎：OpenAI / DeepSeek / Moonshot (Kimi) / 智谱 GLM / OpenRouter / 百度 / 小牛 / Google / Microsoft / DeepL / LibreTranslate / 自定义
- BiliBili 内嵌 SRT 字幕轨（需登录且视频有 CC/AI 字幕）走同一条翻译、缓存与播放器轨流程
- 源字幕语言留空（或填 `auto`）时优先匹配视频**原音轨**语言（识别 `original`/自动配音标记），避免英语视频误选西语配音轨；再回退手动字幕轨/第一条可用轨
- 大模型回复被输出长度截断时自动二分拆批重试；429/5xx 遵守 `Retry-After` 退避；上下文超限自动拆批
- 翻译完整性：缺失行自动小批修复；未全部翻译不会标记完成，可断点续译（保留部分缓存）；旧版遗留的不完整缓存会自动识别并重新补齐
- 同步上游 v5.7.1：保留评论排序、Stable Volume/DRC、下载内嵌元数据与 SponsorBlock 章节、插件系统、feed/播放器修复等；上游详情页回退 Kotlin→Java 后已重新移植 ByPipe 按钮/provider 弹窗/标题·简介·评论翻译/字幕菜单；B 站 SponsorBlock 镜像 `bsb.prts.cc` 与首 P/直播门控保留
- 更稳的提示词与 JSON 解析：禁止空译文/原样复制；兼容数组、`translation`/`text` 等常见变体与缺失编号
- 全文校对（可选，默认关）：翻译完成后用同一 LLM 再校对全文，仅支持 LLM profile；耗时/费用约增加 50%–100%，长视频可能需要数分钟，预算约 10–30 分钟（视字幕长度）；运行中手动校对可取消（丢弃已完成段，保留旧译文/旧 `.reviewed`），运行中的翻译/自动校对不可取消；30 行/3000 字窗口、并发 ≤3、超时 `max(120s, 行数×3s)`、容错解析 + 修复提示 + 截断/超时/解析失败二分 + 仅失败段重试 + 可降级失败 ≤15 行 fallback；失败/取消保留原译文与旧 `.reviewed`，全部窗口成功才原子提交；详情页「双语」菜单可手动触发，旧缓存无需重译即可手动校对
- 通知栏任务中心：翻译/校对进行中、排队中、完成/失败结果与进度条、摘要分组；Android 13+ 通知权限引导；前台服务保证切后台/锁屏继续；成功结果静音、失败结果保留可点；通知内可取消排队任务或运行中手动校对
- 跨视频任务：设置 → 双语字幕 →「字幕任务并发」（默认串行 1，可设并行 2/3；同视频与自动校对始终串行；排队 FIFO 并显示阻塞视频与位置）
- 失败原因与诊断：Toast 短原因+下一步，通知 BigText 详情，详情页菜单保留「上次失败」+ 查看调试日志，`bisub/logs/last-failure.txt` 记录窗号/尝试/HTTP/解析原因/响应片段（不记录 key/prompt）；翻译/校对均分类超时、限流、5xx、400 配置、截断、空响应、解析失败、`src` 不匹配、缓存 IO
- 按钮状态：`翻译/Translate`；`翻译 xx%/Trans. xx%`；`校对 xx%/Proof xx%`；`校对重试…/Retrying…`；`翻译排队…/校对排队…`（可点击取消确认）；完成态 `双语·未校/已校`、`译文·未校/已校`（英文 `Bilingual`/`Bilingual ✓`、`Trans.`/`Trans. ✓`）；菜单当前项改用 `•` 避免与 `✓` 冲突
- 字幕显示模式：详情页菜单或 设置 → 双语字幕 → 「字幕显示方式」切换「双语 / 只显示译文」，对所有双语字幕全局生效；只显示译文时单层全亮渲染、不可点词查词；对已显示轨在下次选轨或重进播放器时生效，不强制切轨、不写字幕语言偏好（仅保留翻译完成时自动选中现有双语轨的旧行为）
- 译注：LLM 可为争议/敏感术语、专业名词、生僻词、双关、文化典故添加简短译注（中文 `（译注：…）`，其他 `(TN: …)`；每行最多 1 条、CJK ≤ 24 字且总字符 ≤ 60；尽量首次出现、可见上下文已注不重复、不站队、不替代译文）；与译文同字号内联显示

### 标题 / 简介 / 评论翻译
- 详情页标题旁、简介区各有一键翻译按钮，使用当前激活的翻译 profile，再点一次切回原文
- 评论新增「翻译成中文 / 原文」按钮，长评论/长简介自动分段翻译并重试
- 翻译失败自动回退：LLM 不可用/限流/报错时回退微软/谷歌免费翻译，免费翻译失败也可回退 LLM；可在 设置 → 双语字幕 → 「标题/简介/评论翻译引擎」选择优先顺序
- 译文在内存 LRU 中缓存，切换原文/译文或滚动回来不重复请求

### SponsorBlock
- BiliBili 的 SponsorBlock 跳到社区镜像 `https://bsb.prts.cc/`（原 `bsbsb.top` 已不可用）；YouTube 仍使用官方 `sponsor.ajay.app`

### 点词查词
- 播放时点按字幕中的单词弹出词典释义（有道词典 / 微软免费翻译）
- 释义含音标（可点击播放发音）、考试标签、词形变化、网络释义
- 播放器内深色半透明磨砂弹窗，不遮挡视频
- 查词时静默暂停播放（不唤起控制层），关闭弹窗自动恢复

### 生词本 + 墨墨背单词同步
- 查词弹窗一键加入生词本；已收藏词的释义会本地缓存（离线可查）
- 生词本卡片页：单词 + 音标 + 释义预览 + 日期
- 批量多选删除 / 同步
- 一键同步到墨墨背单词云词本（`//` 前缀自动还原原形：looked → look）
- 未同步筛选 + 懒加载

### 学习中心
- 设置一级入口：双语阅读书架 + 生词本
- 阅读书架：收藏的双语字幕缓存，点击进入双语对照阅读页
- 三种阅读模式：双语对照 / 仅原文 / 仅译文
- 缓存自动清理（可配置阈值，阅读书架中的永不清）

### 云备份
- 支持 WebDAV（坚果云 / Nextcloud / 群晖 / AList 等）和 S3 系（AWS / R2 / B2 / MinIO / Storj 等）
- 自动定时备份 + 保留份数自动清理
- 备份内容：数据库 + 所有设置 + 翻译缓存 + 生词本 + 阅读书架 + 云配置
- 恢复后自动重连云备份

### 其他
- ByPipe 品牌化：应用名、包名 `com.bypipe.app`、关于页与更新检查（图标/启动屏沿用现有美术资源）
- Release 加固：修复 R8 裁剪 `BisubCacheFragment` 导致「已缓存字幕」闪退；修复横屏全屏只显示半屏（恢复旋转时重建 Activity）
- YouTube 评论时间戳转弹幕（普通视频也能有弹幕）
- Sleep timer Toast 反馈
- 调试日志系统（`adb logcat -s Bisub`）
- 仅保留 YouTube / BiliBili / NicoNico 三个服务
- 应用内更新跟随构建仓库（fork 构建检查 fork 的 Releases），版本号自动读取上游版本

## 下载安装

从 [Releases](../../releases) 页下载最新 APK，直接安装。包名为 `com.bypipe.app`，支持 arm64-v8a / armeabi-v7a / x86 / x86_64。

**从旧 BiPipe 迁移**：ByPipe 使用了新的包名和新的 release 签名，无法覆盖安装旧 BiPipe，也不会自动读取旧应用数据。请先在旧版「备份与恢复」导出备份，安装 ByPipe 后再恢复；旧版可以保留或卸载。

签名：Release APK 由 CI 使用仓库 Secrets 中的 release keystore 签名（`BYPIPE_KEYSTORE_BASE64` / `BYPIPE_KEYSTORE_PASSWORD` / `BYPIPE_KEY_ALIAS` / `BYPIPE_KEY_PASSWORD`），证书 SHA-256 为 `8B:53:F9:A0:3D:F6:E2:5A:81:4A:10:8C:B8:5F:23:0B:EE:36:35:61:97:34:05:2A:22:78:65:36:66:44:9E:05`；发布前 CI 会用 `apksigner` 校验证书。版本号形如 `5.7.1-ByPipeN`（本次发布 `5.7.1-ByPipe6`，历史发布为 `bypipe-1..5`）；versionCode 使用 `100000 + 构建号` 作为基数（APK versionCode = `100 × base + ABI offset`），Release tag 为 `bypipe-<构建号>`。本地 `./build.sh` 构建的是 debug 变体（包名 `com.bypipe.app.debug`，用仓库根的 `debug.keystore` 签名），用于开发验证；正式发布只通过 CI。

### Release 页的绿色 Verified 与签名

Releases 页资产旁/标题处的绿色 ✅ **Verified** 是 GitHub 的 commit/tag 签名验证，悬停文字为 "This commit was created on GitHub.com and signed with GitHub's verified signature."；它验证的是 release 指向的 commit/tag，**不是 APK 签名**，也不代表 GitHub 构建或云签名了应用。

- **当前状态**：`[bypipe-6](https://github.com/Iksutuy/PipePipe-Bisub/releases/tag/bypipe-6)`（2026-12-30，含校对可靠性修复/通知栏任务中心/跨视频并发/按钮已校态）指向通过 PR #7 web-flow 合并的 merge commit `d4b503e`，带绿色 ✅（`verification.verified=true`）；`bypipe-5` 为通过 PR #4 合并的历史版本，更早的 `bypipe-4` 为本地 merge 未签名。APK 本身由上面的 release keystore 签名，CI 用 `apksigner` 校验。
- **后续发版流程（让 release 拥有 GitHub 绿色 ✅）**：
  1. 功能/同步分支推到 GitHub，开 PR；
  2. 在 GitHub 网页或 `gh pr merge <n> --merge` 选择 **Create a merge commit** 合并；GitHub 会用 web-flow 密钥签名该 merge commit；
  3. 在合并后的 `main` 上 dispatch `publish_release=true`；workflow 创建的 release tag 指向该 merge commit，Release 页会显示绿色 Verified；
  4. 不要本地 merge 后直接 push（commit 无签名，不会显示 Verified）。`record-state` 会在发布后直接推一个 state commit，但 tag 已落在 merge commit 上；下一次发版前先通过 PR 合入新改动即可。
- **不是 GitHub 云签名**：APK 的签名密钥仍是你自己的 keystore，放在 GitHub Secrets（可放 organization secrets 给多个项目共用）；GitHub 不托管 APK 签名私钥，也不提供 Android 应用云签名服务。GitHub 提供的云端签名/验签能力是：PR/网页/API 创建 commit 的 web-flow 签名、Sigstore keyless 的 artifact attestations（`actions/attest-build-provenance`），以及 immutable releases 的 release attestations。commit 级 GPG/SSH 私钥仍需自己保管（可放 org secrets 让所有项目共用）。

## 配置

### 翻译引擎
设置 → 双语字幕 → Translation profile：
- 选择 Provider（如 DeepSeek），填入 API base URL、API key、Model
- 可创建多个 profile 随时切换
- 免费引擎（Google / Microsoft）零配置即可使用

### 点词查词
设置 → 双语字幕 → 点词查词：
- 词典提供商：有道词典（默认）/ 微软翻译
- 查词时暂停视频：默认开

### 云备份
设置 → 备份与恢复 → 云备份：
- 选择后端（WebDAV / S3），填入服务器地址和凭证
- 设置自动备份频率和保留份数

### 墨墨背单词同步
生词本页顶部「墨墨背单词开放 API」按钮：
- 获取 token：墨墨 App → 我的 → 更多设置 → 实验功能 → 开放 API
- 同步后生词本中的词自动加 `//` 前缀，墨墨会还原原形

## 架构

```
patches/              86 个 client patch（0001-0086）
patches-extractor/    4 个 extractor patch（0001-0004）
debug.keystore        固定 debug 签名（本地 debug 构建使用）
.github/workflows/    CI 构建工作流
.upstream-state       上游 SHA 记录
build.sh              本地构建脚本
docs/                 架构、补丁地图、审计报告与功能提案
```

CI 流程（`.github/workflows/build.yml`）：

- 每 2 小时探测 GitHub 官方 meta 仓库 `InfinityLoop1308/PipePipe` 的最新稳定 release tag（如 `v5.7.1`），并读取该 tag 固定的 `PipePipeClient`/`PipePipeExtractor` submodule SHA；探测失败时回退到固定的 v5.7.1 pin（`994c63dd`/`3f0e7424`）。同时比对 `patches/**`、`patches-extractor/**`、工作流和 `debug.keystore` 的指纹；任一变化才构建并自动发布 Release。成功后写入 `.upstream-state` 并关闭全部 `patch-broken` issue。
- 推送修改上述路径的任意分支或 PR 会触发**仅验证构建**：不发布 Release、不写 `.upstream-state`、不改 issue，便于在 fork 上验证补丁修复。
- 手动 `workflow_dispatch` 默认 `publish_release=false`（仅验证构建）；`client_ref`/`extractor_ref` 留空表示使用探测到的最新稳定 release pin；需要发布时勾选 `publish_release=true`。验证构建在签名密钥可用时也会执行 APK 签名校验。
- 版本号：`<上游真实版本>-ByPipe<构建号>`（如 `5.7.1-ByPipe6`）；`baseVersionCode = 100000 + 构建号`，APK versionCode = `100 × base + ABI offset`，保证新构建高于历史 `1110+run` 版本且低于 Android 2.1B 上限。Release tag 为 `bypipe-<构建号>`；构建号从已发布的 `bypipe-*` tag 推算（首个为 1），应用内更新检查器同时兼容旧的 `bisub-*` 格式。
- 失败时记录 `status=failed` + 补丁指纹，不会每 2 小时重复构建/刷 issue；同一个 `patch-broken` issue 只追加最新失败评论。修好补丁推送后，push/PR 触发验证构建，下一次定时运行（或 `publish_release=true` 手动触发）会重新发布并关闭 issue。

上游基线：PipePipe v5.7.1（client `994c63dd` + extractor `3f0e7424`；官方 GitHub release v5.7.1 的 submodule pin）；补丁栈与上游升级流程见 [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)。

## 本地构建

```bash
./build.sh                           # 使用 .upstream-state 记录的 refs
./build.sh dev main                  # 显式跟随上游 dev/main
./build.sh dev main --keep-source    # 保留源码目录以便调试
```

`build.sh` 会同时应用 client 与 extractor 补丁，并从 `origin` 推导应用内更新检查的仓库；可用 `BISUB_UPDATE_REPO=owner/repo` 覆盖。本地构建默认 `assembleDebug`，不读取 release keystore；正式 Release 由 GitHub Actions 构建并签名。

要求：git、JDK 25、Android SDK

## 致谢

- [PipePipe](https://github.com/InfinityLoop1308/PipePipe) — NewPipe 分支，反检测优化
- [NewPipe](https://github.com/TeamNewPipe/NewPipe) — 原始项目

## 许可证

[GPL-3.0](LICENSE) — 继承自 PipePipe / NewPipe
