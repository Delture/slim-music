# SlimMusic v2.0.0 体验打磨与视觉重构分阶段实施计划

本文档汇总 SlimMusic v2.0.0 在 Android、Windows、macOS 三端实机体验中暴露的全部问题，给出对应代码根因、设计规范与分阶段施工路线。

**使用方式**：本计划按 4 个独立施工阶段 + 1 个实机验收阶段拆分。每个阶段请开启**独立的新会话**执行，避免跨阶段上下文污染；每阶段完成后按验收标准自检、勾选进度并提交推送，再进入下一阶段。

---

## 0. 全局约束与参考基准

- **职责分工**（遵循项目 [AGENTS.md](../AGENTS.md)）：
  - **非视觉底层工程**（Rust 核心、网络/缓存修复、Android 原生 MediaStore 过滤、测试验收）：采用主控 + Paseo 纯净 OpenCode CLI 甲乙丙闭环。
  - **视觉、排版、材质与动效**（Liquid Glass 着色器、动效体系、播放栏、沉浸播放页、首页、设置页、胶囊按钮规范）：**由主控亲自设计与实现，不委托子代理**。
- **视觉与动效参考来源**（源自用户提供的参考图与 `AI_Agent_UI_UX_参考资源库.pdf`）：
  - **Liquid Glass 材质**：以 Apple Human Interface Guidelines（Materials）为标准，吸收 `bilalgursen/liquid-glass`（SDF 圆角胶囊高度场 + 物理 Snell 折射 + RGB 色散）与 Flutter Impeller `ImageFilter.shader` / `liquid_glass_renderer` 的物理光学管线思路。
  - **交互动效**：遵循 `Emil Kowalski Skills` 动效原则——交互即反馈、150–260ms 快速响应（snappy）、弹簧物理与强 ease-out 曲线、空间连续性、不滥用拖沓装饰动画。
  - **播放栏与沉浸播放页**：严格对标 Apple Music 原生播放栏（全圆角长胶囊、无播放键背景圆盘、大粗实纯白图标、清晰边缘折射色散）与 Apple Music 沉浸播放页（无冗余带字大按钮、封面流光氛围背景、大号粗体紧凑歌词与景深渐隐）。
- **按钮形态统一**：全局操作按钮、筛选 Chip、分段控件与播放栏统一采用**两头半圆胶囊型**（`StadiumBorder` / `BorderRadius.circular(999)`），不再使用长方形小圆角按钮（封面图片与大分组容器保持克制圆角）。
- **存量数据与安全边界**：不破坏 `settings.json`、`cookie.txt`、`playback.json`、`local_playlists.json` 与 `cache/` 兼容契约；不用真实用户资料做破坏性测试。

---

## 1. 阶段划分与实施主体总览

| 阶段 | 核心内容 | 实施主体 | 说明 |
|---|---|---|---|
| **Phase 1** | 底层硬伤修复（去启动加载页 / 网易云封面修复 / Android 录音过滤 / Windows 字体栈） | **走甲乙丙流程** | 属非视觉底层工程，由主控把关方案，通过 Paseo 派发纯净 OpenCode CLI 执行甲（架构收敛）→ 乙（编码）→ 丙（只读测试验收）闭环 |
| **Phase 2** | 原生级 Liquid Glass 光学材质 + 动效体系 + 全局胶囊按钮规范 | **主控单独实现** | 涉及光学质感、动效曲线与视觉定调，按项目规则不委托子代理，由主控亲自设计与实现并完成静态/单测验收 |
| **Phase 3** | 桌面窗口标题栏分层 + Apple Music 风格播放栏 + 沉浸全屏播放页 | **主控单独实现** | 涉及核心页面审美、图标体量、流光背景与歌词排版，由主控亲自设计与实现并完成验收 |
| **Phase 4** | 首页重构（每日推荐比例 + 本地音乐方案 A）+ 设置页重排瘦身 + 文档同步 | **主控单独实现** | 涉及页面布局比例、信息架构重构与文案精简，由主控亲自设计与实现并完成验收 |
| **Phase 5** | 三端实机验收（Android / Windows / macOS） | **用户实机测试 + 主控回填** | CI 产包后由用户在三端真机逐项核验，主控整理验收记录并处理遗留微调 |

---

## 2. 全量问题总账与阶段映射

