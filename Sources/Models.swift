import SwiftUI

enum GlassState: String {
    case on = "已开启"
    case off = "未开启"
    /// 本工具记录为已开启，但核心 inspect 实测配置已被目标 App 写回（目前仅小红书）。
    case rewritten = "已被写回"
    case candidate = "待验证"
    case readOnly = "仅检查"
    case warning = "异常"
}

struct GlassApp: Identifiable {
    let id: String
    let name: String
    let subtitle: String
    let symbol: String
    let tint: Color
    var state: GlassState

    /// 核心模块 ID（IoSBosed 注册表中的 moduleID）。
    var coreID: String {
        switch id {
        case "bilibili": return "bili"
        case "dianping": return "dp"
        default: return id
        }
    }

    /// 是否已接通真实核心（可开关）。上游 v2.2 起 TikTok 恢复写入，
    /// 新增 Facebook / Instagram / YouTube，支持列表全部可操作；
    /// 探索页候选不在此列。
    var isCoreConnected: Bool { Self.supportedIDs.contains(id) }
    var isReadOnlyCheck: Bool { false }
    static let supportedIDs: Set<String> = [
        "wechat", "taobao", "xhs", "weibo", "qq", "bilibili", "dianping",
        "jd", "x", "wecom", "tiktok", "facebook", "instagram", "youtube", "tencentvideo",
    ]

    /// 需显式传给核心的目标包名（哔哩哔哩国内/国际共用模块，缺配置核心会报错）。
    var coreBundleID: String? { id == "bilibili" ? "tv.danmaku.bilianime" : nil }

    /// 小红书开启断网确认弹窗（首页开关 / 批量一键点亮 / 详情页共用同一套话术，
    /// 避免某个入口绕过弹窗联网裸写、配置被服务端同步整表写回）。
    static let xhsConfirmTitle = "请先断网并完全退出小红书"
    static let xhsConfirmMessage = "请确认：已打开飞行模式（或关闭 Wi-Fi 与蜂窝数据），并已从后台彻底划掉小红书。写入后保持断网打开小红书，确认玻璃出现后，先完全退出小红书，再恢复网络；联网状态下开启、或确认后直接恢复网络，服务端同步都可能把配置覆盖回去。"

    /// 详情页顶部警告（各 App 特殊前提，源自上游模块实际行为）。
    var warningText: String {
        switch id {
        case "xhs":
            return "开启前必须断网并完全退出小红书：打开飞行模式（或关 Wi-Fi 与蜂窝数据）并从后台彻底划掉小红书 → 回本页开启 → 保持断网打开小红书确认玻璃出现 → 先完全退出小红书，再恢复网络。联网状态下开启、或确认后直接恢复网络，服务端同步都可能把配置覆盖回去。"
        case "qq":
            return "请先完全退出 QQ，设置后再重新打开。注意：QQ 9.3.95 的液态玻璃需 iOS 27 及以上、非 SE 机型，系统版本不够时写入也不会生效。"
        case "tiktok":
            return "请先完全退出 TikTok，设置后再重新打开。写入按 TikTok 48.3.0 实现，版本差太多可能不生效；先启动一次当前版本 TikTok 再操作。"
        case "instagram":
            return "请先完全退出 Instagram，设置后再重新打开。按账号单独设置：多账号时先在下方选对账号再开关；没找到账号配置时，先登录 Instagram 打开一次首页。"
        case "youtube":
            return "请先完全退出 YouTube，设置后再重新打开。若未生效，先确认已安装并启动过一次当前版本 YouTube。"
        case "tencentvideo":
            return "请谨慎开启：腾讯视频界面适配存在较多问题，导航、首页、播放器等多个页面可能出现布局错乱或功能异常。开启前请完全退出腾讯视频，写入后重新打开才生效；出现异常时关闭开关即可还原。"
        default:
            return "请先完全退出\(name)，设置后再重新打开。目标 App 还在后台时改配置，旧配置会被写回。"
        }
    }

