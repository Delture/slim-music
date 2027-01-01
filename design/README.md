# 界面设计规范（SlimMusic v2）

本文档定义 SlimMusic v2（Flutter + Rust）的视觉语言、信息架构、光学材质与交互动效基线。界面、比例、材质与动效由主控全权设计与实施；当前历史 Tauri v0.13.7 样式已冻结，不再扩展。

## 1. 视觉基线（MD3 × Liquid Glass）

- **整体调性**：融合 Material Design 3（清晰层级与触控反馈）与 Apple Liquid Glass 光学材质，兼顾 Apple Music 的视觉优先卡片质感与沉浸播放体验。
- **画布与色彩**：
  - 内容画布保持克制的纯中性灰（深色 `#1F1F1F` / 浅色 `#F5F5F7`），不做廉价大面积渐变或正文列表背景模糊；
  - 强调色提供 **网易云红（`#EC4141`）** 与 **陶土橙（`#D97757`）**，接入 MD3 色彩角色；环境氛围底严格限定在中性灰 + 暖陶土/杏砂/暖赭色域内，**严禁蓝紫渐变或花哨装饰色块**；
  - 字体按平台适配：Windows 统一 `Segoe UI` + `Microsoft YaHei UI` / `Microsoft YaHei` 回退栈，macOS 走系统字体 + `PingFang SC` 回退，Android 保持系统无衬线体。
- **全局胶囊按钮规范**：
  - 所有操作按钮（`FilledButton` / `OutlinedButton` / `TextButton` / `ElevatedButton`）、筛选 Chip、分类入口、分段切换器、输入框、更新提示条与悬浮播放栏统一采用**两头半圆胶囊型**（`StadiumBorder` / `BorderRadius.circular(999)`）；
  - 仅专辑封面、歌单卡片、分组面板与对话框保留克制圆角（`12–20px`）。

## 2. 材质三层分层与 Liquid Glass 光学规范

材质按视觉层级划分为 **L0 / L1 / L2** 三层，避免在纯平灰底上滥用模糊或嵌套渲染层：

- **L0 纯中性实体（Solid / Content Base）**：
  - 覆盖页面中性灰画布、正文内容卡片、曲目列表行、歌词区与设置分组；
  - 保持完全实体底色，不施加模糊、折射或半透明叠加；用户切换“纯色模式（`GlassRenderMode.solid`）”或系统开启高对比度时，所有 L1/L2 浮层统一降级为 L0 实体，并关闭背景氛围光晕。
- **L1 轻磨砂浮层（Frosted Overlay）**：
  - 用于输入框、轻量分组浮层及无背景纹理宿主场景的 Path 3 降级；
  - 采用高通透半透基底 + 双向衰减 1.3px 镜面切边高光（Specular Rim）+ 7px 柔和内晕 + 指针追光，不增加额外重背景抓帧。
- **L2 核心折射液态玻璃（Refractive Liquid Glass）**：
  - 统一封装为 `LiquidGlassSurface`，仅用于悬浮功能控件（底部悬浮播放条、顶栏返回/搜索/头像/更新胶囊与悬浮队列抽屉），绝不用于滚动正文、曲目列表行或全屏播放页；**全屏播放页主体为沉浸无玻璃区，不放置任何一级液态玻璃组件**；
  - 光学特征：清透磨砂内腔 + 边缘圆润切边折射与克制光谱色散，配合锐利镜面高光环边（Specular Rim）与指针追光；按 `GlassRecipe` 分档控制柔焦、染色与折射，避免过透导致底文穿透或过强条纹遮盖文字：
    - `bar`（底部悬浮播放条）：高柔焦内腔（`frost 6.5–8.0`）、比例收敛边缘折射（`bevel ~10–11`，`bend 0.84–0.90`，`dispersion 0.18–0.22`）、高可读本体染色（浅色约 `#FFFFFF @ 0.42–0.48` / 深色约 `#282828 @ 0.48–0.54`）；
    - `panel`（悬浮队列抽屉）：强柔焦与高可读染色（`frost 14–18`，`bevel 14–16`，`bend 0.78–0.84`，`dispersion 0.14–0.18`，浅色约 `0.52–0.60` / 深色约 `0.58–0.65`），底层内容糊为柔和色场，确保曲目列表文字清晰；
    - `pill`（顶栏胶囊）：轻量高透磨砂（`frost 4.5–6.0`，`bevel 9–10`，`bend 0.84–0.90`，`dispersion 0.18–0.22`，浅色约 `0.35–0.42` / 深色约 `0.42–0.48`）；
  - **工作区氛围底（折射源）**：`app_workspace.dart` 在 L0 画布与页面正文之间绘制克制的暖陶土/杏砂环境光晕（主要集中在顶栏区与底栏区，中部保持高纯度中性留白，随当前曲目 ID 做确定性相位微调，严禁蓝紫渐变），确保空列表或纯灰卡片页面上方的玻璃仍能呈现清晰折射、边缘色散与切边高光。