| # | 端别 | 问题摘要 | 代码根因定位 | 目标阶段 | 状态 |
|---|---|---|---|---|---|
| 1 | 移动/通用 | 启动时展示“正在初始化 SlimMusic 核心…”和转圈加载页 | `flutter_app/lib/src/app_shell.dart`（L65–L96） | Phase 1 | [x] |
| 2 | 移动/桌面 | 网易云歌单卡片与部分曲目封面缺失（显示音符占位） | `flutter_app/lib/src/widgets/cover_art.dart`、`crates/slim-core/src/ncm.rs` | Phase 1 | [x] |
| 3 | Android | 本地扫描包含通话录音、录音软件等非音乐音频 | `flutter_app/android/.../SlimLibraryRepository.kt`（L56–L61） | Phase 1 | [x] |
| 4 | Windows | 中文字体渲染奇怪（发虚、字重与标点间距失调） | `flutter_app/lib/src/theme/slim_theme.dart`（未设 Windows 字体栈） | Phase 1 | [x] |
| 5 | 通用 | Liquid Glass 质感不足（偏深灰雾框、折射与色散弱） | `flutter_app/shaders/liquid_glass.frag`、`liquid_glass_surface.dart` | Phase 2 | [x] |
| 6 | 通用 | 界面动效约等于没有（切页/弹层/播控/卡片均硬切） | `app_workspace.dart`、`now_playing_page.dart`、`queue_drawer.dart` 等 | Phase 2 | [x] |
| 7 | 通用 | 按钮多为圆角长方形，需统一为两头圆的胶囊型 | `slim_theme.dart`、`home_page.dart`、`settings_page.dart` 等 | Phase 2 | [x] |
| 8 | 通用 | 播放栏：去掉播放键背景圆盘；图标过淡过细，需对标 Apple Music 大粗白图标 + 移动端长胶囊 | `flutter_app/lib/src/ui/widgets/floating_player_bar.dart` | Phase 3 | [x] |
| 9 | Win/Mac | 页面按钮与 Windows 右上角三金刚 / macOS 左上角红绿灯平齐 | `app_workspace.dart`、`now_playing_page.dart`、`desktop_window_chrome.dart` | Phase 3 | [x] |
| 10 | 通用/桌面 | 沉浸播放页存在两个带文字的硕大液态玻璃按钮（“收起”、“队列数”） | `flutter_app/lib/src/ui/pages/now_playing_page.dart`（L203–L270） | Phase 3 | [x] |
| 11 | 通用/桌面 | 播放页歌词字号小、行距过大、背景有色带，需完全仿 Apple Music 沉浸质感 | `flutter_app/lib/src/ui/pages/now_playing_page.dart` | Phase 3 | [x] |
| 12 | 移动端 | 首页每日推荐卡片比例失调，左侧封面上下空白太大 | `flutter_app/lib/src/ui/pages/home_page.dart`（L731–L837） | Phase 4 | [ ] |
| 13 | 通用 | 首页本地音乐直接铺全量专辑/艺人导致页面无限延伸，改为方案 A（分类胶囊 + 横向精选预览 + 独立二级页） | `flutter_app/lib/src/ui/pages/home_page.dart`、`workspace_route.dart` | Phase 4 | [ ] |
| 14 | Windows | 设置页本地 `Music` 目录圆角框上方多出一条横线 | `flutter_app/lib/src/ui/pages/settings_page.dart`（L533–L618, L842–L855） | Phase 4 | [ ] |
| 15 | 移动/桌面 | 设置页排版杂乱、冗余解释文字过多 | `flutter_app/lib/src/ui/pages/settings_page.dart` | Phase 4 | [ ] |

---

## 3. 分阶段详细实施计划

### Phase 1：底层硬伤修复（启动体验 / 封面加载 / Android 录音过滤 / Windows 字体）

- **实施主体**：**走甲乙丙流程**（主控架构把控与实质评审 + Paseo 纯净 OpenCode CLI 甲/乙/丙闭环，默认模型 `opencode/magpie/opencode-go/deepseek-v4.1-flash`；严禁未讨论直接派乙，提交前由主控亲自审阅核心 diff）。
- **目标**：先解决影响可用性与正确性的 4 项底层和基础主题问题，为后续视觉重构打好稳定底座。

#### 1.1 彻底去除启动加载页
- **涉及文件**：
  - `flutter_app/lib/main.dart`
  - `flutter_app/lib/src/app_shell.dart`
  - `flutter_app/lib/src/bootstrap.dart`
- **具体要求**：
  1. 删除 `SlimMusicBootstrapApp` 中的 `CircularProgressIndicator` 与 `'正在初始化 SlimMusic 核心…'` 文案，启动等待期仅呈现与系统明暗主题一致的纯中性灰画布（深 `#1F1F1F` / 浅 `#F5F5F7`），绝不展示转圈和提示字。
  2. 优化 `AppRuntime.openProduction()` 启动路径：将可并行的初始化步骤并行化（如 `LiquidGlassProgram.ensureLoaded()`、平台路径解析与桥接连接），缩短冷启到首屏可交互耗时；本地曲库与网易云刷新保持非阻塞后台加载。
  3. 仅当启动真正抛出异常时才显示克制错误页与重试按钮。

