# SlimMusic v2 Stage 4 三端编译与实机验收清单

本文档记录 SlimMusic v2（Flutter + Rust）Stage 4 的验证状态：第一、二节为可在 CI 或本机自动执行的门禁，第三、四节为需在三端实机确认的项目与已确认的平台边界。状态分为「本机已验证」「待 CI 实跑回填」「待实机验证」；本机自动化通过不等同于三端构建或实机验收通过。

## 一、本机已验证项（Arch Linux 宿主）

截至 Stage 4B（commit `815a3dc`），在 Arch Linux 宿主上已完成以下自动化与静态边界校验：

| 项目 | 检查范围 | 结果 |
|---|---|---|
| `crates/slim-core` Cargo 测试 | Rust 核心业务、路径兼容、存量数据反序列化与不变量 | **115 passed（8 ignored）** |
| `crates/slim-bridge` Cargo 测试 | FRB 桥接接口与歌词解析（含 `parse_local_lyric_b64`） | **16 passed** |
| `flutter analyze` | `flutter_app/` 静态分析 | **0 issues** |
| `flutter test` | 250 项单元与界面回归：播放状态机不变量；会话、歌词、红心与登出不变量；诊断日志；`RustCoreApi` `content://` 歌词；`AndroidBridge`、`DesktopBridge`、`SystemMediaSync`、`UpdateService`；Android 本地曲库；三端 UI 与生命周期回归 | **250 passed** |
| 静态资源与边界校验 | Android / macOS / Windows 图标尺寸与格式校验；macOS 无 App Sandbox entitlements；Windows 无 C++ 异常（`_HAS_EXCEPTIONS=0`）与无 `<winrt/...>` 头文件校验；冻结目录 `src/` 与 `src-tauri/` 零改动 | **通过** |

## 二、GitHub Actions 三端 CI 构建门禁（`flutter-ci.yml` 与 `release.yml`）

以下为 Stage 4C 在 `.github/workflows/flutter-ci.yml` 与 `.github/workflows/release.yml` 中落地的门禁契约：`flutter-ci.yml` 已在 Run `#52963332152`（commit `d5ae4b8`）全量通过；`release.yml` 状态仍为「待 CI 实跑回填」。

### 2.1 `flutter-ci.yml`

| Job | 构建 / 校验内容 | 产物自动校验门禁 | 状态 |
|---|---|---|---|
| `verify` | 在 Ubuntu runner 运行 `crates/slim-core` 与 `crates/slim-bridge` Cargo 测试、`flutter analyze`、`flutter test` | 任一 Cargo 测试、静态分析或 Flutter 单元/界面测试失败即阻断 | 通过（Run `#52963332152`，2m14s） |
| `build-macos` | 在 arm64 macOS runner 关闭 SPM 构建 `SlimMusic.app` 并打包 `.app.zip` | `codesign --verify --deep --strict`、可执行文件含 `arm64`、产物 entitlements 不含 `com.apple.security.app-sandbox` | 通过（Run `#52963332152`，9m27s） |
| `build-windows` | 使用 MSVC 通过 `flutter build windows --release` 构建 Windows x64 桌面包与便携 `.zip`；`/W4 /WX` 与 `_HAS_EXCEPTIONS=0` 由 `flutter_app/windows/CMakeLists.txt` 在编译期强制生效（非 workflow 独立产物后检项） | 校验产物包含 `slim_music.exe`、`slim_bridge.dll`、`flutter_windows.dll` 与 `data/`，并打包便携 `.zip` | 通过（Run `#52963332152`，5m54s） |
| `build-android` | 使用 Android NDK `28.2.13676358` 构建 Android arm64 APK | `apksigner verify` 通过；APK 内含 `libslim_bridge.so`；`versionCode` 校验通过（高于旧版 `0.13.7` 的 `13007`）；产物为非 debuggable 的 release 包 | 通过（Run `#52963332152`，4m28s） |

### 2.2 `release.yml`

- **tag 与 pubspec 一致性**：发布 tag（`v*`）去掉 `v` 后必须与 `flutter_app/pubspec.yaml` 的版本一致，不一致时发布任务失败。
- **Android 升级链校验**：正式包必须使用与旧版相同的 `ANDROID_KEYSTORE_*` 对应 keystore 签名，且 `versionCode` 严格大于旧版 `0.13.7` 的 `13007`（两者同时满足为覆盖升级的必要条件，实际覆盖安装仍需实机验证）；产物按 `SlimMusic_<version>_android_arm64.apk` 命名上传。
- **`latest.json` 生成契约**：
  - 顶层 `version` 为 tag 去掉 `v` 后的 SemVer，客户端将其与当前版本比较；
  - `platforms` 至少包含 `darwin-aarch64`、`darwin-aarch64-app`、`windows-x86_64`、`windows-x86_64-nsis` 兼容键；
  - 桌面端条目映射：`darwin-aarch64` 指向 macOS DMG（`SlimMusic_<version>_aarch64.dmg`），`darwin-aarch64-app` 指向 `.app.tar.gz`（`SlimMusic_<version>_aarch64.app.tar.gz`），`windows-x86_64` 与 `windows-x86_64-nsis` 均指向 Windows 便携 `.zip`（`SlimMusic_<version>_windows_x64.zip`）；以上 URL 均为受信任的 HTTPS 地址（`github.com` 或 `*.githubusercontent.com`，无认证信息）；
  - Android 端由客户端按版本号拼装 `SlimMusic_<version>_android_arm64.apk` 下载地址，不读取 `platforms` 中的 Android 条目；
  - 生成的 `latest.json` 上传至对应 GitHub Release，供客户端通过 `releases/latest/download/latest.json` 检查更新。
