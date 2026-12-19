import SwiftUI

enum GlassState: String {
    case on = "已开启"
    case off = "未开启"
    case candidate = "待验证"
    case readOnly = "仅检查"
}

struct GlassApp: Identifiable {
    let id: String
    let name: String
    let subtitle: String
    let symbol: String
    let tint: Color
    var state: GlassState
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
