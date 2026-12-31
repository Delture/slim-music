# SlimMusic v2（Flutter + Rust）架构迁移计划

本文档记录 SlimMusic 从冻结版 **v0.13.7（Tauri 2 + Vue 3）** 迁移到 **Flutter + Rust + `media_kit`** 的技术决策、目录架构、数据兼容契约与分阶段实施路线。

## 1. 迁移目标与技术选型

- **目标平台**：macOS（Apple Silicon）、Windows（x64）、Android（arm64）三端主力使用。
- **技术栈**：
  - **UI 与渲染**：Flutter（3.50+ stable），采用 MD3 × Liquid Glass 融合视觉与视觉优先卡片主页（详见 [design/README.md](../design/README.md)）；
  - **业务核心**：抽离现有 [src-tauri/src/](../src-tauri/src/) 中的纯 Rust 核心为 `crates/slim-core/`，通过 `flutter_rust_bridge` v2 供 Flutter 调用；
  - **音频解码与播放**：统一采用 **`media_kit`**，解决原 WebView `<audio>` 各端解码能力不一致的问题，换取三端一致的格式支持与播放体验；
  - **系统媒体集成**：Android 端使用自研轻量前台服务 `SlimMediaService`（`MediaSessionCompat` + 通知栏/锁屏/耳机线控 + 音频焦点与拔耳机暂停，音频播放仍由 `media_kit` 独占）配合 `SlimAndroidBridge` 迁移现有 `SlimNativePlugin.kt` 的 MediaStore 扫描、封面缓存、`.lrc` 读取与 APK 更新逻辑；桌面端配合系统托盘、无边框/透明标题栏、单实例与系统媒体控制，更新检查复用现有 GitHub `latest.json` 机制。
- **Liquid Glass 三端策略**：
  - macOS（Metal）与 Android（Vulkan/GLES）基于 Impeller 启用自定义 GLSL Fragment Shader（中心清透 + 边缘折射 + 高光边）；
  - Windows 运行时探测 `ui.ImageFilter.isShaderFilterSupported`，不可用时自动降级为清透低模糊 + 高光描边，确保低占用与稳定运行。

## 2. 仓库组织与存量数据兼容

- **分支策略**：
  - `main` 上的 Tauri v0.13.7 版本冻结，不再新增功能；
  - 在 `feat/flutter-v2` 分支推进新架构，待三端核心功能闭环验收后再评估合入与清理旧前端。
- **目标目录结构**：

```text
crates/
  slim-core/         # 纯 Rust 核心（ncm、local、local_playlists、cache、artists、settings、model、folder_watch）
flutter_app/         # Flutter 三端 UI、状态层、Liquid Glass Shader、media_kit 与平台桥接
src/                 # 冻结的旧 Vue 前端（验收完成后移除）
src-tauri/           # 冻结的旧 Tauri 壳（验收完成后移除）
```

- **存量数据零损耗兼容契约**：
  - 保持应用标识 **`dev.slimmusic.app`** 不变；
  - 对齐原 Tauri 2 `app_data_dir` / `app_cache_dir` 路径：
    - macOS：`~/Library/Application Support/dev.slimmusic.app`（数据与缓存同目录）；
    - Windows：`%APPDATA%\dev.slimmusic.app`（数据与缓存同目录）；
    - Linux：`~/.local/share/dev.slimmusic.app`（遵循绝对路径 `XDG_DATA_HOME`，数据与缓存同目录）；
    - Android：沿用 Tauri 2 `PathPlugin` 实际路径——数据根目录为 `activity.dataDir`（如 `/data/user/0/dev.slimmusic.app`，**不是** `filesDir`），缓存基准目录为 `activity.cacheDir`（其下 `cache/` 与 `local_covers/`）；
  - 完整兼容现有 `settings.json`、`cookie.txt`、`playback.json`、`local_playlists.json` 与 `cache/` 目录结构及原子写入语义。

## 3. 现有 Rust 耦合核实

根据源码核查，[src-tauri/src/](../src-tauri/src/) 中 8 个核心业务模块（`ncm.rs`、`local.rs`、`local_playlists.rs`、`cache.rs`、`artists.rs`、`settings.rs`、`model.rs`、`prop_tests.rs`）均**无 `tauri::` 依赖**，仅以下 3 处与 Tauri 耦合：
1. `lib.rs`：Tauri 命令封装与桌面托盘入口（迁出后由 FRB API 与 Flutter 桌面插件替代）；
2. `mobile.rs`：Tauri Android 插件桥接（迁出后由 Flutter MethodChannel / `audio_service` 替代）；
3. `folder_watch.rs`：1 处 `tauri::AppHandle` 事件派发（改为通用回调闭包即可完全脱离 Tauri）。

## 4. 分阶段实施路线与分工

| 阶段 | 范围与交付物 | 验收标准 | 职责分工 |
|---|---|---|---|
| **Stage 1：Rust 核心抽离** | 新建 `feat/flutter-v2` 分支；抽离 `crates/slim-core`；改造 `folder_watch` 为回调；补齐各平台 `app_data_dir` 对齐与旧 JSON 反序列化兼容测试 | `cargo check`、`cargo test`（含 `proptest`）与路径兼容用例全部通过；冻结的 `src-tauri/` 不受破坏 | 非视觉工程：甲乙丙流程 |
| **Stage 2：Flutter 骨架与播放闭环** | 初始化 `flutter_app/`，接入 `flutter_rust_bridge` 与 `media_kit`；实现播放器状态机（播放/暂停/切歌/队列/乱序/循环/预取/会话持久化） | `flutter analyze`、`flutter test` 通过；播放队列与会话状态机不变量回归通过 | 非视觉工程：甲乙丙流程 |
| **Stage 3：MD3 × Liquid Glass 全界面** | 实现 MD3 主题系统、`LiquidGlassSurface` GLSL Shader（含降级探测）、视觉优先卡片主页、二级歌单/本地/搜索/设置页、桌面选项二悬浮播放栏、移动端悬浮播放条与全屏播放页 | 明暗主题、强调色切换、窄/宽窗布局与空态边界完整验收；视觉与交互符合 `design/README.md` | **主控全权负责设计与实现** |
| **Stage 4：三端原生集成与 CI** | Android 后台播放/锁屏通知/MediaStore 桥接；macOS/Windows 托盘、无边框标题栏、单实例、系统媒体控制与 `latest.json` 更新；更新 GitHub Actions 三端构建 | CI 产出三端安装包；分别记录 macOS / Windows / Android 实机播放、后台、托盘与折射效果验收结果 | 底层走甲乙丙，UI 与交互细节由主控把关 |

Stage 4 的本机自动化结果、三端 CI 构建门禁与实机验收清单见 [docs/stage4-verification.md](stage4-verification.md)。当前状态：本机 Rust / Flutter 自动化与静态边界校验已通过；GitHub Actions 三端构建与 macOS / Windows / Android 实机验收待回填。