- 上述发布链路状态：**待 CI 实跑回填**。

## 三、三端实机验收记录表（均标为「待实机验证」）

### 3.1 macOS（Apple Silicon）

| 验收项 | 验收要点 | 状态 | 实机记录 |
|---|---|---|---|
| Liquid Glass 折射 | Impeller 下自定义 GLSL Shader 生效，中心清透、边缘可见折射扭曲与高光描边；明暗主题正常 | 待实机验证 |  |
| 透明标题栏 | 红绿灯留白与拖拽区不重叠；标题栏可拖拽，双击可最大化 / 还原 | 待实机验证 |  |
| 菜单栏托盘 | 18pt 模板托盘图标适配深浅菜单栏；左右键行为符合预期；关窗隐藏到托盘；点击 Dock 图标可重开窗口；`Cmd+Q` 正常退出 | 待实机验证 |  |
| 系统媒体控制 | `MediaPlayer` 锁屏 / 控制中心显示元数据；异步封面加载正常；进度可拖动（Seek） | 待实机验证 |  |
| 原生目录选择与监听 | 可选取原生文件夹（含中文路径）；重启应用后仍监听已选目录 | 待实机验证 |  |
| 存量数据继承 | 读取并使用 `~/Library/Application Support/dev.slimmusic.app` 下既有 `settings.json`、`cookie.txt`、`playback.json`、`local_playlists.json` 与 `cache/` | 待实机验证 |  |
| 更新检查 | 读取 GitHub `latest.json` 正确提示新版本；点击更新打开浏览器下载 DMG | 待实机验证 |  |

### 3.2 Windows（x64）

| 验收项 | 验收要点 | 状态 | 实机记录 |
|---|---|---|---|
| 单实例激活 | Mutex 单实例生效；重复启动时按窗口处于显示 / 隐藏 / 最小化三种状态正确激活已有实例 | 待实机验证 |  |
| 无边框窗口 | 拖动、四边缩放、最大化工作区、Aero Snap 正常；高 DPI 下布局与子窗口顶部缩放正常 | 待实机验证 |  |
| 任务栏托盘 | 深浅任务栏主题切换时托盘图标跟随切换；Explorer 重启后收到 `TaskbarCreated` 并重建托盘图标 | 待实机验证 |  |
| SMTC | 系统媒体播控、时间轴、进度拖动（Seek）正常；HTTPS 封面正确显示 | 待实机验证 |  |
| Liquid Glass 降级 | Impeller Shader 探测逻辑正确；不支持时降级为低模糊清透磨砂 + 高光描边且运行稳定 | 待实机验证 |  |
| COM 目录选择 | 使用系统 COM 文件夹选择器选择目录成功，所选目录持久生效 | 待实机验证 |  |
| 存量数据继承 | 读取并使用 `%APPDATA%\dev.slimmusic.app` 下既有用户数据与缓存 | 待实机验证 |  |
| 更新检查 | 读取 GitHub `latest.json` 正确提示新版本并可打开下载链接 | 待实机验证 |  |

### 3.3 Android（arm64）

| 验收项 | 验收要点 | 状态 | 实机记录 |
|---|---|---|---|
| 存量数据与缓存继承 | 数据目录基于 `applicationInfo.dataDir`，既有数据及 `cache/`、`local_covers/` 缓存可被继承 | 待实机验证 |  |
| 媒体权限与曲库 | `READ_MEDIA_AUDIO` / `READ_EXTERNAL_STORAGE` 按系统版本申请；MediaStore 扫描、文件夹分组、后台封面回填正常 | 待实机验证 |  |
| 播放内核 | `media_kit` 可播放 `content://` 本地曲目与在线曲目 | 待实机验证 |  |
| 前台媒体服务 | `SlimMediaService` 前台服务与通知栏正常；锁屏控制、耳机线控、拔耳机暂停可用 | 待实机验证 |  |
| 音频焦点 | 瞬时丢失后可恢复；降音（duck）及所有路径均能解除；永久丢失按预期暂停；无焦点回调死锁 | 待实机验证 |  |
| 返回键行为 | 根页面按返回键退到后台，不直接退出进程 | 待实机验证 |  |
| 覆盖升级 | 同 keystore 正式签名包可直接覆盖安装旧版 `0.13.7` 并保留用户数据 | 待实机验证 |  |
| 应用内更新 | APK 下载进度显示正常；通过 `FileProvider` 调起系统安装器；权限 / 安装结果提示正确 | 待实机验证 |  |
| Liquid Glass 折射 | Impeller 下自定义 GLSL Shader 正常呈现中心清透、边缘折射与高光边 | 待实机验证 |  |

## 四、已确认的平台边界与后续演进项

1. **Android 11+ 分区存储歌词**：`.lrc` 旁挂歌词读取沿用旧版 Tauri 的最佳努力策略，不申请 `MANAGE_EXTERNAL_STORAGE`，暂不含 `content://` 内嵌歌词回退。
2. **Windows SMTC 封面**：首版仅通过 URI 下发 HTTPS 封面，本地绝对路径封面会清空缩略图；后续可按需扩展异步 `StorageFile` 流方案。
3. **桌面分发形态**：macOS 产物暂未接入 Apple Developer 公证；Windows 正式包采用便携 `.zip`，`windows-x86_64-nsis` 仅保留为兼容键名。
4. **Android 覆盖升级签名**：CI 的 debug 签名 Android 包不能直接覆盖已安装的旧版正式签名 APK，覆盖升级必须使用同一 `ANDROID_KEYSTORE_*` 签名包验证。
5. **AGP 10 迁移**：升级 AGP 10 前需关注 Cargokit 旧 Variant API 的迁移。