#### 1.2 修复网易云歌单与曲目封面缺失
- **涉及文件**：
  - `crates/slim-core/src/ncm.rs`
  - `crates/slim-core/src/slim.rs`
  - `flutter_app/lib/src/widgets/cover_art.dart`
  - `flutter_app/lib/src/ui/pages/now_playing_page.dart`（如需大图参数支持）
- **排查与修改要点**：
  1. **核查数据源**：检查 `ncm::user_playlists`（`coverImgUrl` 及其备用字段）与 `ncm::to_track`（`al.picUrl` / `album.picUrl`），确认旧缓存 `playlists.json` 是否存在 `cover: null` 或失效 URL；若读缓存发现歌单列表全缺封面，触发后台强制刷新自愈。
  2. **强化 `CoverArt` 网络加载**：
     - 网易云图片请求补齐标准 `headers`（`User-Agent`、`Referer: https://music.163.com/`），避免 `p1~p4.music.126.net` 节点因 Dart 默认 UA 拦截或 403；
     - 加载失败时支持自动回退一次去掉 `?param=...` 的原图 URL（或从缓存失败状态恢复），避免单次偶发失败永久锁死占位符；
     - 避免全屏大封面（300px+）仍强行使用 `200y200` 糊图，根据展示尺寸按需请求合适尺寸（缩略卡片 `300y300`，全屏播放页 `640y640` 或原图）。
  3. **保留兼容**：继续支持本地绝对路径与错误安全回退；Android `content://` 仍走 `SlimLibraryRepository` 已提取的本地缓存文件路径。

#### 1.3 Android 本地歌曲扫描过滤非音乐录音
- **涉及文件**：
  - `flutter_app/android/app/src/main/kotlin/dev/slimmusic/app/SlimLibraryRepository.kt`
  - `flutter_app/lib/src/library/android_local_source.dart`（如有配套过滤测试）
- **过滤规则（须覆盖国产常见 ROM）**：
  1. **MediaStore 原生标记过滤**：在 SQL `selection` 中保持 `IS_MUSIC != 0`，并排除 `IS_RINGTONE != 0`、`IS_ALARM != 0`、`IS_NOTIFICATION != 0`、`IS_PODCAST != 0`；Android 12（API 31+）额外排除 `MediaStore.Audio.Media.IS_RECORDING != 0`（注意同步到 `albumCovers()` 查询）。
  2. **路径黑名单（大小写不敏感，按路径段/关键词匹配）**：排除以下非音乐常见目录：
     - 通话与系统录音：`call_rec`、`callrecord`、`call_record`、`callrecording`、`call_recording`、`sound_recorder`、`soundrecorder`、`voicerecorder`、`voice_recorder`、`recordings`、`recorder`、`record`（针对 `/Record/`、`/MIUI/sound_recorder/`、`/Sounds/CallRecord/`、`/Music/Recordings/` 等精确路径段匹配，避免误杀专辑名含 record 的正常音乐目录，优先匹配常见系统录音相对路径前缀与明确段名）；
     - 系统提示与通讯软件缓存：`ringtones`、`notifications`、`alarms`、`wechat`、`micromsg`、`tencent/mobileqq`、`qqmusic` 不排除（QQ 音乐下载目录需保留）、`dingtalk`、`whatsapp`、`telegram`。
  3. **时长与语音格式过滤**：排除时长 `< 15_000 ms`（15 秒以下多为提示音/短语音）以及纯语音录音扩展名（`.amr`、`.awb`、`.3gp`、`.3gpp`、`.qcp`）。
  4. **单测覆盖**：将路径/格式/时长判断抽为纯 Kotlin/Dart 可单测函数，覆盖 MIUI/ColorOS/OriginOS/HarmonyOS/原生 Android 常见通话录音路径与正常音乐目录（含目录名带 `Records` 的唱片公司专辑不误杀）。

#### 1.4 修复 Windows 中文字体渲染
- **涉及文件**：
  - `flutter_app/lib/src/theme/slim_theme.dart`