- **三端渲染策略**：
  - **macOS / Android（Impeller）**：Path 1，基于 `ui.ImageFilter.shader` + `BackdropFilter` 零拷贝直连 GLSL，在 paint 阶段按真实 `localToGlobal` 同步物理 rect；
  - **Windows / Linux（Skia）**：Path 2，通过 `LiquidGlassBackdropHost` 共享实时 GPU 背景纹理快照 + 自定义 FragmentShader 实现同等真折射与色散；
  - **无背景宿主 / 降级**：Path 3，高通透半透底色 + 双向镜面环边；高对比度或纯色模式走实体兜底。
- **嵌套 SaveLayer 禁止规则**：
  - 严禁在 `LiquidGlassSurface` 外层包裹 `Opacity`、`FadeTransition` 或 `ScaleTransition`（如播放条随全屏播放页退让只允许 `Transform.translate` 纯位移；队列抽屉玻璃面板只做 `SlideTransition` 纯位移，淡入动画移入玻璃内部内容，避免嵌套 SaveLayer 造成 Impeller 局部坐标 `impellerDesync` 与 `opacity < 1` 整块发灰）；
  - 高频变化的内容（播放条进度 tick、抽屉列表滚动）位于玻璃内部并由 `RepaintBoundary` 隔离，播放进度通过 `PlaybackController.positionListenable` 仅驱动内部进度/时间区局部刷新，避免驱动外层玻璃着色器重复重绘。

## 3. 动效规范（Emil Kowalski 交互原则）

集中定义于 `slim_motion.dart`，严格尊重系统 `MediaQuery.disableAnimationsOf(context)` 无障碍降级：

- **时长克制**：按压与图标微交互 `140–160ms`，页面路由与分段滑块 `230ms`，全屏播放页与队列抽屉展开 `260ms`，退场比入场更快（`180ms`），杜绝拖沓装饰动画；
- **曲线与弹簧**：入场与交互使用强 ease-out（`Cubic(0.23, 1.0, 0.32, 1.0)`）或临界阻尼微弹弹簧（`SlimPressable` 按压缩放 `0.96–0.975` 并弹簧回弹）；
- **覆盖节点**：二级页轻位移淡入/退场、全屏播放页平滑上滑展开与跟手下滑收起/回弹、悬浮队列抽屉滑入滑出、封面首次加载无闪烁淡入、分段胶囊指示器滑动过渡、播放/暂停图标缩放淡变。

## 4. 窗口标题栏与信息架构（桌面与移动同构）

桌面端与移动端统一取消固定导航框架：**去掉桌面左侧边栏，去掉移动端底部 TabBar**，底部仅保留悬浮播放条。

- **桌面端独立窗口标题栏（`DesktopTitleBar`，高 `34px`）**：
  - 独立位于页面顶栏与全屏播放页之上，彻底避免任何页面按钮与 macOS 左上角红绿灯或 Windows 右上角三金刚平齐；
  - **macOS**：承载红绿灯安全区与全宽拖拽/双击最大化；
  - **Windows**：承载全宽拖拽/双击最大化与右侧原生风格最小化/最大化/关闭三金刚；
  - **Android / 非桌面**：高度为 0。
