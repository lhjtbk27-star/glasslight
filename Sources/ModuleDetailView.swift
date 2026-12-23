import SwiftUI

/// App 详情页：操作层。列表只看状态，开关/检查/结果/日志都在这里。
/// 视觉沿用大玻璃语言：浅蓝灰底、白/深灰分组卡、玻璃只留给底栏。
struct ModuleDetailView: View {
    @EnvironmentObject private var store: GlassStore
    let appID: String
    @State private var showFullLog = false
    @State private var showConfig = false
    @State private var showLog = false
    @State private var showXHSConfirm = false
    @State private var igAccount = ""

    /// Instagram 账号列表（核心 inspect 返回）；未检查前为空。
    private var igAccounts: [[String: Any]] {
        store.moduleInfo[appID]?["accounts"] as? [[String: Any]] ?? []
    }
    private var effectiveIGAccount: String {
        if !igAccount.isEmpty { return igAccount }
        return store.moduleInfo[appID]?["selectedAccount"] as? String ?? ""
    }

    private var app: GlassApp? { store.app(id: appID) }
    private var busy: Bool { store.busyIDs.contains(appID) }
    private var outcome: OperationOutcome? { store.outcomes[appID] }
    private var logText: String { store.logs[appID] ?? "" }

    var body: some View {
        ZStack {
            AuroraBackground()
            ScrollView {
                if let app {
                    VStack(alignment: .leading, spacing: 16) {
                        header(app)
                        warningCard(app)
                        controlCard(app)
                        backupCard(app)
                        if let outcome { outcomeCard(outcome) }
                        infoCard(app)
                    }
                    .padding(20)
                    .padding(.bottom, 24)
                }
            }
            .scrollEdgeEffectStyle(.hard, for: .top)
        }
        .alert(GlassApp.xhsConfirmTitle, isPresented: $showXHSConfirm) {
            Button("取消", role: .cancel) {}
            Button("已断网并退出，继续开启") {
                if let app { store.setToggle(app, on: true) }
            }
        } message: {
            Text(GlassApp.xhsConfirmMessage)
        }
        .navigationTitle(app?.name ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if busy { ToolbarItem(placement: .topBarTrailing) { ProgressView() } }
        }
        .onAppear {
            store.refreshBackups()
            // 进入详情页即只读检查一次，状态以核心返回为准。
            if let app, !busy {
                store.inspect(app)
            }
        }
    }

    private func header(_ app: GlassApp) -> some View {
        HStack(spacing: 14) {
            AppIconView(app: app, size: 56)
            VStack(alignment: .leading, spacing: 3) {
                Text(app.name).font(.title2.weight(.bold))
                Text(app.subtitle).font(.subheadline).foregroundStyle(.secondary)
                statusLine(app)
            }
            Spacer()
        }
    }

    @ViewBuilder
    private func statusLine(_ app: GlassApp) -> some View {
        if app.isReadOnlyCheck {
            Label("仅只读检查", systemImage: "magnifyingglass")
                .font(.caption.weight(.semibold)).foregroundStyle(.orange)
        } else if app.state == .on {
            Label("已开启", systemImage: "checkmark.circle.fill")
                .font(.caption.weight(.semibold)).foregroundStyle(.green)
        } else if app.state == .rewritten {
            Label("已被小红书写回，断网重新开启即可", systemImage: "arrow.uturn.backward.circle.fill")
                .font(.caption.weight(.semibold)).foregroundStyle(.orange)
        } else if app.state == .warning {
            Label("异常，请看下方结果与日志", systemImage: "exclamationmark.triangle.fill")
                .font(.caption.weight(.semibold)).foregroundStyle(.orange)
        } else {
            Label("未开启", systemImage: "circle")
                .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
        }
    }