- **具体要求**：
  1. 在 `buildSlimTheme` 中按 `defaultTargetPlatform` 配置字体栈：
     - **Windows**：主字体 `Segoe UI`，`fontFamilyFallback` 显式指定 `['Microsoft YaHei UI', 'Microsoft YaHei', 'Segoe UI Symbol', 'Segoe UI Emoji']`（在所有 `TextStyle` 及 `textTheme` 上统一生效，避免只设顶层漏掉自定义 `TextStyle`）。
     - **macOS**：保持系统原生（不强写 Roboto），fallback `['PingFang SC', 'Hiragino Sans GB']`。
     - **Android / 其他**：保持系统默认无衬线体。
  2. 检查 `slim_theme.dart`、`settings_page.dart`、`home_page.dart` 中手写 `TextStyle` 是否意外覆盖了 `fontFamily` 导致丢失 fallback。

#### Phase 1 验收标准
- `cargo test`（`crates/slim-core`）通过；
- `flutter analyze` 与 `flutter test` 全部通过（补充启动无加载页、封面 URL/回退、录音路径过滤、Windows 字体栈单测）；
- `git diff --check` 无空白异常；
- 提交并推送后方可进入 Phase 2。

---

### Phase 2：原生级 Liquid Glass 光学材质 + 动效体系 + 全局胶囊按钮规范

- **实施主体**：**主控单独实现**（涉及审美、光学材质与动效手感，不委托子代理；由主控亲自设计与编码，并亲自完成 `flutter analyze`、`flutter test` 与 `git diff --check` 验收）。
- **目标**：建立全应用统一的光学材质、动效原语与胶囊按钮系统，解决“液态玻璃不够原生”、“几乎无动效”、“按钮都是圆角长方形”三项体验问题。

#### 2.1 Liquid Glass 升级为 Apple 官方原生光学质感
- **涉及文件**：
  - `flutter_app/shaders/liquid_glass.frag`
  - `flutter_app/lib/src/widgets/liquid_glass_surface.dart`
  - `flutter_app/lib/src/theme/slim_theme.dart`（玻璃相关色板参数）
  - （可选调研）`flutter_app/pubspec.yaml`（先评估自研 Impeller GLSL 重写 vs `liquid_glass_renderer` 在 Flutter 3.50 / 三端构建的兼容性与可控性；优先保证三端零编译风险且达到原生级光学质量）
- **核心光学改造要点**：
  1. **降低中心遮盖度，恢复通透感**：现有 `baseAlpha = 0.54` + 边缘加厚导致整体偏深灰不透；改为高通透暗/亮玻璃基底（深色有效染色压至 ~0.24–0.32，浅色 ~0.35–0.45，同时保证上层纯白图标和文字具备高对比度）。
  2. **真实 SDF 凸面折射 + 多采样柔焦**：
     - 使用精确胶囊/圆角矩形 SDF 构造边缘弯曲高度场（3D 凸透镜曲面法线），中心区域保持清晰微柔焦，边缘 `bevel` 带按 Snell 折射定律强烈弯折背景像素；
     - 升级背景采样（由 5 点改为平滑多环柔焦/轻量双通高斯感），消除锯齿与生硬边界。
  3. **清晰、克制的边界 RGB 色散**：
     - 参照 Apple Music 播放栏参考图：当文字或亮色封面穿过玻璃边缘曲率带时，R/G/B 通道沿折射法线产生可见的物理棱镜色散位移（中心区域色散为 0，仅在折射曲率带自然显现，不做廉价常驻彩虹描边）。
  4. **精细镜面高光环边（Specular Rim）**：
     - 沿胶囊轮廓绘制纤细锐利的环境反射边（左上/顶部主光 + 右下/底部次级反光 + 柔和内阴影层次），彻底消除“普通描边盒”感。
  5. **交互态微响应**：`LiquidGlassPillButton` 与悬浮控件在按压/悬停时提供轻微镜面高光增强与弹性缩放。
  6. **降级策略保持清晰**：Windows 等不支持 `ImageFilter.shader` 的环境走高通透 `BackdropFilter.blur` + 同款精密 Specular Rim；高对比度/纯色模式继续零开销实体兜底。

#### 2.2 补齐全局动效体系（基于 Emil Kowalski Skills 原则）
- **新建/涉及文件**：
  - 新建 `flutter_app/lib/src/theme/slim_motion.dart`（集中定义时长、曲线、弹簧参数与通用微交互组件）
  - `flutter_app/lib/src/ui/app_workspace.dart`
  - `flutter_app/lib/src/ui/widgets/queue_drawer.dart`
  - `flutter_app/lib/src/widgets/cover_art.dart`
