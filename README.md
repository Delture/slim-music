# SlimMusic

轻量音乐播放器：**本地音乐 + 网易云**（每日推荐 / 搜索 / 我的歌单）。  
[Tauri 2](https://tauri.app/) + Rust + Vue 3，支持 **macOS / Windows / Android**。


## 预览

浅色主题 · 网易云红强调色（实机界面）：

<p align="center">
  <img src="docs/screenshots/01-daily.png" alt="每日推荐" width="720" />
</p>

| 我的歌单 | 播放列表 |
|:---:|:---:|
| <img src="docs/screenshots/02-playlists.png" alt="我的歌单" width="360" /> | <img src="docs/screenshots/03-queue.png" alt="播放列表" width="360" /> |

<p align="center">
  <img src="docs/screenshots/04-now-playing.png" alt="播放页" width="720" />
</p>

四块浮动面板（侧栏 / 内容 / 列表 / 底栏）共用同一套背景与描边；播放页支持沉浸式封面背景。

## 功能

| 页面 | 说明 |
|---|---|
| 每日推荐 | 登录后同步当日推荐 |
| 搜索 | 同时搜索本机曲库（含拼音）和网易云，分区显示；网易云可加载更多 |
| 我的歌单 | 歌单列 + 曲目列两块浮动面板；支持歌单内搜索；右键可播放全部 / 取消收藏 / 删除 |
| 本地音乐 | 扫描自选文件夹（增删改自动更新）；按专辑 / 艺人 / 文件夹分组；标签、内嵌/文件夹封面与同名 `.lrc`（含译文）；拼音筛选 |
| 播放列表 | 本地播放列表（播放全部 / 重命名 / 删除）与「正在播放」队列（可调整顺序、从队列删除）；可与网易云曲目混排 |
| 播放页 | 点底栏封面进入：大封面 + 滚动歌词（含翻译）；桌面端沉浸标题栏 |
| 设置 | 扫码登录、主题（浅 / 深 / 跟随系统）、强调色（红 / 陶土橙）、音质、本地文件夹、缓存与关于 |

- **红心 / 取消喜欢**，歌单收藏与删除
- **本地 + 网易云混播**：每首歌带来源标记；双击行、点序号 ▶ / 封面，或右键「从这首开始播放」即可把当前列表设为队列
- **启动记忆**：音量、随机、循环与上次队列（保持暂停，不自动续播）
- **缓存**：歌单 / 歌词 / 音频磁盘缓存（LRU）；切歌预取下一首
- **关窗不停播**（桌面）：隐藏到托盘 / 菜单栏；右键可显示、播放控制、退出
- **Android**：后台播放、通知栏与锁屏控制、耳机按键、系统媒体库、手机布局；登录二维码可保存或跳转网易云

本地扫描支持常见有损 / 无损格式（mp3、flac、m4a、aac、wav、ogg、oga、opus、aiff、ape、wma、wv 等）。桌面端在添加文件夹后会监听增删改并增量更新曲库，仍可手动「重新扫描」。具体能否播放取决于标签解析与目标平台 WebView / 解码能力；当前平台无法解码的格式会在列表中隐藏并提示。

## 下载

到 [Releases](https://github.com/Delture/slim-music/releases) 下载最新安装包：

| 平台 | 文件 | 备注 |
|---|---|---|
| macOS（Apple Silicon） | `.dmg` | 未签名：首次请右键「打开」，或 `xattr -cr /Applications/SlimMusic.app` |
| Windows（x64） | `-setup.exe` | 若遇 SmartScreen：更多信息 → 仍要运行 |
| Android（arm64） | `.apk` | 允许「安装未知来源应用」 |

应用内可检查更新（设置 → 关于；启动时也会检查一次）。桌面端下载后安装并重启；Android 调起系统安装器。

## 开发

### 环境

**macOS**

```bash
xcode-select --install
curl https://sh.rustup.rs -sSf | sh   # Rust
brew install node                     # Node 20+
```

**Windows**

- [Visual Studio Build Tools](https://visualstudio.microsoft.com/visual-cpp-build-tools/)（勾选「使用 C++ 的桌面开发」）
- [Rust](https://rustup.rs/)（msvc）+ Node 20+
- WebView2（Win10/11 一般已自带）

### 命令

```bash
npm install
npm run tauri dev     # 开发
npm run tauri build   # 打包：macOS .app/.dmg，Windows NSIS
```

Android（需 SDK/NDK，并先 `npx tauri android init`）：

```bash
npx tauri android build --apk
```

其他：`npm run typecheck`；`cd src-tauri && cargo check`；`cargo test -- --ignored`（联网冒烟：匿名搜索 + 二维码 key）。

数据目录 identifier：`dev.slimmusic.app` — `settings.json`、`cookie.txt`（登录态，请按私有文件保管）、`playback.json`、`local_playlists.json`、`cache/`。

界面设计与 v2 视觉规范见 [设计说明](design/README.md)；下一代 Flutter + Rust 架构迁移计划见 [docs/flutter-v2-plan.md](docs/flutter-v2-plan.md)。

### 结构概览

```
src/                 Vue 3 + TS（无路由 / 无状态库）
  App.vue            侧栏 + 页面注册
  lib/               invoke、播放器、会话、歌词等
  components/        列表、播放条、通用控件
  views/             各导航页与播放页
src-tauri/src/       Rust 命令、网易云、本地扫描、缓存、Android 桥接
```

- 本地曲：`convertFileSrc` → asset 协议 → `<audio>`
- 网易云曲：播放时按音质取直链；无版权 / VIP 不可播则跳过

## 路线图

> **架构演进说明**：当前 `main` 分支的 **v0.13.7（Tauri 2 + Vue 3）已冻结为过渡稳定版**。后续将在 `feat/flutter-v2` 分支重构为 **Flutter + Rust（`crates/slim-core` + `flutter_rust_bridge`）+ `media_kit`**，采用 MD3 × Liquid Glass 视觉优先卡片主页（去侧栏、去移动端底部 TabBar），并保持与现有 `dev.slimmusic.app` 数据目录完全兼容。详见 [Flutter v2 迁移计划](docs/flutter-v2-plan.md) 与 [界面设计规范](design/README.md)。

- [ ] **v2 架构迁移**：抽离 `crates/slim-core`，迁移至 Flutter + `media_kit` 与 MD3 × Liquid Glass 卡片式界面
- [ ] 列表循环空播上限
- [ ] 解灰（可参考 Yokaze unm；GPL-3.0）
- [ ] 浏览并收藏别人的歌单
- [x] 本地第二轮：文件夹监听、MediaStore 变更、同名 / 译文 `.lrc`、封面与标签
- [ ] 本地 m3u、与网易云匹配

## 字体与许可

界面字体：Windows / Linux 端异步按需加载 [Inter Variable](https://rsms.me/inter/) 与 [Noto Sans SC Variable](https://fonts.google.com/noto/specimen/Noto+Sans+SC)（SIL Open Font License 1.1，WOFF2 `unicode-range` 切片，来源 `@fontsource-variable/*`）；macOS 与 Android 端使用系统原生字体（Android 构建产物零字体字节）。图标来自 [Phosphor Icons](https://phosphoricons.com/)（MIT）。

代码：**MIT**。依赖 `ncm-api-rs` 0.1.0（WTFPL，SPlayer-Dev，移植自 NeteaseCloudMusicApiEnhanced）。