    /// 详情页配置说明（事实性说明，来源为开源核心模块的实际行为）。
    var configDetail: String {
        switch id {
        case "wechat": return "按账号写入微信实验缓存，开启液态玻璃界面（clicfg_ios26_redesign_enabled）与 Duo 搜索样式。首次操作保存原始状态快照到本 App 的 Documents/Backups/WeChat；开启后锁定当前账号缓存防止微信回写，关闭时解锁并优先还原原始设置。"
        case "taobao": return "改写 Documents/orange_storage 下的 TBUIKitConfig 与启动缓存，切换到系统液态玻璃底栏。不区分登录账号；首次写入前完整备份到本 App 的 Documents/Backups/Taobao，关闭时写入默认值，还原恢复备份。"
        case "xhs": return "同时写入配置 JSON 与 MMKV：打开玻璃开关并把本机机型写入折叠机型数组。直板优化版（推荐）保留首页/底栏/消息/我的/直播玻璃，笔记/搜索/视频用直板布局；全局版打开全部已识别开关。写入前核验最近运行版本与配置稳定性，失败自动回滚；不锁定配置文件（锁定会导致小红书无法读写、玻璃失效）。"
        case "weibo": return "按微博 WBAB2 实验表改写：登录时写当前账号的实验配置，未登录写全局配置，打开液态玻璃标签栏开关并清理会使实验失效的版本键。首次操作保存逐文件快照，写入后冻结缓存文件，还原时解冻恢复。"
        case "qq": return "按 QQ 号改写偏好中的液态玻璃开关（qq_liquid_glass_enabled_<uin>），并兼容双写旧版 MMKV 键。首次操作保存原始状态，还原时按账号恢复。"
        case "bilibili": return "改写 dd_core_data.plist 的自适应布局开关并写入本机机型兼容项（国内版）。写入前校验结构，失败自动回滚；备份保存在哔哩哔哩容器内的 dd_core_data.glassbackup.plist。"
        case "dianping": return "定位 Halo 配置，把首页液态玻璃底栏开关 enable_home_liquid_tabbar 改为 true。写入前备份原文件到本 App 的 Documents/Backups/DP，补丁后冻结目标文件，还原时自动解冻。"
        case "jd": return "同时写入主题缓存、灰度文件与偏好导航字典三处配置，开启玻璃导航。开启时锁定灰度文件防京东写回；不区分登录账号。关闭写入关闭值，还原恢复首次保存的原始字段。"
        case "x": return "按 X 12.53 实现：按账号写入七项液态玻璃灰度与兼容字符串，并开放官方高光入口（高光本身默认关闭，可在 X 的「设置和隐私 → 外观」中开启）。每个 X 账号独立，切换账号后请回本页重新检查并补齐设置；写入后重新打开 X 生效。"
        case "wecom": return "企业微信在非折叠屏会强制回退旧外观；本模块写入关闭回退的标记，保留系统原生液态玻璃底栏。首次写入前备份原始配置到本 App 的 Documents/Backups/WeCom；关闭/还原时追加关闭值，保留企业微信后来追加的其他条目。"
        case "tiktok": return "支持 TikTok 全球版与亚太版。按 TikTok 48.3.0 底栏液态玻璃配置写入：在同一个 SQLite 事务内同步 UnifyStorage 的 Libra groupData、abtest 启动快照与 settings 三条记录中的底栏玻璃开关，并同步辅助 chunk 文件；只改目标布尔键，保留其他实验。首次操作保存基线备份，写入后回读校验，失败自动回滚。写入模型移植自 GlassAssistant（GPL-3.0-or-later）。"
        case "facebook": return "按 Facebook 591.0.0 实现：自动识别共享 AppGroup 容器，只合并 mobileconfig 覆盖文件中底栏相关的两个参数（开启写 true、关闭写 false），保留其他灰度参数。首次修改前保存原始覆盖基线到本 App 的 Documents/Backups/Facebook，还原时只还原这两项。作用于当前安装的全部账号；带 Home 键设备仍受 Facebook 自身设备判断限制。写入模型移植自 GlassAssistant（GPL-3.0-or-later）。"
        case "instagram": return "按 Instagram 459.1.0 实现：自动识别共享 AppGroup 容器与各账号配置，只合并底栏样式参数（2 = 系统原生样式，1 = Instagram 自制样式，0 = 关闭），本地覆盖优先于服务端缓存。每个账号单独设置，首次操作前保存该账号基线到本 App 的 Documents/Backups/Instagram，还原时只还原该账号的底栏覆盖。写入模型移植自 GlassAssistant（GPL-3.0-or-later）。"
        case "youtube": return "按 YouTube 21.51.1 实现：定位 ColdConfig 归档，只替换其中两个液态玻璃实验标志（开启 + clear 风格），其余实验与缓存原样保留，不冻结文件。效果作用于播放器控制栏、迷你播放器等毛玻璃组件；首页底部导航是自绘模糊，不在本次范围。首次开启前保存原始标志与归档到本 App 的 Documents/Backups/YouTube，写入后回读校验，失败自动回滚。"
        case "tencentvideo": return "按腾讯视频 9.05.10 实现：写入折叠屏身份覆盖键，让腾讯视频把本机识别为折叠屏 iPhone，启用系统原生液态玻璃底栏（需 iOS 26 及以上）。开启时锁定偏好文件防止被写回，锁定期间腾讯视频其他设置可能无法保存；关闭/还原时解锁并按首次基线恢复原始设置。界面适配存在较多问题，请谨慎开启。"
        default: return ""
        }
    }