- **页面悬浮顶栏（纳入玻璃背景捕获、可穿透）**：
  - `_TopBar` 置于 `LiquidGlassBackdropHost.overlays` 的 `_LiquidGlassBackdropScope` 内，通过 `Positioned` 悬浮于页面之上；桌面端仍位于独立 `DesktopTitleBar`（`34px`）下方；
  - 页面区域延伸至顶栏下方，滚动内容可从悬浮顶栏玻璃胶囊与标题后方穿过并被实时折射；工作区通过 `MediaQuery.padding.top` 向页面暴露顶栏占位高度（桌面 `58px`；移动端为 `状态栏安全区 + 66px`），各二级页首屏滚动顶部 padding 直接使用 `MediaQuery.paddingOf(context).top + 原有间隙`（独立单页测试中 `padding.top = 0` 保持原布局）；
  - 顶栏标题使用 `IgnorePointer` 透传滚动与点按手势；
  - 左侧：主页标题；进入二级页后切换为返回胶囊（桌面支持 `Esc` 与鼠标侧键返回）；
  - 右侧：轻量更新提示胶囊（使用 `LiquidGlassSurface(variant: pill, elevated: true, useBackdropTexture: true, accentTint: true)` 由玻璃配方原生叠加强调色染色，不叠加实心色块遮罩）、紧凑搜索胶囊（本地拼音 + 网易云联合搜索）与头像/设置按钮；所有顶栏胶囊统一采用 `LiquidGlassPillButton`（真实 `LiquidGlassSurface(variant: pill, elevated: true, useBackdropTexture: true)`）；
  - 全屏播放页展开期间隐藏悬浮顶栏玻璃叠层（`if (!_nowPlayingOpen)`），关闭播放页后顶栏自动恢复正常显示。
- **视觉优先卡片主页**：
  1. **每日推荐横幅卡片**：未登录网易云时自动折叠不留占位；移动端封面（`104px`）与右侧标题、预览及单行胶囊按钮严格等高齐平，桌面端（`116px`）同步保持紧凑比例；
  2. **网易云歌单封面墙**：响应式圆角封面卡片网格，点击进入详情，支持右键 / 长按菜单操作；
  3. **本地音乐（方案 A：紧凑预览 + 专属二级页）**：
     - 首页标题行提供“查看全部”轻量胶囊与刷新操作，紧接可横向滚动的分类胶囊入口（`全部歌曲` / `专辑` / `艺人` / `文件夹` / `本地歌单`，带计数）；
     - 下方仅展示单行横向滑动精选本地专辑封面预览，**严格上限最多 10 项**（超出时尾部附“查看全部”轻卡片），避免首页随曲库增长无限纵向拉长；未授权或未配置目录时保留单行空态引导卡片；
     - 点击分类胶囊或“查看全部”进入专属 **本地曲库二级页（`LocalLibraryRoute`）**，顶部提供胶囊分段切换与轻量搜索/排序，主体采用真虚拟滚动 `CustomScrollView` + `SliverGrid` / `SliverList`，点击任意分组下钻 `CollectionDetailPage`。
- **设置页（紧凑原生分组）**：
  - 桌面端居中限宽（`maxWidth: 720`），移动端短选项（开关、按钮、强调色与胶囊选择器）保持单行左右对齐；
  - 删去解释实现细节的冗长副标题，仅保留简洁标签与有价值的动态状态（登录态、已索引曲目数、缓存占用、版本更新状态）；
  - 本地音乐目录头部操作与目录列表归属同一子区块，不产生多余横线；多档选项（音质、缓存上限）采用胶囊轻弹窗选择器，避免碎片按钮堆砌。

## 5. 底部悬浮播放栏与队列抽屉（对标 Apple Music）

