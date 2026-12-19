import SwiftUI

enum GlassState: String {
    case on = "已开启"
    case off = "未开启"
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

    /// 是否已接通真实核心。当前仅微信完成整链路验证接入，
    /// 其余 App 核心代码已在包内但界面未逐个接通，开关禁用并标注“核心接入中”。
    var isCoreConnected: Bool { id == "wechat" }

    /// 详情页配置说明（事实性说明，来源为开源核心模块的实际行为）。
    var configDetail: String {
        switch id {
        case "wechat":
            return "按账号写入微信实验缓存，开启液态玻璃界面（clicfg_ios26_redesign_enabled）与 Duo 搜索样式。首次操作保存原始状态快照到本 App 的 Documents/Backups/WeChat；开启后锁定当前账号缓存防止微信回写，关闭时解锁并优先还原原始设置。"
        default:
            return "该 App 的核心模块已包含在包内，界面接入与真机验证进行中，暂不开放开关。"
        }
    }

    var configNotes: [String] {
        switch id {
        case "wechat":
            return ["数据位置：微信容器 Library/Caches/<账号哈希>/mmexpt（exptappkey.cache / exptappitem.cache）",
                    "实验键：clicfg_ios26_redesign_enabled（液态玻璃界面）",
                    "开启后锁定缓存防回写；关闭时解锁并还原原始值",
                    "请先完全退出微信（上滑结束进程）后再操作，设置后重新打开。"]
        default:
            return []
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

    static let candidates: [GlassApp] = [
        .init(id: "qqmusic", name: "QQ 音乐",    subtitle: "Duo 已适配 · 待验证", symbol: "music.note",   tint: .green,  state: .candidate),
        .init(id: "netease", name: "网易云音乐", subtitle: "Duo 已适配 · 待验证", symbol: "cloud.fill",   tint: .red,    state: .candidate),
        .init(id: "kugou",   name: "酷狗音乐",   subtitle: "Duo 已适配 · 待验证", symbol: "headphones",   tint: .blue,   state: .candidate),
        .init(id: "tencentvideo", name: "腾讯视频", subtitle: "导航层已重做 · 待验证", symbol: "tv.fill", tint: .blue, state: .candidate),
        .init(id: "meituan", name: "美团",       subtitle: "Duo 已优化 · 待验证", symbol: "fork.knife",   tint: .yellow, state: .candidate),
        .init(id: "dingtalk",name: "钉钉",       subtitle: "深度适配 · 第二档",   symbol: "bell.fill",    tint: .blue,   state: .candidate),
        .init(id: "feishu",  name: "飞书",       subtitle: "深度适配 · 第二档",   symbol: "paperplane.fill", tint: .teal, state: .candidate),
        .init(id: "wps",     name: "WPS",        subtitle: "深度适配 · 第二档",   symbol: "doc.fill",     tint: .red,    state: .candidate),
        .init(id: "fliggy",  name: "飞猪",       subtitle: "首批适配 · 第二档",   symbol: "airplane",     tint: .orange, state: .candidate),
    ]
}
