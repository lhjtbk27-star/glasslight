import Foundation
import UIKit

/// 一次核心操作的可见结果（详情页结果卡）。
struct OperationOutcome: Identifiable, Equatable {
    let id = UUID()
    let ok: Bool
    let message: String
    let date: Date
}

/// 沙盒连接状态：未检测 / 检测中 / 已连接 / 未连接。
/// 只由核心 probeSandboxStatus 探测（或成功的操作）驱动，不预设“已连接”。
enum SandboxState { case unknown, probing, connected, disconnected }

/// hotd0g 前置实测（核心 hotd0gPrereqStatus）：VoiceShortcuts 服务与 iCloud 云盘载体。
struct SandboxPrereq: Equatable {
    var xpcOK: Bool?
    var carrierOK: Bool?
    var error: String = ""
}

/// 大玻璃状态层。
///
/// 真实核心为 GPL-3.0 开源项目 GlassForSlabs 的 ObjC 模块
/// （Sources/Core/ObjC，含 IoSBosed 分发框架），经桥接头暴露给 Swift。
/// 全部 App 已接通真实核心（上游 v2.2：TikTok 恢复写入，
/// 新增 Facebook / Instagram / YouTube）。
///
/// 开关语义与核心一致：开启时备份原始配置并锁定缓存防回写；
/// 关闭时优先 restore 还原原始设置并解锁，restore 失败且模块支持时再 disable。
@MainActor
final class GlassStore: ObservableObject {
    @Published var apps: [GlassApp] = GlassApp.supported
    @Published var sandboxState: SandboxState = .unknown
    @Published var sandboxPrereq = SandboxPrereq()
    /// 最近一次成功授权通道（hotd0g-photos / hotd0g-fid / worse_query / none）。
    @Published var sandboxLastRoute: String = "none"
    @Published var sandboxProbeDetail: String = ""
    /// 利用链选择：false = hotd0g 优先（worse_query 回退），true = 仅 worse_query。
    @Published var preferWorseQuery: Bool =
        UserDefaults.standard.bool(forKey: "ZBPreferWorseQuery")
    @Published var busyIDs: Set<String> = []
    @Published var outcomes: [String: OperationOutcome] = [:]
    @Published var logs: [String: String] = [:]
    /// 本机 Documents/Backups 下确有备份的 App（按真实落盘检测，不靠开关状态推测）。
    @Published var backupIDs: Set<String> = []
    /// 小红书开启模式：1 = 直板优化版（推荐），0 = 全局版。与上游详情页默认值一致。
    @Published var xhsMode: Int = UserDefaults.standard.object(forKey: "BGXHSMode") as? Int ?? 1 {
        didSet { UserDefaults.standard.set(xhsMode, forKey: "BGXHSMode") }
    }
    /// Instagram 底栏样式：0 = 系统原生样式（核心 variant 0，默认），1 = Instagram 自制样式。
    @Published var igStyle: Int = UserDefaults.standard.object(forKey: "BGIGStyle") as? Int ?? 0 {
        didSet { UserDefaults.standard.set(igStyle, forKey: "BGIGStyle") }
    }
    /// 最近一次检查返回的模块信息（Instagram 账号列表等）。
    @Published var moduleInfo: [String: [String: Any]] = [:]

    init() {
        // 开关回显缓存（与核心约定键一致）；真实状态以详情页检查结果为准。
        for i in apps.indices where apps[i].isCoreConnected {
            if UserDefaults.standard.bool(forKey: "ZBEnabled_\(apps[i].coreID)") {
                apps[i].state = .on
            }
        }
        refreshBackups()
        // 旧容器备份迁移可能触发容器发现，放后台，不阻塞首帧。
        DispatchQueue.global(qos: .utility).async {
            ZBMigrateLegacyBackups()
        }
    }

    var litCount: Int { apps.filter { $0.state == .on }.count }

    /// 可批量操作的 App：仅已接真实核心的。
    var operable: [GlassApp] { apps.filter { $0.isCoreConnected } }

    func app(id: String) -> GlassApp? { apps.first { $0.id == id } }

    // MARK: - 核心分发

    private enum CoreAction {
        case inspect, enable, disable, restore
        var isb: ISBAction {
            switch self {
            case .inspect: return .inspect
            case .enable: return .enable
            case .disable: return .disable
            case .restore: return .restore
            }
        }
        var title: String {
            switch self {
            case .inspect: return "检查状态"
            case .enable: return "开启"
            case .disable: return "关闭"
            case .restore: return "还原"
            }
        }
    }

