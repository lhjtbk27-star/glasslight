import Foundation
import UIKit

/// 一次核心操作的可见结果（详情页结果卡）。
struct OperationOutcome: Identifiable, Equatable {
    let id = UUID()
    let ok: Bool
    let message: String
    let date: Date
}

/// 通道状态：未检查 / 正常 / 异常。只由真实核心检查结果驱动，不预设“正常”。
enum ChannelState { case unknown, ok, bad }

/// 大玻璃状态层。
///
/// 真实核心为 GPL-3.0 开源项目 GlassForSlabs 的 ObjC 模块
/// （Sources/Core/ObjC，含 IoSBosed 分发框架），经桥接头暴露给 Swift。
/// 当前仅微信（moduleID = "wechat"）接通真实核心；其余 App 核心代码已在包内，
/// 但界面层尚未逐个验证，统一标注“核心接入中”并禁用开关，不做演示假开关。
///
/// 开关语义与核心一致：开启时备份原始配置并锁定缓存防回写；
/// 关闭时优先 restore 还原原始设置并解锁，restore 失败且模块支持时再 disable。
@MainActor
final class GlassStore: ObservableObject {
    @Published var apps: [GlassApp] = GlassApp.supported
    @Published var channelState: ChannelState = .unknown
    @Published var busyIDs: Set<String> = []
    @Published var outcomes: [String: OperationOutcome] = [:]
    @Published var logs: [String: String] = [:]
    /// 本机 Documents/Backups 下确有备份的 App（按真实落盘检测，不靠开关状态推测）。
    @Published var backupIDs: Set<String> = []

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
    private func run(_ app: GlassApp, action: CoreAction,
                     completion: ((Bool) -> Void)? = nil) {
        guard app.isCoreConnected, !busyIDs.contains(app.id) else {
            completion?(false)
            return
        }
        busyIDs.insert(app.id)
        let moduleID = app.coreID
        DispatchQueue.global(qos: .userInitiated).async {
            let ctx = ISBContext(forModuleID: moduleID, bundleID: nil, variant: 0)
            let result = ISBModuleRegistry.perform(action.isb, moduleID: moduleID, context: ctx)
            let outcome = OperationOutcome(ok: result.ok, message: result.message, date: Date())
            let logText = result.log
            let enabledInfo = (result.info["enabled"] as? NSNumber)?.boolValue
            DispatchQueue.main.async {
                self.outcomes[app.id] = outcome
                self.logs[app.id] = logText
                if action == .inspect {
                    self.channelState = result.ok ? .ok : .bad
                }
                if let enabledInfo, result.ok {
                    self.setState(app.id, enabledInfo ? .on : .off)
                    UserDefaults.standard.set(enabledInfo, forKey: "ZBEnabled_\(moduleID)")
                } else if !result.ok, action != .inspect {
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

    /// 检查当前状态（只读）。
    func inspect(_ app: GlassApp) {
        run(app, action: .inspect)
    }

    /// 开关：开 → enable（备份+锁定）；关 → restore（还原+解锁），
    /// restore 失败且核心支持 disable 时再 disable 兜底。
    func setToggle(_ app: GlassApp, on: Bool, completion: ((Bool) -> Void)? = nil) {
        guard app.isCoreConnected, !busyIDs.contains(app.id) else {
            completion?(false)
            return
        }
        if on {
            run(app, action: .enable) { [weak self] ok in
                if ok {
                    self?.setState(app.id, .on)
                    UserDefaults.standard.set(true, forKey: "ZBEnabled_\(app.coreID)")
                }
                completion?(ok)
            }
            return
        }
        run(app, action: .restore) { [weak self] ok in
            guard let self else { completion?(ok); return }
            if ok {
                self.setState(app.id, .off)
                UserDefaults.standard.set(false, forKey: "ZBEnabled_\(app.coreID)")
                completion?(true)
                return
            }
            if ISBModuleRegistry.supportsDisable(app.coreID) {
                self.run(app, action: .disable) { [weak self] ok2 in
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
    func toggle(_ app: GlassApp) {
        guard app.isCoreConnected else { return }
        setToggle(app, on: app.state != .on)
    }

    /// 批量开启/关闭：逐个串行走同一开关逻辑，单个失败不中断后续。
    func setAll(_ enabled: Bool, ids: Set<String>) {
        let queue = operable.filter {
            (ids.isEmpty || ids.contains($0.id)) && ($0.state == .on) != enabled
        }
        runBatch(queue, index: 0, on: enabled)
    }

    private func runBatch(_ queue: [GlassApp], index: Int, on: Bool) {
        guard index < queue.count else { return }
        setToggle(queue[index], on: on) { [weak self] _ in
            self?.runBatch(queue, index: index + 1, on: on)
        }
    }

    // MARK: - 备份落盘检测

    /// 各模块备份目录名（Documents/Backups/<name>，与核心 ZBBackupDir 约定一致，大小写敏感）。
    private static let backupDirNames: [String: String] = [
        "wechat": "WeChat", "qq": "QQ", "wecom": "WeCom", "x": "X",
        "jd": "JD", "weibo": "WBDuoGlass", "taobao": "Taobao",
        "dianping": "DP", "xhs": "XHS", "tiktok": "TikTok",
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
