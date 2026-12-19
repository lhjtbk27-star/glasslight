import Foundation

/// 引擎协议：界面只依赖这三个动作。
/// 真实实现桥接开源核心模块（GPL-3.0，保留署名），
/// 负责定位目标 App 本地配置、备份、写入与还原。
protocol GlassEngine {
    func check(_ app: GlassApp) async throws -> GlassState
    func setEnabled(_ enabled: Bool, for app: GlassApp) async throws
    func channelHealthy() async -> Bool
}

/// 演示实现：只翻转本地状态，用于界面联调与真机看效果。
/// 接入核心模块时替换为真实引擎，界面代码不动。
final class DemoEngine: GlassEngine {
    func check(_ app: GlassApp) async throws -> GlassState { app.state }
    func setEnabled(_ enabled: Bool, for app: GlassApp) async throws {
        try await Task.sleep(for: .milliseconds(350))
    }
    func channelHealthy() async -> Bool { true }
}

@MainActor
final class GlassStore: ObservableObject {
    @Published var apps: [GlassApp] = GlassApp.supported
    @Published var channelHealthy = true
    @Published var busyIDs: Set<String> = []
    /// 已备份原始配置的 App（点亮前自动备份，可单独还原）
    @Published var backupIDs: Set<String> = []

    private let engine: GlassEngine = DemoEngine()

    var litCount: Int { apps.filter { $0.state == .on }.count }

    func toggle(_ app: GlassApp) {
        guard app.state != .readOnly, !busyIDs.contains(app.id) else { return }
        let target = app.state != .on
        busyIDs.insert(app.id)
        Task {
            try? await engine.setEnabled(target, for: app)
            if let i = apps.firstIndex(where: { $0.id == app.id }) {
                apps[i].state = target ? .on : .off
            }
            if target { backupIDs.insert(app.id) }
            busyIDs.remove(app.id)
        }
    }

    /// 批量开启/关闭。ids 为空表示全部可操作 App。
    func setAll(_ enabled: Bool, ids: Set<String>) {
        for app in apps where app.state != .readOnly
            && (ids.isEmpty || ids.contains(app.id))
            && (app.state == .on) != enabled {
            toggle(app)
        }
    }
}

extension GlassStore {
    /// 单独还原某个 App 的原始配置，回到没有玻璃效果的状态。
    func restore(_ app: GlassApp) {
        guard backupIDs.contains(app.id), !busyIDs.contains(app.id) else { return }
        busyIDs.insert(app.id)
        Task {
            try? await engine.setEnabled(false, for: app)
            if let i = apps.firstIndex(where: { $0.id == app.id }) {
                apps[i].state = .off
            }
            backupIDs.remove(app.id)
            busyIDs.remove(app.id)
        }
    }

    func restoreAll() {
        for app in apps where backupIDs.contains(app.id) { restore(app) }
    }
}