    /// 在后台队列执行一次核心动作，回到主线程更新状态/结果/日志。
    private func run(_ app: GlassApp, action: CoreAction, account: String? = nil,
                     completion: ((Bool) -> Void)? = nil) {
        guard app.isCoreConnected, !busyIDs.contains(app.id) else {
            completion?(false)
            return
        }
        busyIDs.insert(app.id)
        let moduleID = app.coreID
        let bundleID = app.coreBundleID
        let variant = app.id == "xhs" ? xhsMode : (app.id == "instagram" ? igStyle : 0)
        DispatchQueue.global(qos: .userInitiated).async {
            let ctx = ISBContext(forModuleID: moduleID, bundleID: bundleID,
                                 variant: variant, account: account)
            let result = ISBModuleRegistry.perform(action.isb, moduleID: moduleID, context: ctx)
            let outcome = OperationOutcome(ok: result.ok, message: result.message, date: Date())
            let logText = result.log
            let enabledInfo = (result.info["enabled"] as? NSNumber)?.boolValue
            let infoDict = result.info as? [String: Any] ?? [:]
            // 小红书 inspect 实测：记录为已开启但配置已被服务端同步写回。
            let rewrittenInfo = (result.info["rewritten"] as? NSNumber)?.boolValue ?? false
            DispatchQueue.main.async {
                self.outcomes[app.id] = outcome
                self.logs[app.id] = logText
                if !infoDict.isEmpty { self.moduleInfo[app.id] = infoDict }
                if result.ok {
                    // 操作成功即证明沙盒可达；失败原因多样（配置缺失等），不据此判未连接。
                    self.sandboxState = .connected
                }
                if rewrittenInfo, result.ok, action == .inspect {
                    // 状态说真话：显示“已被写回”而非缓存里的“已开启”，开关可直接重开。
                    // 不清 ZBEnabled 缓存——核心靠它判定 rewritten，清掉后下次检查就测不出写回；
                    // 重开成功或关闭/还原成功时再由下面的分支改写缓存。
                    self.setState(app.id, .rewritten)
                } else if let enabledInfo, result.ok {
                    self.setState(app.id, enabledInfo ? .on : .off)
                    UserDefaults.standard.set(enabledInfo, forKey: "ZBEnabled_\(moduleID)")
                } else if !result.ok, action != .inspect, app.isCoreConnected {
                    // 写操作失败：标警告态，提示用户进详情页看结果与日志。
                    self.setState(app.id, .warning)
                }
                self.busyIDs.remove(app.id)
                self.refreshBackups()
                UINotificationFeedbackGenerator().notificationOccurred(result.ok ? .success : .error)
                completion?(result.ok)
            }
        }
    }

    private func setState(_ id: String, _ state: GlassState) {
        if let i = apps.firstIndex(where: { $0.id == id }) {
            apps[i].state = state
        }
    }

    /// 检查当前状态（只读）。Instagram 可指定账号，nil 时核心选第一个可操作账号。
    func inspect(_ app: GlassApp, account: String? = nil) {
        run(app, action: .inspect, account: account)
    }

    /// 开关：开 → enable（备份+锁定）；关 → restore（还原+解锁），
    /// restore 失败且核心支持 disable 时再 disable 兜底。
    func setToggle(_ app: GlassApp, on: Bool, account: String? = nil,
                   completion: ((Bool) -> Void)? = nil) {
        guard app.isCoreConnected, !busyIDs.contains(app.id) else {
            completion?(false)
            return
        }
        if on {
            run(app, action: .enable, account: account) { [weak self] ok in
                if ok {
                    self?.setState(app.id, .on)
                    UserDefaults.standard.set(true, forKey: "ZBEnabled_\(app.coreID)")
                }
                completion?(ok)
            }
            return
        }
        run(app, action: .restore, account: account) { [weak self] ok in
            guard let self else { completion?(ok); return }
            if ok {
                self.setState(app.id, .off)
                UserDefaults.standard.set(false, forKey: "ZBEnabled_\(app.coreID)")
                completion?(true)
                return
            }
            if ISBModuleRegistry.supportsDisable(app.coreID) {
                self.run(app, action: .disable, account: account) { [weak self] ok2 in
                    if ok2 {
                        self?.setState(app.id, .off)
                        UserDefaults.standard.set(false, forKey: "ZBEnabled_\(app.coreID)")
                    }
                    completion?(ok2)
                }
            } else {
                completion?(false)
            }
        }
    }