- **统一动效标准**：
  - 时长克制：微交互 `140–180ms`，页面/抽屉/播放页转场 `220–280ms`，绝不做缓慢拖沓的 500ms+ 动画；尊重系统 `MediaQuery.disableAnimationsOf(context)` 无障碍降级。
  - 曲线：入场与交互使用强 `easeOutCubic` / `easeOutQuint` 或欠阻尼微弹 `SpringDescription`；退场更快更利落（`160–200ms`）。
- **必须落地的动效节点**：
  1. **页面路由转场**（`app_workspace.dart`）：推入二级页时新页轻微右移淡入（`offset + fade`）、返回时平滑退场，替代当前硬切；
  2. **全屏播放页展开/收起**：以叠加动画层取代 `if (_nowPlayingOpen)` 硬切——展开时平滑上滑 + 背景渐显 + 封面 Hero 联动，收起时跟手下滑/回弹淡出；
  3. **队列抽屉**：右侧（桌面）/底部（移动）平滑滑入 + 柔和遮罩淡入，不再闪现；
  4. **通用微交互组件**：
     - `SlimPressable`：按钮、图标、封面卡片按下轻微缩放（`0.96–0.97`）并弹簧回弹；
     - 封面图加载完成平滑淡入（`frameBuilder` 仅在首次加载淡入，缓存命中零闪烁）；
     - 分段胶囊选中指示器滑动过渡（`AnimatedAlign` / `AnimatedContainer`）；
     - 播放/暂停图标丝滑切换动画（`AnimatedSwitcher` 缩放淡变）。

#### 2.3 全局按钮统一为两头半圆胶囊型
- **涉及文件**：
  - `flutter_app/lib/src/theme/slim_theme.dart`
  - 全仓 `flutter_app/lib/src/ui/` 下所有自定义按钮、筛选 Chip、分段器与弹窗按钮
- **具体要求**：
  1. `ThemeData` 中 `filledButtonTheme`、`outlinedButtonTheme`、`textButtonTheme` 全部改用 `const StadiumBorder()`。
  2. 搜索输入框、选项 Chip、标签切换器、更新提示条等全部改为 `BorderRadius.circular(999)` / `StadiumBorder()`。
  3. 仅专辑封面、歌单卡片、大分组面板、对话框保留克制大圆角（`12–20px`）。

#### Phase 2 验收标准
- `flutter analyze`、`flutter test` 全部通过（含 `LiquidGlassSurface` 后端降级测试与 `disableAnimations` 兼容测试）；
- 所有 Button / Chip 视觉核对为胶囊型；
- 提交并推送后进入 Phase 3。

---

### Phase 3：桌面窗口标题栏分层 + Apple Music 风格播放栏 + 沉浸全屏播放页

- **实施主体**：**主控单独实现**（涉及桌面顶栏比例、Apple Music 风格播放栏与沉浸播放页视觉定调，不委托子代理；由主控亲自设计与编码并完成验收）。
- **目标**：彻底重做桌面顶部窗口控制版式、悬浮播放栏（桌面 & 移动）以及沉浸全屏播放页，逐项对齐 Apple Music 质感。

#### 3.1 桌面窗口标题栏独立分层（修复与红绿灯 / 三金刚平齐）
- **涉及文件**：
  - `flutter_app/lib/src/ui/widgets/desktop_window_chrome.dart`
  - `flutter_app/lib/src/ui/app_workspace.dart`
  - `flutter_app/lib/src/ui/pages/now_playing_page.dart`
- **具体要求**：
  1. 新增独立的极轻顶部窗口标题条（`DesktopTitleBar`，高 `32–36px`）：
     - **macOS**：完整承载原生红绿灯安全区 + 全宽窗口拖拽/双击最大化，右侧不塞页面操作按钮；
     - **Windows**：全宽窗口拖拽/双击最大化 + 最右侧仅放置原生风格最小化/最大化/关闭三金刚；
     - **Android / 非桌面**：高度为 0（不占空间）。
  2. 页面顶栏（主页标题 / 返回胶囊 / 搜索胶囊 / 头像）以及全屏播放页内容，全部位于 `DesktopTitleBar` **下方**独立排版，彻底根治任何页面按钮与红绿灯或 Windows 三金刚平齐的问题。

#### 3.2 悬浮播放栏全面对标 Apple Music 参考图
- **涉及文件**：
  - `flutter_app/lib/src/ui/widgets/floating_player_bar.dart`