- **全圆角长胶囊形态**：桌面端（高 `60px`，自适应宽 `620–772px` 覆盖常用 `680–780px` 区间）与移动端（高 `58px`，左右外边距 `14px`，动态避让键盘与安全区）统一采用 `BorderRadius.circular(999)` 全圆角长胶囊；
- **玻璃光学参数**：统一使用 `LiquidGlassSurface(variant: bar, elevated: true, useBackdropTexture: true)`，桌面端高 `60px` 水平内边距 `20px`、移动端高 `58px`；边缘折射宽度由 `GlassRecipe.resolveBevel` 自动按新配方（约 `10–11px`）收敛，不再硬编码 30% 过宽斜面；内部叠极轻可读性对比渐变（不遮蔽边缘折射）稳定歌名/时间对比度。玻璃壳体保留在根层，内部播控内容由 `RepaintBoundary` 隔离并通过 `PlaybackController.positionListenable` 局部刷新时间与进度条，播放进度 tick 不触发外层玻璃着色器或整体胶囊重复绘制；
- **去播放键背景圆盘 + 粗实高对比图标**：桌面端与移动端一律不给播放/暂停键加实体底色圆盘，采用大尺寸粗实矢量图标（深色玻璃纯白、浅色玻璃深炭黑），非激活次级开关保持清晰可见对比度；
- **桌面端三段式**：左为播控组，中为圆角封面 + 歌名/歌手 + 纤细进度条，右为红心 + 队列抽屉 + 音量；展开全屏播放页时仅以 `Transform.translate` 退让，不包裹外层 `Opacity`；
- **移动端**：内嵌圆角封面 + 歌名/歌手 + 粗实播放/暂停与下一首 + 贴边纤细进度线，点击展开全屏播放页；
- **悬浮队列抽屉**：采用 `LiquidGlassSurface(variant: panel, elevated: true, useBackdropTexture: true)` 与 `20px` 圆角，边缘折射宽度走 `GlassRecipe` 面板配方（约 `14–16px`）；配合略深的背景遮罩与内部极轻对比渐变（非实心遮挡）提升队列曲目行可读性。玻璃面板本体仅做 `SlideTransition` 纯位移，淡入移置玻璃内部并由 `RepaintBoundary` 隔离，避免外层 `FadeTransition` + `ScaleTransition` 产生嵌套 SaveLayer；全屏播放页展开且队列抽屉打开时保持 `useBackdropTexture: true`，通过 `LiquidGlassBackdropHost.secondaryBackdropKey` 绑定套在 `NowPlayingPage` 外层的 `RepaintBoundary`（不包含抽屉自身）作为次级真实背景捕获源（仅在 `_nowPlayingOpen && _queueOpen` 且播放页已展开时启用，普通打开播放页传 `null` 避免评估未绘制边界），保证 Skia 下抽屉玻璃折射播放页氛围底而不触发空 layer 告警。

## 6. 沉浸全屏播放页（对标 Apple Music）

- **播放页为沉浸无玻璃区**：不放置任何一级液态玻璃组件、胶囊栏或玻璃面板，仅保留封面/歌词/氛围底与轻透纯图标控件；全屏播放页展开期间工作区隐藏顶栏玻璃叠层与底部播放条，关闭后自动恢复。
- **去冗余带字大玻璃按钮**：不渲染“收起”“队列数”等带文字的大胶囊按钮；桌面端在 `DesktopTitleBar` 下方仅保留极克制的纯图标收起按钮，队列按钮以纯图标融入底部辅助行；移动端顶部提供居中极细下滑把手（支持整页跟手下滑收起），底部提供纯图标工具栏；
- **流光氛围背景**：基于当前曲目封面低分平滑模糊生成氛围底图与暗角层次，避免固定径向渐变色带；
- **播控与歌词**：播放键同样无实体大圆盘，采用大号粗实矢量图标与纤细无常驻圆球进度轨；歌词区采用大字号粗体（桌面当前句 `30–34px w800`、非当前句 `24–26px w700`；移动当前句 `24–26px w800`）、紧凑行距与上下边缘 `ShaderMask` 渐隐，支持点击跳句与手势滚动 3 秒恢复自动跟随。

## 7. 验收要求

- 每次界面改动需核对深浅主题、桌面宽/窄窗与移动端竖屏比例，以及未登录 / 空队列 / 长标题 / 大曲库截断边界；
- 渲染折射、触控手势、窗口标题栏、托盘、媒体库权限与系统媒体控制按 macOS / Windows / Android 分别记录实机验证结果。
