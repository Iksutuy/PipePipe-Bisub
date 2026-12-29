# BiPipe — 双语字幕视频播放器

基于 [PipePipe](https://github.com/InfinityLoop1308/PipePipe)（NewPipe 分支）的 Android 客户端，叠加双语字幕翻译、点词查词、生词本、云备份等语言学习功能。

不 fork 上游、不长期维护整个项目——只维护 **63 个 client patch + 4 个 extractor patch**，通过 CI 自动应用到上游源码并构建 APK。

## 功能

### 双语字幕翻译
- 详情页「双语」按钮选择 translation profile 后触发，将字幕轨通过大模型或传统机器翻译引擎批量翻译，实时显示进度
- 译文完成后字幕菜单出现双语轨，自绘渲染「原文 + 译文」双层字幕（不依赖系统字幕设置）
- 应用内样式编辑器：字幕大小、颜色、背景模式、内边距、圆角、最大宽度、垂直位置，所见即所得预览
- 译文按视频 + 字幕轨 + 模型 + 目标语言缓存，二次观看零等待
- 多翻译 profile 随时切换，已缓存的翻译在字幕菜单直接选
- 翻译引擎：OpenAI / DeepSeek / Moonshot (Kimi) / 智谱 GLM / OpenRouter / 百度 / 小牛 / Google / Microsoft / DeepL / LibreTranslate / 自定义
- BiliBili 内嵌 SRT 字幕轨（需登录且视频有 CC/AI 字幕）走同一条翻译、缓存与播放器轨流程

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
- BiPipe 品牌化：自定义图标 + 启动屏 + 关于页
- YouTube 评论时间戳转弹幕（普通视频也能有弹幕）
- Sleep timer Toast 反馈
- 调试日志系统（`adb logcat -s Bisub`）
- 仅保留 YouTube / BiliBili / NicoNico 三个服务
- 应用内更新跟随构建仓库（fork 构建检查 fork 的 Releases），版本号自动读取上游版本

## 下载安装

从 [Releases](../../releases) 页下载最新 APK，直接安装。

支持架构：arm64-v8a / armeabi-v7a / x86 / x86_64

签名：CI 与本地构建共用仓库根的 `debug.keystore`（固定签名，自 bisub-112 起生效），因此相邻版本可以直接覆盖安装、应用内更新也能真正生效。新版本号形如 `5.6.2-bisubN`，versionCode 使用 `100000 + 构建号` 作为基数，高于旧版 `1110 + run` 的产物，可以直接覆盖安装。早期版本（bisub-108 及更早）每次构建的签名都不同，从它们升级需要先**卸载旧版**（会清空应用数据，请先用「备份与恢复」导出，装好后再恢复）。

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
patches/              63 个 client patch（0001-0063）
patches-extractor/    4 个 extractor patch（0001-0004）
debug.keystore        固定 debug 签名（CI 与本地构建共用，保证可覆盖安装）
.github/workflows/    CI 构建工作流
.upstream-state       上游 SHA 记录
build.sh              本地构建脚本
docs/                 架构、补丁地图、审计报告与功能提案
```

CI 流程（`.github/workflows/build.yml`）：

- 每 2 小时探测上游 `dev`/`main`，以及 `patches/**`、`patches-extractor/**`、工作流和 `debug.keystore` 的指纹；任一变化才构建并自动发布 Release。成功后写入 `.upstream-state` 并关闭全部 `patch-broken` issue。
- 推送修改上述路径的任意分支或 PR 会触发**仅验证构建**：不发布 Release、不写 `.upstream-state`、不改 issue，便于在 fork 上验证补丁修复。
- 手动 `workflow_dispatch` 默认 `publish_release=false`（仅验证构建）；`client_ref`/`extractor_ref` 留空表示使用当前上游 `dev`/`main` 头；需要发布时勾选 `publish_release=true`。
- 版本号：`<上游真实版本>-bisub<构建号>`（如 `5.6.2-bisub265`）；`baseVersionCode = 100000 + 构建号`，APK versionCode = `100 × base + ABI offset`，保证 fork 新构建也高于历史 `1110+run` 版本且低于 Android 2.1B 上限。Release tag 仍为 `bisub-<构建号>`（应用内更新检查器依赖该格式）。
- 失败时记录 `status=failed` + 补丁指纹，不会每 2 小时重复构建/刷 issue；同一个 `patch-broken` issue 只追加最新失败评论。修好补丁推送后，push/PR 触发验证构建，下一次定时运行（或 `publish_release=true` 手动触发）会重新发布并关闭 issue。

上游基线：PipePipe v5.6.2（client dev `889b111eb` + extractor v5.6.2 `60fbf00e`）；补丁栈与上游升级流程见 [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)。

## 本地构建

```bash
./build.sh                           # 使用 .upstream-state 记录的 refs
./build.sh dev main                  # 显式跟随上游 dev/main
./build.sh dev main --keep-source    # 保留源码目录以便调试
```

`build.sh` 会同时应用 client 与 extractor 补丁，并从 `origin` 推导应用内更新检查的仓库；可用 `BISUB_UPDATE_REPO=owner/repo` 覆盖。

要求：git、JDK 25、Android SDK

## 致谢

- [PipePipe](https://github.com/InfinityLoop1308/PipePipe) — NewPipe 分支，反检测优化
- [NewPipe](https://github.com/TeamNewPipe/NewPipe) — 原始项目

## 许可证

[GPL-3.0](LICENSE) — 继承自 PipePipe / NewPipe
