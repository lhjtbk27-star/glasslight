# 大玻璃 BigGlass

给直板 iPhone 的液态玻璃开关。设计目标只有一个：比现有同类工具明显好看，
工具本身完整适配 Liquid Glass。

## 设计原则

- 背景先行：极光渐变垫底并延伸到导航栏之下，玻璃才有东西可折射。
- 玻璃只用在导航与控件层（标签栏、悬浮批量按钮、状态胶囊），
  内容卡片用柔和的半透明实色，不堆毛玻璃。
- 首页只讲一件事：已点亮数量 + App 卡片网格 + 一键点亮。
- 自查、日志、备份收进「安全」页，只给红黄绿状态，不让用户读说明书。
- 深浅色、动态字体、降低透明度均跟随系统。

## 结构

- `Sources/GlasslightApp.swift` — 入口，TabView（系统自动玻璃标签栏）
- `Sources/Models.swift` — App 模块模型与候选名单
- `Sources/Engine.swift` — 状态层：经 IoSBosed 注册表分发核心动作
  （inspect/enable/disable/restore）；当前微信已接通真实核心，
  其余 App 标注“核心接入中”并禁用开关
- `Sources/ModuleDetailView.swift` — App 详情页：警告、开关、检查状态、
  操作结果、配置说明、操作日志
- `Sources/Core/ObjC/` — GPL-3.0 开源核心（GlassForSlabs，含 IoSBosed、
  hotd0g、worse_query 及各上游），经 `Glasslight-Bridging-Header.h` 桥接；
  许可证见根目录 `LICENSE` 与包内 `Resources/LICENSE`、
  `Resources/OpenSourceNotice.txt`。免费开源，禁止倒卖与付费代装
- `Sources/HomeView.swift` — 大玻璃首页
- `Sources/ExploreView.swift` — 探索：待验证候选 App
- `Sources/SafetyView.swift` — 设置：通道状态、备份状态（开启备份锁定，关开关还原解锁）、须知、关于
- `Sources/Theme.swift` — 极光背景与卡片样式

## 构建

需要 macOS + Xcode 26/27（iOS 26+ SDK），部署目标 iOS 26.0。
本机为 Linux，无 Xcode；构建走 GitHub Actions macOS runner 产出未签名 IPA，
再由用户用企业签安装到 iPhone 17 实测。

## 候选 App（待真机验证底栏是否为实色）

优先验证：美团（12.70 起适配 iPhone Duo，无现成核心模块）、网易云音乐、腾讯视频
第二档：钉钉、飞书、WPS、飞猪（均已深度适配 Duo，待逆向隐藏开关）
已排除：高德地图、携程、支付宝、QQ 音乐（官方液态玻璃模式，App 内手动开启）；酷狗音乐（官方局部适配）；抖音、拼多多、夸克、知乎（暂无现成界面可开）

## v0.3.1（2026-12-21）
小红书：断网确认覆盖首页开关/批量/详情页全部入口；配置被服务端写回时显示“已被写回”并可直接断网重开（上游同款实现亦无法锁文件防回写，锁 MMKV 会导致加载失败）。探索页候选按 2026-12-21 核查更新。

<!-- build retrigger 2026-12-22: macOS runner queue timeout on #25-#28 -->

<!-- build retrigger 2: #29 also queue-timed-out -->

<!-- build retrigger 3: #30 also queue-timed-out -->

<!-- build retrigger 4: #31 also queue-timed-out -->

<!-- build retrigger 5: 2026-12-22 03:38 CST, ui-32..ui-40 still 404 -->

<!-- build retrigger 6: 2026-12-22 04:38 CST, ui-32..ui-40 still 404 -->

<!-- build retrigger 7: 2026-12-22 05:38 CST, ui-32..ui-40 still 404 -->

<!-- build retrigger 8: 2026-12-22 06:38 CST, ui-32..ui-40 still 404 -->

<!-- build retrigger 9: 2026-12-22 07:38 CST, ui-32..ui-42 still 404 -->

<!-- build retrigger 10: 2026-12-22 08:38 CST, ui-32..ui-40 still 404 -->

<!-- build retrigger 11: 2026-12-22 08:46 CST -->

<!-- retrigger build v0.4.0 -->
<!-- retrigger 2 -->
<!-- retrigger 3 -->

<!-- retrigger 4: 2026-12-23 19:38 CST, ui-39..ui-45 still 404, v0.4.0 -->

<!-- retrigger 5: 2026-12-23 v0.4.1 build queue timeout -->

<!-- retrigger 6: 2026-12-23 21:38 CST, ui-43..ui-60 still 404, v0.4.1 -->

<!-- retrigger 7: 2026-12-23 22:38 CST, ui-43..ui-55 still 404, v0.4.1 -->

<!-- retrigger 8: 2026-12-23 23:38 CST, ui-43..ui-60 still 404, v0.4.1 -->

<!-- retrigger 9: 2026-12-24 05:38 CST, ui-43..ui-55 still 404, v0.4.1 -->

<!-- retrigger 10: 2026-12-24 10:04 CST, ui-43..ui-55 still 404, v0.4.1 -->