- **核心设计规范（严格对照 Apple Music 截图）**：
  1. **形态统一为全圆角长胶囊**：
     - 桌面端：`height: 58–60`，`BorderRadius.circular(999)`（全半圆胶囊），自适应宽 `680–780px`；
     - 移动端：`height: 58`，`BorderRadius.circular(999)`（**彻底告别圆角长方形**），左右留适度边距悬浮在底部安全区上方，内嵌与胶囊曲率匹配的圆角封面（圆形或高圆角 `20px`）与纤细贴边进度轨。
  2. **彻底移除播放/暂停按钮的背景圆盘**：
     - 桌面端与移动端一律**不再给播放/暂停加任何实体圆形底色背景**；
     - 点击反馈通过轻量按压缩放与柔和按压高亮体现，绝不再把白色/实体大圆盘加回来。
  3. **大、粗实、高对比度纯白图标**：
     - 深色液态玻璃背景上，主播控图标（播放/暂停、上一首、下一首）与右侧功能图标（歌词/红心、播放队列、音量）统一使用**粗实、大尺寸、高对比纯白**（如主播放图标 `28–30px`，上/下一首双实心粗三角样式 `24–26px`，随机/循环/右侧功能图标 `19–22px`）；浅色玻璃下对应高对比深炭黑；
     - 非激活次级开关（如关闭状态的随机/循环）保持清晰可见的次白透明度（如 `0.62`），激活时提亮为纯白或强调色，彻底解决图标太淡、太细小的问题。

#### 3.3 沉浸全屏播放页全面重构（对标 Apple Music）
- **涉及文件**：
  - `flutter_app/lib/src/ui/pages/now_playing_page.dart`
  - `flutter_app/lib/src/ui/widgets/queue_drawer.dart`（与播放页视觉协同）
- **核心设计规范**：
  1. **彻底移除顶部两个硕大带文字的液态玻璃按钮**：
     - 删掉 `v 收起` 和 `≡ 462` 这两个破坏沉浸感的大胶囊按钮；
     - **桌面端**：位于独立 `DesktopTitleBar` 下方，左上角仅保留极克制的无框/轻悬停纯图标收起按钮（`chevron-down`，悬停轻显半透明圆底，无“收起”文字；支持 `Esc` 退出）；播放队列按钮移至播控栏下方辅助工具行或右下角，仅使用极简纯图标（不带数字标签胶囊）；
     - **移动端**：顶部居中极细下滑把手（支持整页下滑手势跟手收起），底部工具栏放极简纯图标（歌词切换 / 播放队列 / 红心），无大文字按钮。
  2. **沉浸流光氛围背景（消除色带 banding）**：
     - 用当前曲目封面生成大尺度柔和氛围底图（低分辨率解码 + 大半径高斯平滑 + 缓慢克制色温/暗角压暗层，无封面时平滑回退纯中性深暗层次），杜绝固定强调色 `RadialGradient` 带来的同心圆色带。
  3. **播控区对齐 Apple Music**：
     - **移除播放键 56×56 实体白色大圆盘**，改用大而粗实的纯白播放/暂停图标（`38–42px`）搭配粗实上下首图标；
     - 进度条改用 Apple Music 风格纤细无常驻圆球轨道（悬停/拖动时微粗高光），时间采用等宽数字。
  4. **歌词区重构（Apple Music 沉浸排版）**：
     - **大字号粗体**：桌面端当前句 `30–34px` `FontWeight.w700–w800` 纯白，非当前句 `24–26px` `FontWeight.w700` 低透明度（已唱/未唱柔和区分，距离越远越淡，支持轻微景深缩放）；移动端当前句 `24–26px` 粗体；
     - **紧凑有节奏的间距**：收紧行块纵向留白，译文紧贴原文下方（间距 `3–4px`，字号协调），消除原先“字小且间隔巨大”的松散感；
     - **上下边缘渐隐遮罩**：用 `ShaderMask` 给歌词滚动区顶部与底部加平滑透明渐变，滚动时文字自然融进流光背景；
     - 保持点击任意行跳转 seek、用户手动滚动暂停自动跟随 3 秒恢复、平滑弹簧对齐当前句。

#### Phase 3 验收标准
- `flutter analyze`、`flutter test` 全部通过（更新受影响的播放栏与播放页 widget tests）；
- 核对深浅主题、桌面宽/窄窗、移动端竖屏布局，确认无按钮与红绿灯/三金刚平齐、播放键无背景圆盘、沉浸播放页无带字大玻璃按钮；
- 提交并推送后进入 Phase 4。

---

### Phase 4：首页重构（每日推荐 + 本地音乐方案 A）与设置页重排瘦身

- **实施主体**：**主控单独实现**（涉及首页比例、本地音乐方案 A 信息架构、设置页视觉排版与文案精简，不委托子代理；由主控亲自设计与编码并完成验收）。
- **目标**：解决首页每日推荐失衡、本地歌曲无限平铺，以及设置页排版杂乱、废话过多和目录横线 bug，并同步更新设计文档。

