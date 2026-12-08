# v3 液态玻璃基础层（`lib/ui/`）

按 `design/streambox-v3/` 设计稿实现的公共组件。页面只用这里的令牌和组件，
不再使用 `core/theme/` 里的旧 Netflix 令牌（`AppColors`、`AppTypography`、
`AppSpacing`、`AppRadius`）和红色焦点样式。

## 画布与坐标

- 应用根部 `SbRoot`（`root.dart`）把整个界面画在 **1920×1080 设计像素** 的画布上
  再缩放（`DesignCanvas`）。页面里所有尺寸直接写设计稿里的像素值
  （按钮 72 高、正文 24、安全区左右 96 / 上下 54、内容左边距 120）。
- 电脑窗口不是 16:9 时画布在一个方向上更大，页面用弹性布局吃掉多出来的部分。
- 手机上画布宽度只有 700–1200：`context.design.compact`（宽 < 1280）为真时改用
  单列 / 紧凑布局，但仍然是同一套组件。
- 页面背景透明，**不要**给 Scaffold 设背景色；舞台背景由 `SbRoot` 画在所有页面下面。

## 令牌（`tokens.dart`）

- `SbColors`：`text / text2 / text3`、`ink`（亮玻璃上的深色字）、状态色
  `ok / warn / bad / live`。**没有品牌强调色**，焦点用白色点亮。
- `SbText`：`display`(112) `detailTitle`(120) `liveTitle`(84) `pageTitle`(64)
  `h1`(40) `h2`(36) `h3`(34) `rowTitle`(27) `body`(24) `label`(24/600)
  `button`(25/600) `sub`(22) `meta`(23) `tiny`(19)。10 英尺最小字号 19。
- `SbMotion`：`focus` 200ms、`fast` 160ms、`page` 400ms、`layer` 380ms；曲线
  `ease` `spring` `expoOut` `expoIn` `expoInOut` `backOut`。
- `SbSize`：画布、安全区、按钮、卡片尺寸（海报 212×318、网格 200×300、横版
  420×236）、行高 84 等。

## 外观（`appearance.dart`）

- `appearanceProvider`：玻璃材质（清透/标准/磨砂）、界面效果（自动/完整/均衡/流畅）、
  减少动态效果。设置页 › 外观 用 `AppearanceNotifier.setGlass/setFx/setReduceMotion`。
- 组件里读 `context.sbFx`（实际档位）、`context.sbReduceMotion`、
  `context.sbDur(duration)`（减少动态效果时为 0）。

## 玻璃（`glass.dart`）

`Glass(radius:, dark:, lit:, over:, padding:, width:, height:, alignment:, child:)`

- 固定了 `height`（或宽高）的玻璃，内容默认在**左上角**；要居中传 `alignment`，
  或在里面包 `Center(widthFactor: 1, ...)`（宽度仍贴合内容）。

- 玻璃只用于控制层（按钮、面板、导航、标签），**内容（海报、列表大面积）不加玻璃**。
- `over`：玻璃身后是什么 —— `GlassOver.backdrop`（舞台背景，默认）、`content`
  （页面内容上的浮层 / 卡片标签）、`video`（播放器控件，永远不模糊视频）。
- `dark: true` 大面积面板（详情右栏、设置窗口、浮层）。`lit: true` 点亮（白玻璃）。

## 舞台背景（`backdrop.dart`）

- 背景跟着焦点走：`ref.read(stageBackdropProvider.notifier).show(BackdropSpec(url:, title:, year:))`，
  快速移动时内部有 150ms 防抖。进入页面时可传 `instant: true`。
- 每个路由的背景模式由 `SbRoot.modeFor(path)` 自动切换（首页/直播/详情 crisp，
  片库/搜索/我的/设置 soft，播放器 none）；页面一般不需要自己 `setMode`。
- `url` 为空时会按片名查封面，查不到用片名颜色渐变。

## 焦点与按键（`focus.dart`、`widgets/tv_focus.dart`）

- 所有可聚焦元素用 `TvFocusable`（或下面的控件，它们内部就是 `TvFocusable`）：
  OK **松开时**激活；长按 OK → `onLongActivate ?? onMenu`；菜单键 → `onMenu`；
  播放键 → `onPlay`；鼠标悬停聚焦、点击激活、右键菜单。
- 方向键：左右键只在同一行里移动（`SbTraversalPolicy`），移动不了时元素回弹
  （不是毫无反应）。需要跨区域横向移动（侧栏 ↔ 内容）时用 `SbFocusRegion(name:)`
  标出区域。一级页面最上面一行按上键会自动进入顶部导航。
- 根部统一处理：返回键（Esc / 返回 / 退格 / 手柄 B）走路由返回；没人处理的菜单键
  回弹并提示；没人处理的播放键回弹。页面需要拦截返回键时用 `BackButtonListener`
  或 `PopScope`（先检查自己的路由 `ModalRoute.of(context)?.isCurrent`）。
