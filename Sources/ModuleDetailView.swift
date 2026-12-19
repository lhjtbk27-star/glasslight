import SwiftUI

/// App 详情页：操作层。列表只看状态，开关/检查/结果/日志都在这里。
/// 视觉沿用大玻璃语言：浅蓝灰底、白/深灰分组卡、玻璃只留给底栏。
struct ModuleDetailView: View {
    @EnvironmentObject private var store: GlassStore
    let appID: String
    @State private var showFullLog = false
    @State private var showConfig = false
    @State private var showLog = false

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
                        if app.isCoreConnected {
                            warningCard(app)
                            controlCard(app)
                        } else {
                            pendingCard(app)
                        }
                        if let outcome { outcomeCard(outcome) }
                        infoCard(app)
                    }
                    .padding(20)
                    .padding(.bottom, 24)
                }
            }
        }
        .navigationTitle(app?.name ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if busy { ToolbarItem(placement: .topBarTrailing) { ProgressView() } }
        }
        .onAppear {
            // 进入详情页即只读检查一次，状态以核心返回为准。
            if let app, app.isCoreConnected, !busy {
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
        if !app.isCoreConnected {
            Label(app.state == .readOnly ? "仅检查" : "核心接入中",
                  systemImage: "hammer.fill")
                .font(.caption.weight(.semibold)).foregroundStyle(.orange)
        } else if app.state == .on {
            Label("已开启", systemImage: "checkmark.circle.fill")
                .font(.caption.weight(.semibold)).foregroundStyle(.green)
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
            Text("请先完全退出\(app.name)，设置后再重新打开。目标 App 还在后台时改配置，旧配置会被写回。")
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
                    Text(app.state == .on ? "已开启" : "未开启")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if busy {
                    ProgressView()
                } else {
                    Toggle("", isOn: Binding(
                        get: { app.state == .on },
                        set: { store.setToggle(app, on: $0) }))
                        .labelsHidden()
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 12)

            Divider().padding(.leading, 14)

            Button {
                store.inspect(app)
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

            Divider().padding(.leading, 14)

            Text("关闭时优先恢复原始设置。开启后会锁定当前账号的缓存，还原时解锁。备份保存在本 App 内，卸载大玻璃前请先关掉开关还原。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 14).padding(.vertical, 12)
        }
        .glassCard()
    }

    private func pendingCard(_ app: GlassApp) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(app.state == .readOnly ? "仅只读检查" : "核心接入中",
                  systemImage: "hammer.fill")
                .font(.headline).foregroundStyle(.orange)
            Text(app.state == .readOnly
                 ? "当前版本不写入 \(app.name) 的配置，开关保持禁用。"
                 : "\(app.name) 的核心模块已在包内，正在逐个接通并真机验证。验证完成前开关禁用，不做演示假开关。微信已先行接通，可在微信详情页操作。")
                .font(.subheadline).foregroundStyle(.secondary)
            HStack {
                Text("液态玻璃").font(.body.weight(.semibold))
                Spacer()
                Toggle("", isOn: .constant(false)).labelsHidden().disabled(true)
            }
            .padding(.top, 4)
        }
        .padding(14)
        .glassCard()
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
                                withAnimation(.easeInOut(duration: 0.2)) { showFullLog.toggle() }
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
                withAnimation(.snappy(duration: 0.25)) { expanded.wrappedValue.toggle() }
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
                }
                .padding(.horizontal, 14).padding(.vertical, 12)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if expanded.wrappedValue {
                content()
                    .padding(.horizontal, 14)
                    .padding(.bottom, 14)
                    .transition(.opacity)
            }
        }
    }
}