#### 4.1 每日推荐卡片比例重构
- **涉及文件**：
  - `flutter_app/lib/src/ui/pages/home_page.dart`
- **具体要求**：
  1. 移动端（`compact`）：消除“右侧竖排拉高导致左侧封面上下大片留白”的结构失衡——改为高度紧凑协调的横向卡片（加大封面占比或将标题+预览+单行胶囊按钮收敛到与封面高度严格齐平），操作按钮使用两头圆胶囊型且在单行内排布不折行撑高。
  2. 桌面端：同步优化封面与文案间距比例，按钮统一胶囊型。

#### 4.2 首页本地音乐重构（采用已确认的方案 A）
- **涉及文件**：
  - `flutter_app/lib/src/ui/pages/home_page.dart`
  - `flutter_app/lib/src/ui/workspace_route.dart`
  - 新建 `flutter_app/lib/src/ui/pages/local_library_page.dart`（或在 `collection_detail_page.dart` 同级建立专属本地曲库浏览页）
  - `flutter_app/lib/src/ui/app_workspace.dart`
- **具体要求**：
  1. **首页“本地音乐”区块保持紧凑可控高度**：
     - 标题行：左侧“本地音乐” + 右侧轻量胶囊“查看全部”（进入本地曲库二级页）+ 刷新图标；
     - 紧接一行可横向滚动的**分类胶囊入口**：`全部歌曲` / `专辑` / `艺人` / `文件夹` / `本地歌单`（带曲目或分组计数，点击直接进入本地曲库对应维度视图）；
     - 下方仅展示**单行横向滑动精选封面预览**（默认展示最近/热门本地专辑封面，**严格上限最多 10 项**，尾部可跟一个“查看全部”轻卡片），彻底杜绝首页随本地曲库增大而无限纵向拉长。
     - 未授权（Android）或未添加目录（桌面）时保持简洁单行空态引导卡片。
  2. **专属“本地曲库”二级页**（`LocalLibraryRoute`）：
     - 顶部提供胶囊分段切换（全部歌曲 / 专辑 / 艺人 / 文件夹 / 本地歌单）与轻量排序/搜索筛选；
     - 使用真虚拟滚动 `CustomScrollView` + `SliverGrid` / `SliverList`，无论有多少专辑、艺人或歌曲都流畅滚动，点击任意分组下钻到现有 `CollectionDetailPage` 播放与管理。

#### 4.3 设置页全面重排与减字（含修复本地目录多余横线）
- **涉及文件**：
  - `flutter_app/lib/src/ui/pages/settings_page.dart`
- **具体要求**：
  1. **修复本地目录多余横线**：将桌面端“本地音乐目录”头部操作行与下方的目录列表收进同一个子区块 Widget，不再作为独立子项触发 `_SettingsGroup` 的机械 `Divider`；目录卡片内边距与视觉层级干净统一。
  2. **大刀阔斧删减冗余文字**：
     - 删掉所有“解释设计文档/实现细节”的冗长副标题（例如：`深色采用纯中性灰 #1F1F1F，浅色采用 #F5F5F7`、`应用于 MD3 色彩角色、播放进度与高亮图标`、`macOS/Android 启用 GLSL 折射，不支持环境自动降级；纯色模式适合高对比度`、`自动增量索引标签与封面，并实时监听文件增删变化`、`超出上限时按访问时间 LRU 自动淘汰旧缓存`、`已自动脱敏凭据与签名直链，便于排查播放异常`、`通过 GitHub Releases latest.json 检查桌面或 Android 更新` 等）；
     - 仅保留简短、有信息价值的动态状态（如：登录昵称、已索引 N 首、已占 XX MB、当前版本 v2.x.x / 发现新版本）。
  3. **排版格式重构**：
     - 桌面端内容区居中限宽（`maxWidth: 720`），避免宽屏下左右拉得过散；
     - 移动端采用类似原生设置的紧凑分组列表：短选项（如开关、简短操作按钮）同一行左右对齐不折行；多档选项（音质、缓存上限、主题、材质）使用整洁紧凑的胶囊分段控件或轻弹窗选择器，杜绝满屏碎片小方块堆砌；
     - 所有按钮与选项胶囊化，统一间距与字号层级。

#### 4.4 同步更新设计文档
- 更新 [design/README.md](../design/README.md)，使之与新的桌面分层标题栏、Apple Music 风格播放栏与沉浸播放页、方案 A 本地音乐架构、胶囊按钮与动效基线保持一致。