- `SbKeys`：`isOk / isBack / isMenu / isPlayPause / isVoice / isChannelUp/Down /
  isNextTrack / isPrevTrack / digit() / direction()`。电脑键盘上页面没用掉的 M / P 在根部
  当菜单键 / 播放键（输入框里打字、按着修饰键时不算）。
- 语音键 / 搜索键（`isVoice`）：搜索页自己处理（打开系统语音识别）；其他一级页面上
  （没有推入的页面和浮层）在根部跳到 `/search` 并带 `{'voice': n}` 开始识别，需要给
  `SbRoot` 传 `router`。播放、详情和浮层里不处理。
- 鼠标：焦点跟着鼠标走，但只在鼠标真的移动时（`SbPointerFocus`）；内容在静止的
  指针下滚过不会抢焦点。鼠标带来的焦点不触发最小滚动（`SbPointerFocus.active`）。
- `SbFocusMotion.recent` / `recentFrom`：刚刚（150ms 内）方向键移动的方向和出发节点，
  用来做「从别处进来时落在已选项上」这类分组记忆（`SbSegmented` 已内置）。
- 页面持有的 `FocusNode` 在组件卸载后 `context` 不会变成 null，判断能不能用要用
  `sbNodeAlive(node)`，不要只看 `node.context != null`。
- 焦点明显区别于选中：焦点 = 白色点亮 + 放大；选中 = 暗底 + 细白边（`SbColors.selFill`
  `selRing`）+ 小圆点。

## 控件（`controls.dart`）

- `SbButton(label:, icon:, primary:, onPressed:, onMenu:, ...)` 72 高胶囊按钮，聚焦点亮放大 1.07。
- `SbRoundButton(icon:, onPressed:, size: 72|56, active:)` 圆形图标按钮。
- `SbChip(label:, on:, onPressed:)` 56 高标签（分类、关键词）。
- `SbFocusRow(builder: (ctx, focused) => ..., onPressed:, selected:, minHeight: 84)` 通用可聚焦行，
  聚焦时白底深字。`SbOptionRow`（图标 + 标题 + 副标题 + 选中勾）用在浮层菜单；
  `SbSettingRow`（标题 + 副标题 + 右侧值 / 开关）用在设置页。
- `SbSwitch(value:)`、`SbValueTrailing(value)`、`SbDot(tone:, pulse:)` 状态点、
  `SbKbd` 按键帽、`SbKeyHints([('OK','选择'), ...])` 按键提示。
- `SbSegmented<T>(options:, selected:, onSelected:, labelOf:)` 分段控件（液态透镜、
  停留 400ms 切换）。用方向键从别处进来时焦点落在已选项上；选项按值保存焦点，
  列表变化不会丢焦点。放不下时传 `scrollable: true`（父级宽度必须有界）。
  `iconOf` 在文字前加小图标，`markOf` 在文字后加小圆点（比如「正在使用」，和选中无关）。
  `SbMiniSeg` 只读小分段。

## 卡片（`cards.dart`）

- `SbPosterCard.poster(title:, imageUrl:, subtitle:, onPressed:, onMenu:, onPlay:, caption:)`
  212×318（网格传 `width: 200, height: 300`，相似内容 150×225）。
- `SbPosterCard.wide(title:, imageUrl:, progress:, progressLabel:)` 420×236 继续观看。
- 卡片聚焦：上浮放大 1.1、白描边 + 暗边、扫光；激活时自动记录位置，推入
  `/detail` `/aggregate-detail` `/player` 时海报从卡片放大成整屏（`launch.dart`）。
- `SbProgressBar(value:)`、`SbSkeletonCard()` 骨架卡片。

## 布局（`layout.dart`）

- `SbTrack(itemCount:, itemBuilder:, height:)` 横向轨道：左右留 120 安全边距，焦点到边缘时最小滚动。
- `SbRevealOnFocus(child:)` / `sbReveal(context)`：竖向最小滚动（上 60 / 下 90 边距）。
  用它时把卡片 / 行的 `ensureVisible` 关掉（默认会滚到正中）。
- `SbFitTitle(text, style:, minSize:)` 片名一行放不下先缩小，太小就两行。
- `SbStateView(icon:, title:, text:, actions: [SbStateAction(...)], alignment:)` 空 / 出错状态
  （默认居中，放在内容区上方用 `Alignment.topCenter`）。
- `SbPageHeader(title:, note:, trailing:)` 页面标题行。

## 浮层与提示（`overlays.dart`）

- `showSbSheet(context, from:, width:, builder:)` 面板：从触发按钮放大出来，
  返回键关闭；在面板里再打开的面板叠在上面，返回只退一层。
  `SbSheetHeader(title:, lead:)`、`SbOptionList(children:)`。
- `showSbDrawer(context, builder:)` 右侧抽屉（播放器里的选集、倍速等），`SbDrawerHeader`。
- `closeSbLayers(context)` 选中后关闭整个浮层栈。
- `showSbQuickMenu(...)` 快捷菜单；`showSbConfirm(...)` 确认面板（返回 bool）。
- `SbToast.show('已加入收藏', icon:, tone: SbTone.ok)` 顶部 Toast（替代 SnackBar）。

