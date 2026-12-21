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

    /// 是否已接通真实核心（可开关）。TikTok 上游仅只读检查，不写入。
    var isCoreConnected: Bool { id != "tiktok" }
    var isReadOnlyCheck: Bool { id == "tiktok" }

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
            return "TikTok 当前仅只读检查，不写入任何配置。请先启动一次 TikTok，再完全退出，回来点“检查当前状态”。"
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
        case "x": return "按 X 的 feature switch 读取链改写当前账号的 override 配置，开启液态玻璃主开关（不启用子开关）。每个 X 账号独立，切换账号后请重新检查；写入后重新打开 X 生效。"
        case "wecom": return "企业微信在非折叠屏会强制回退旧外观；本模块写入关闭回退的标记，保留系统原生液态玻璃底栏。首次写入前备份原始配置到本 App 的 Documents/Backups/WeCom；关闭/还原时追加关闭值，保留企业微信后来追加的其他条目。"
        case "tiktok": return "按 TikTok 底栏液态玻璃设置键进行只读检查，定位配置位置并报告当前状态。当前版本不写入 TikTok 配置、不改动任何目标文件。"
        default: return ""
        }
    }

    var configNotes: [String] {
        switch id {
        case "wechat": return ["数据位置：微信容器 Library/Caches/<账号哈希>/mmexpt", "实验键：clicfg_ios26_redesign_enabled", "开启后锁定缓存防回写；关闭时解锁并还原"]
        case "xhs": return ["断网开启、断网启动确认玻璃后，先完全退出小红书再恢复网络", "配置被服务端同步写回后状态会显示“已被写回”，断网重新开启即可", "小红书升级后先打开一次新版并完全退出再写入", "更改模式后，关闭再开启才会生效"]
        case "qq": return ["按 QQ 号分别设置，换号后需重新检查", "QQ 9.3.95 需 iOS 27 及以上、非 SE 机型"]
        case "x": return ["各账号单独设置，切换账号后请重新检查"]
        case "bilibili": return ["仅国内版；与国际版配置互相独立", "开启后完全退出再重新打开生效"]
        case "tiktok": return ["仅只读检查，不写入任何文件", "未找到配置时先启动 TikTok 再检查"]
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
        .init(id: "tiktok",  name: "TikTok",   subtitle: "当前仅检查",     symbol: "music.note",          tint: .purple, state: .readOnly),
    ]

    // 探索页只放待验证可解锁的候选（2026-12-21 核查）：QQ 音乐官方已适配直板
    // （App 内手动开液态玻璃模式）、酷狗音乐官方局部适配（液态玻璃播放器/小组件），
    // 两者移出候选；美团仅 Duo 适配、无隐藏开关证据、无上游模块，排首位优先验证。
    static let candidates: [GlassApp] = [
        .init(id: "meituan", name: "美团",       subtitle: "Duo 已适配 · 优先验证", symbol: "fork.knife",   tint: .yellow, state: .candidate),
        .init(id: "netease", name: "网易云音乐", subtitle: "Duo 已适配 · 待验证", symbol: "cloud.fill",   tint: .red,    state: .candidate),
        .init(id: "tencentvideo", name: "腾讯视频", subtitle: "导航层已重做 · 待验证", symbol: "tv.fill", tint: .blue, state: .candidate),
        .init(id: "dingtalk",name: "钉钉",       subtitle: "深度适配 · 第二档",   symbol: "bell.fill",    tint: .blue,   state: .candidate),
        .init(id: "feishu",  name: "飞书",       subtitle: "深度适配 · 第二档",   symbol: "paperplane.fill", tint: .teal, state: .candidate),
        .init(id: "wps",     name: "WPS",        subtitle: "深度适配 · 第二档",   symbol: "doc.fill",     tint: .red,    state: .candidate),
        .init(id: "fliggy",  name: "飞猪",       subtitle: "首批适配 · 第二档",   symbol: "airplane",     tint: .orange, state: .candidate),
    ]
}