#### Phase 4 验收标准
- `flutter analyze`、`flutter test` 全部通过（补充首页方案 A 横向截断 <= 10 项、本地曲库二级页、设置页无多余分割线与紧凑布局测试）；
- 提交并推送后进入 Phase 5 真机验收。

---

### Phase 5：三端实机验收清单（发版前门禁）

- **实施主体**：**用户三端真机实测 + 主控记录回填**。

完成 Phase 1–4 并触发 CI 产包后，按平台逐项真机核验并回填结果：

- **Android 真机**
  - [ ] 冷启动无“正在初始化 SlimMusic 核心”与转圈加载页，直接平滑进入主页；
  - [ ] 网易云歌单卡片与播放页封面完整显示；
  - [ ] 本地曲库不再出现通话录音、录音机文件与微信/系统短语音；
  - [ ] 首页每日推荐封面上下比例协调、本地音乐为分类胶囊 + 横向预览（不无限拉长）；
  - [ ] 底部悬浮播放栏为全圆角长胶囊，无播放键背景圆盘，纯白粗实图标清晰，Impeller Liquid Glass 边缘可见折射与色散；
  - [ ] 切页、全屏播放页上滑展开/下滑收起、队列抽屉、按钮按压均有流畅干脆动效；
  - [ ] 设置页排版清爽无冗余文字，按钮均为胶囊型。
- **Windows 真机**
  - [ ] 全应用中文字体清晰锐利、字重与标点间距正常（`Segoe UI` + `Microsoft YaHei UI`）；
  - [ ] 顶栏与播放页按钮不再与右上角三金刚平齐，窗口拖拽/双击最大化/关闭托盘正常；
  - [ ] 设置页本地音乐目录圆角框上方无多余横线，桌面端设置页限宽居中清爽；
  - [ ] 播放栏与沉浸播放页对齐 Apple Music 风格（无播放键圆盘、无带字大玻璃按钮、大号粗体歌词与流光背景）；
  - [ ] Liquid Glass 探测与清透磨砂降级正常。
- **macOS 真机**
  - [ ] 顶栏与播放页按钮不再与左上角红绿灯平齐；
  - [ ] Impeller Metal Liquid Glass 真实边缘折射、RGB 色散与镜面高光环边清晰自然；
  - [ ] 沉浸播放页封面加载正常、流光背景无色带、大号粗体歌词间距协调、无冗余带字大玻璃按钮；
  - [ ] 桌面悬浮长胶囊播放栏大粗纯白图标清晰，无播放键背景圆盘。

---

## 4. 新 Session 启动口令模板

每次开启新会话推进对应阶段时，可直接复制对应一句话发给 Agent：

- **Phase 1（走甲乙丙流程）**：`阅读 docs/v2-polish-plan.md，只执行 Phase 1（底层硬伤修复：去启动加载页、修复网易云封面加载、Android 扫描过滤通话录音、Windows 中文字体栈）。本阶段走甲乙丙闭环（主控与甲先讨论收敛再派乙实现、丙只读验收、主控审 diff），全部通过后勾选文档中 Phase 1 进度并提交推送。`
- **Phase 2（主控单独实现）**：`阅读 docs/v2-polish-plan.md，只执行 Phase 2（原生级 Liquid Glass 光学材质、Emil Kowalski 风格动效体系、全局两头圆胶囊按钮规范）。本阶段由主控亲自设计与实现（不委托子代理），完成后运行 flutter analyze、flutter test 与 git diff --check 验收，勾选文档中 Phase 2 进度并提交推送。`
- **Phase 3（主控单独实现）**：`阅读 docs/v2-polish-plan.md，只执行 Phase 3（桌面窗口标题栏独立分层、Apple Music 风格悬浮播放栏去播放键底盘+粗白图标+移动端长胶囊、Apple Music 风格沉浸全屏播放页去两个带字玻璃按钮+流光背景+大号粗体歌词）。本阶段由主控亲自设计与实现（不委托子代理），完成后运行 flutter analyze、flutter test 与 git diff --check 验收，勾选文档中 Phase 3 进度并提交推送。`
- **Phase 4（主控单独实现）**：`阅读 docs/v2-polish-plan.md，只执行 Phase 4（移动端每日推荐比例重构、首页本地音乐落地实施方案 A 含专属本地曲库二级页、设置页去目录多余横线与重排减字，并同步更新 design/README.md）。本阶段由主控亲自设计与实现（不委托子代理），完成后运行 flutter analyze、flutter test 与 git diff --check 验收，勾选文档中 Phase 4 进度并提交推送。`