    private func warningCard(_ app: GlassApp) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(app.warningText)
                .font(.subheadline)
            Spacer()
        }
        .padding(14)
        .glassCard()
    }

    private func controlCard(_ app: GlassApp) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("液态玻璃").font(.body.weight(.semibold))
                    Text(app.isReadOnlyCheck ? "仅只读检查，不写入"
                         : (app.state == .on ? "已开启"
                            : (app.state == .rewritten ? "已被小红书写回，可直接重新开启" : "未开启")))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if busy {
                    ProgressView()
                } else {
                    Toggle("", isOn: Binding(
                        get: { app.state == .on },
                        set: { on in
                            if on, app.id == "xhs", app.state != .on {
                                showXHSConfirm = true
                            } else {
                                store.setToggle(app, on: on,
                                                account: app.id == "instagram" ? effectiveIGAccount : nil)
                            }
                        }))
                        .labelsHidden()
                        .disabled(app.isReadOnlyCheck)
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 12)

            if app.id == "xhs" {
                Divider().padding(.leading, 14)
                Picker(app.state == .on ? "下次开启模式" : "开启模式",
                       selection: $store.xhsMode) {
                    Text("直板优化版（推荐）").tag(1)
                    Text("全局版").tag(0)
                }
                .pickerStyle(.menu)
                .disabled(busy)
                .padding(.horizontal, 14).padding(.vertical, 8)
            }

            if app.id == "instagram" {
                if !igAccounts.isEmpty {
                    Divider().padding(.leading, 14)
                    Picker("账号", selection: Binding(
                        get: { effectiveIGAccount },
                        set: { newValue in
                            igAccount = newValue
                            store.inspect(app, account: newValue)
                        })) {
                        ForEach(igAccounts.indices, id: \.self) { index in
                            let id = igAccounts[index]["id"] as? String ?? ""
                            let stateText = igAccounts[index]["stateText"] as? String ?? ""
                            Text(stateText.isEmpty ? id : "\(id) · \(stateText)").tag(id)
                        }
                    }
                    .pickerStyle(.menu)
                    .disabled(busy)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                }
                Divider().padding(.leading, 14)
                Picker(app.state == .on ? "下次开启样式" : "开启样式",
                       selection: $store.igStyle) {
                    Text("系统原生样式（推荐）").tag(0)
                    Text("Instagram 自制样式").tag(1)
                }
                .pickerStyle(.menu)
                .disabled(busy)
                .padding(.horizontal, 14).padding(.vertical, 8)
            }

            Divider().padding(.leading, 14)

            Button {
                store.inspect(app, account: app.id == "instagram" ? effectiveIGAccount : nil)
            } label: {
                HStack {
                    Label("检查当前状态", systemImage: "magnifyingglass")
                        .font(.body)
                    Spacer()
                    if busy { ProgressView() }
                }
                .padding(.horizontal, 14).padding(.vertical, 12)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(busy)

        }
        .glassCard()
    }

    /// 备份归属单个 App：状态与还原都在本详情页，不堆到设置页。
    /// 还原动作等同关开关，走核心 restore 还原原始设置并解锁。
    private func backupCard(_ app: GlassApp) -> some View {
        let hasBackup = store.backupIDs.contains(app.id)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 14) {
                Image(systemName: "externaldrive.fill")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 38, height: 38)
                    .background(Color.orange.gradient,
                                in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text("备份").font(.body.weight(.semibold))
                    Text(backupStatus(app, hasBackup: hasBackup))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 14).padding(.vertical, 12)

            Divider().padding(.leading, 66)

            Text(backupDetail(app))
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 14).padding(.vertical, 12)

            if app.isCoreConnected, hasBackup,
               app.state == .on || app.state == .warning || app.state == .rewritten {
                Divider().padding(.leading, 66)
                Button {
                    store.setToggle(app, on: false,
                                    account: app.id == "instagram" ? effectiveIGAccount : nil)
                } label: {
                    HStack {
                        Label("还原备份", systemImage: "arrow.uturn.backward")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.purple)
                        Spacer()
                        if busy { ProgressView() }
                    }
                    .padding(.horizontal, 14).padding(.vertical, 12)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(busy)
            }
        }
        .glassCard()
    }

    private func backupDetail(_ app: GlassApp) -> String {
        if app.isReadOnlyCheck { return "只读检查不写入配置，因此没有备份。" }
        if app.id == "xhs" { return "开启时自动备份原始配置（不锁定文件）；还原备份即恢复原始设置并关闭液态玻璃。卸载大玻璃前请先还原。" }
        if app.id == "bilibili" { return "备份保存在哔哩哔哩容器内；还原备份即恢复原始设置并关闭液态玻璃。" }
        if ["facebook", "instagram", "youtube", "tiktok"].contains(app.id) {
            return "首次操作自动保存原始配置基线（不锁定文件）；还原备份即恢复原始设置并关闭液态玻璃。备份保存在本 App 内，卸载大玻璃前请先还原。"
        }
        return "开启时自动备份原始配置并锁定缓存防回写；还原备份即恢复原始设置、解锁并关闭液态玻璃。备份保存在本 App 内，卸载大玻璃前请先还原。"
    }

    private func backupStatus(_ app: GlassApp, hasBackup: Bool) -> String {
        if app.isReadOnlyCheck { return "仅只读检查，暂无备份" }
        if app.id == "bilibili" {
            return app.state == .on ? "已备份（在哔哩哔哩容器内）" : "开启时自动备份"
        }
        if hasBackup {
            if ["xhs", "facebook", "instagram", "youtube", "tiktok"].contains(app.id) {
                return "已备份原始配置（不锁定文件）"
            }
            return app.state == .on ? "已备份 · 缓存已锁定" : "已备份原始配置"
        }
        return "暂无备份"
    }

    private func outcomeCard(_ outcome: OperationOutcome) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(outcome.ok ? "操作成功" : "操作未完成",
                  systemImage: outcome.ok ? "checkmark.circle.fill"
                                           : "exclamationmark.triangle.fill")
                .font(.headline)
                .foregroundStyle(outcome.ok ? Color.green : Color.orange)
            Text(outcome.message)
                .font(.subheadline)
                .textSelection(.enabled)
            Text(outcome.date, style: .time)
                .font(.footnote).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .glassCard()
    }

    private func infoCard(_ app: GlassApp) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            disclosureRow(title: "配置说明", expanded: $showConfig) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(app.configDetail).font(.subheadline)
                    ForEach(app.configNotes, id: \.self) { note in
                        Text(note).font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            if !logText.isEmpty || outcome != nil {
                Divider().padding(.leading, 14)
                disclosureRow(title: "操作日志", expanded: $showLog) {
                    VStack(alignment: .leading, spacing: 8) {
                        if logText.count > 600 {
                            Button(showFullLog ? "收起" : "展开全部") {
                                showFullLog.toggle()
                            }
                            .font(.footnote.weight(.semibold))
                        }
                        Text(shownLog.isEmpty ? "（无日志）" : shownLog)
                            .font(.footnote.monospaced())
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }
            }
        }
        .glassCard()
    }

    private var shownLog: String {
        (showFullLog || logText.count <= 1800) ? logText : String(logText.suffix(1800))
    }

    private func disclosureRow<Content: View>(title: String,
                                              expanded: Binding<Bool>,
                                              @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                expanded.wrappedValue.toggle()
            } label: {
                HStack {
                    Text(title).font(.body)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(width: 22, height: 22)
                        .background(Color.gray.opacity(0.25), in: Circle())
                        .rotationEffect(.degrees(expanded.wrappedValue ? 90 : 0))
                        .animation(.easeInOut(duration: 0.15), value: expanded.wrappedValue)
                }
                .padding(.horizontal, 14).padding(.vertical, 12)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if expanded.wrappedValue {
                content()
                    .padding(.horizontal, 14)
                    .padding(.bottom, 14)
            }
        }
    }
}