    /// 首页卡片开关（仅已接核心的 App 可用）。
    /// rewritten 态点开关是直接重开（不是先关闭）；小红书重开/开启的断网确认由首页弹窗把关。
    func toggle(_ app: GlassApp) {
        guard app.isCoreConnected else { return }
        setToggle(app, on: app.state != .on)
    }

    /// 批量开启/关闭：逐个串行走同一开关逻辑，单个失败不中断后续。
    /// 小红书开启时不按开关缓存跳过：缓存可能是“已开启”但配置已被写回（且未必刚检查过），
    /// 选中即直接重写；断网确认由首页批量弹窗把关，确认后才走到这里。
    /// 关闭时 rewritten 态同样要走还原（清缓存与备份语义），不跳过。
    func setAll(_ enabled: Bool, ids: Set<String>) {
        let queue = operable.filter { app in
            guard ids.isEmpty || ids.contains(app.id) else { return false }
            if app.id == "xhs" {
                return enabled || app.state == .on || app.state == .rewritten
            }
            return (app.state == .on) != enabled
        }
        runBatch(queue, index: 0, on: enabled)
    }

    private func runBatch(_ queue: [GlassApp], index: Int, on: Bool) {
        guard index < queue.count else { return }
        setToggle(queue[index], on: on) { [weak self] _ in
            self?.runBatch(queue, index: index + 1, on: on)
        }
    }

    // MARK: - 沙盒（利用链 / 连接探测 / 前置自查）

    /// 切换利用链：写核心约定键、清授权缓存、状态重置为未检测，待重新检测。
    func setExploitChain(preferWorseQuery prefer: Bool) {
        guard prefer != preferWorseQuery else { return }
        preferWorseQuery = prefer
        UserDefaults.standard.set(prefer, forKey: "ZBPreferWorseQuery")
        sandboxState = .unknown
        sandboxPrereq = SandboxPrereq()
        sandboxProbeDetail = ""
        DispatchQueue.global(qos: .utility).async {
            ZBBackend.shared().resetGrantCache()
        }
    }

    /// 后台探测沙盒连接与 hotd0g 前置条件（可能阻塞数秒，不阻塞 UI）。
    func probeSandbox() {
        guard sandboxState != .probing else { return }
        sandboxState = .probing
        DispatchQueue.global(qos: .userInitiated).async {
            let backend = ZBBackend.shared()
            let prereq = backend.hotd0gPrereqStatus() as NSDictionary
            let probe = backend.probeSandboxStatus() as NSDictionary
            let route = backend.lastRoute()
            let ok = (probe["ok"] as? NSNumber)?.boolValue ?? false
            let detail = probe["detail"] as? String ?? ""
            let probeRoute = probe["route"] as? String ?? ""
            DispatchQueue.main.async {
                self.sandboxPrereq = SandboxPrereq(
                    xpcOK: (prereq["xpc"] as? NSNumber)?.boolValue,
                    carrierOK: (prereq["carrier"] as? NSNumber)?.boolValue,
                    error: prereq["error"] as? String ?? "")
                self.sandboxState = ok ? .connected : .disconnected
                self.sandboxLastRoute = route
                self.sandboxProbeDetail = detail.isEmpty ? "" :
                    (probeRoute.isEmpty ? detail : "[\(probeRoute)] \(detail)")
            }
        }
    }

    // MARK: - 备份落盘检测

    /// 各模块备份目录名（Documents/Backups/<name>，与核心 ZBBackupDir 约定一致，大小写敏感）。
    private static let backupDirNames: [String: String] = [
        "wechat": "WeChat", "qq": "QQ", "wecom": "WeCom", "x": "X",
        "jd": "JD", "weibo": "WBDuoGlass", "taobao": "Taobao",
        "dianping": "DP", "xhs": "XHS", "tiktok": "TikTok",
        "facebook": "Facebook", "instagram": "Instagram", "youtube": "YouTube",
        "tencentvideo": "TencentVideo",
    ]

    func refreshBackups() {
        let fm = FileManager.default
        let root = (NSHomeDirectory() as NSString).appendingPathComponent("Documents/Backups")
        var found: Set<String> = []
        for app in apps {
            guard let dir = Self.backupDirNames[app.id] else { continue }
            let path = (root as NSString).appendingPathComponent(dir)
            if let items = try? fm.contentsOfDirectory(atPath: path), !items.isEmpty {
                found.insert(app.id)
            }
        }
        backupIDs = found
    }
}