    var configNotes: [String] {
        switch id {
        case "wechat": return ["数据位置：微信容器 Library/Caches/<账号哈希>/mmexpt", "实验键：clicfg_ios26_redesign_enabled", "开启后锁定缓存防回写；关闭时解锁并还原"]
        case "xhs": return ["断网开启、断网启动确认玻璃后，先完全退出小红书再恢复网络", "配置被服务端同步写回后状态会显示“已被写回”，断网重新开启即可", "小红书升级后先打开一次新版并完全退出再写入", "更改模式后，关闭再开启才会生效"]
        case "qq": return ["按 QQ 号分别设置，换号后需重新检查", "QQ 9.3.95 需 iOS 27 及以上、非 SE 机型"]
        case "x": return ["按 X 12.53 七项灰度设置，各账号单独设置，切换账号后请重新检查", "官方高光入口已开放，默认关闭，在 X 设置和隐私 → 外观中开启"]
        case "bilibili": return ["仅国内版；与国际版配置互相独立", "开启后完全退出再重新打开生效"]
        case "tiktok": return ["支持全球版与亚太版，按 48.3.0 实现，版本差太多可能不生效", "首次操作保存基线，失败自动回滚", "操作前完全退出 TikTok，操作后重新打开"]
        case "facebook": return ["作用于当前安装的全部账号", "只改底栏两个参数，保留其他灰度", "带 Home 键设备仍受 Facebook 设备判断限制"]
        case "instagram": return ["按账号单独设置，多账号先选对账号", "样式：系统原生（默认）或 Instagram 自制，改样式后关闭再开启生效", "没找到账号配置时先登录并打开一次首页"]
        case "youtube": return ["作用于播放器控制栏等毛玻璃组件，首页底栏不在范围", "不冻结文件，配置被写回时重新开启即可", "未生效时先启动一次当前版本 YouTube 再操作"]
        case "tencentvideo": return ["界面适配问题较多，多个页面可能布局或功能异常，请谨慎开启", "需 iOS 26 及以上，按腾讯视频 9.05.10 适配", "开启时锁定偏好文件，期间其他设置可能无法保存；关闭/还原自动解锁", "出现异常时关闭开关即可还原"]
        default: return ["关闭时优先恢复原始设置", "操作前完全退出目标 App，操作后重新打开"]
        }
    }
}