## 一级页面外壳（`shell.dart`、`nav.dart`）

- 首页、片库、直播、我的、搜索、设置在 `SbShell` 里，顶部是玻璃水滴导航；
  分区之间用 `context.go(path)`，详情页、播放器等用 `context.push`。
- 返回键：页面内 → 回到顶部（焦点到导航）→ 回首页 → 再按一次退出。
- 一级页面可用 `SbShellScope.maybeOf(context)` 拿 `toTop`（回到顶部时触发，
  页面把滚动位置复位）。页面内容从 `top: 150` 开始（导航在 54–130）。
  手机上导航和页面内容整体下移到状态栏下面：一级页面的内容起点用
  `context.sbPageTop`（不要直接写 `SbSize.pageTop`），推入的页面顶部留白至少
  `context.sbStatusBar + 24`（`design_canvas.dart`）。电视、电脑上两者不变。
- `SbShellScope.maybeOf(context)?.setEntry(focusNode)`：焦点在导航上按下键时落在
  这个节点上（搜索页 = 键盘的 A，设置页 = 当前分区，首页 = 主推区「播放」）；
  不登记就按位置找最近的。页面 dispose 时 `setEntry(null)`。
  登记时先判断 `shell.section` 是不是本页的分区：切走时旧页面还在淡出，也会收到
  带着新分区的外壳，不判断就会占掉新分区的入口。
- 页面里还没有真正的焦点（启动时还在加载、焦点停在路由作用域上）时按方向键，
  由 `SbFocusEscape.onNoFocus` 交给外壳：下键先试页面入口，其余去导航。页面的
  autofocus 要用 `sbPageMayAutofocus(context)` 在控件第一次出现时判断一次，
  焦点已经在导航上就不要再抢。
- 外壳给页面区域包了一层自己的 `FocusScope`（`shell-pages`）：页面路由推入、
  旧页面淡出结束时 Flutter 会 `setFirstFocus`，有这一层才不会把导航上的焦点抢走。

## 页面级按键（`page_keys.dart`）

`SbPageKeys(onMenu:, onPlay:, child:)`：焦点所在元素自己不处理菜单键 / 播放键时，
交给整页（片库：排序与筛选；我的：清空记录）。返回 false 表示没有可做的操作。
`sbPageHasNoFocus()`：当前路由里还没有焦点（刚推入、原来的焦点被移除）。
导航上停留 / OK 切换分区、焦点还没回到导航时（`sbNavClaimsFocus`）它返回 false：
切换后焦点要留在导航上，页面别在这时抢初始焦点。

## 片子公共动作（`features/shared/title_actions.dart`）

`openTitle`（详情）、`playTitle`（直接播放 / 续播）、`showTitleMenu`（快捷菜单：
播放 / 查看详情 / 收藏 / 从继续观看移除）、`toggleFavorite`、`dropProgress`、
`progressLabel`。所有片子卡片统一：OK → 详情，播放键 → 播放，长按 OK / 菜单键 → 快捷菜单。

## 测试（`test/support/sb_harness.dart`）

- `useTvScreen(tester)` 1920×1080；`sbTestApp(home:)` / `sbTestApp(router:)` 带 `SbRoot`
  （手机布局传 `mobile: true`）；`sbTestOverrides()`（不查封面、效果固定「均衡」）。
- go_router 里 push 出来的页面不会改 `currentConfiguration.uri`；测试里判断最上层页面用
  `currentConfiguration.last.matchedLocation`。
- 看实际效果：`await loadSbFonts();` 后
  `await expectLater(find.byType(MaterialApp), matchesGoldenFile('<绝对路径>.png'))`，
  用 `flutter test <文件> --update-goldens` 生成截图再查看。截图测试只用于自查，不要提交。

## 容易踩的坑

- Stack / Column 里**条件插入**的同类型子项（比如异步出现的 `Positioned`）要给兄弟
  节点加 key，否则 Flutter 会把后面兄弟的 element 挪过去，整块重建、滚动位置和焦点
  状态都会丢。
- 动画包装组件结束时不要改成直接返回 `child`：结构一变整个子树重建。
- `AnimatedDefaultTextStyle` 会**替换**外层默认样式（丢字体），要先
  `DefaultTextStyle.of(context).style.merge(...)`。
- 带弹簧回弹曲线的动画不要用在 `BoxShadow` 上（模糊半径会变成负数而断言失败），
  弹簧只用在位移 / 缩放上。
- 按外观档位（完整 / 均衡 / 流畅）切换实现时，**包在内容外面的组件类型不能变**
  （比如一档用 `DecoratedBox`、另一档用 `AnimatedContainer`），否则用户在设置里换档时
  里面的整棵子树重建、焦点丢失。改用同一种组件、只换参数（`test/glass_test.dart`）。
- `showSbSheet` 的 `width` 是上限：手机画布窄时自动收窄到左右各留 32。