extension GlassApp {
    static let supported: [GlassApp] = [
        .init(id: "wechat",  name: "微信",     subtitle: "玻璃底栏 · 搜索", symbol: "message.fill",        tint: .green,  state: .off),
        .init(id: "taobao",  name: "淘宝",     subtitle: "系统玻璃底栏",   symbol: "bag.fill",            tint: .orange, state: .off),
        .init(id: "xhs",     name: "小红书",   subtitle: "直板优化版",     symbol: "book.fill",           tint: .red,    state: .off),
        .init(id: "weibo",   name: "微博",     subtitle: "玻璃标签栏",     symbol: "eye.fill",            tint: .yellow, state: .off),
        .init(id: "qq",      name: "QQ",       subtitle: "按账号设置",     symbol: "bubble.left.fill",    tint: .blue,   state: .off),
        .init(id: "bilibili",name: "哔哩哔哩", subtitle: "自适应玻璃底栏", symbol: "play.rectangle.fill", tint: .pink,   state: .off),
        .init(id: "dianping",name: "大众点评", subtitle: "首页玻璃底栏",   symbol: "star.fill",           tint: .orange, state: .off),
        .init(id: "jd",      name: "京东",     subtitle: "主题与导航栏",   symbol: "cart.fill",           tint: .red,    state: .off),
        .init(id: "x",       name: "X",        subtitle: "按账号设置",     symbol: "at",                  tint: .gray,   state: .off),
        .init(id: "wecom",   name: "企业微信", subtitle: "原生玻璃底栏",   symbol: "briefcase.fill",      tint: .teal,   state: .off),
        .init(id: "tiktok",  name: "TikTok",   subtitle: "玻璃底栏",       symbol: "music.note",          tint: .purple, state: .off),
        .init(id: "facebook",name: "Facebook", subtitle: "浮动玻璃底栏",   symbol: "f.circle.fill",       tint: .blue,   state: .off),
        .init(id: "instagram",name: "Instagram",subtitle: "按账号设置",    symbol: "camera.fill",         tint: .pink,   state: .off),
        .init(id: "youtube", name: "YouTube",  subtitle: "播放器毛玻璃",   symbol: "play.rectangle.fill", tint: .red,    state: .off),
        .init(id: "tencentvideo", name: "腾讯视频", subtitle: "原生玻璃底栏 · 谨慎开启", symbol: "tv.fill", tint: .blue, state: .off),
    ]

    // 探索页只放待验证可解锁的候选（2026-12-21 核查）：QQ 音乐官方已适配直板
    // （App 内手动开液态玻璃模式）、酷狗音乐官方局部适配（液态玻璃播放器/小组件），
    // 两者移出候选；美团仅 Duo 适配、无隐藏开关证据、无上游模块，排首位优先验证。
    static let candidates: [GlassApp] = [
        .init(id: "meituan", name: "美团",       subtitle: "Duo 已适配 · 优先验证", symbol: "fork.knife",   tint: .yellow, state: .candidate),
        .init(id: "netease", name: "网易云音乐", subtitle: "Duo 已适配 · 待验证", symbol: "cloud.fill",   tint: .red,    state: .candidate),
        .init(id: "dingtalk",name: "钉钉",       subtitle: "深度适配 · 第二档",   symbol: "bell.fill",    tint: .blue,   state: .candidate),
        .init(id: "feishu",  name: "飞书",       subtitle: "深度适配 · 第二档",   symbol: "paperplane.fill", tint: .teal, state: .candidate),
        .init(id: "wps",     name: "WPS",        subtitle: "深度适配 · 第二档",   symbol: "doc.fill",     tint: .red,    state: .candidate),
        .init(id: "fliggy",  name: "飞猪",       subtitle: "首批适配 · 第二档",   symbol: "airplane",     tint: .orange, state: .candidate),
    ]
}
