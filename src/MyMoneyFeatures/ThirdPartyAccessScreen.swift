import MyMoneyDomain
import SwiftUI

/// 「帳號安全」→「第三方存取」子頁(#404):整合管理 MCP OAuth(帳號登入)與個人存取權杖(PAT,存取權杖)。
struct ThirdPartyAccessScreen: View {
    @Bindable var model: ThirdPartyAccessModel
    @State private var connectModel: ThirdPartyConnectModel?

    var body: some View {
        List {
            if model.isLoading {
                Section {
                    SkeletonItemRow()
                        .skeletonAnnouncement()
                    SkeletonItemRow()
                        .skeletonRow()
                }
            } else if let message = model.errorMessage, model.connections == nil {
                Section {
                    Label(message, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.secondary)
                    GlassCapsuleButton(title: "重試") {
                        Task { await model.load() }
                    }
                }
            } else if let connections = model.connections, connections.isEmpty {
                Section {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("尚未連結任何第三方應用程式或個人存取權杖")
                            .font(.headline)
                        Text("點選「新增連線」取得公開 MCP 網址或建立個人存取權杖，即可讓 AI 助理查詢帳務或協助記帳。")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        GlassCapsuleButton(title: "新增連線", systemImage: "plus") {
                            connectModel = model.makeConnectModel()
                        }
                        .accessibilityIdentifier("thirdParty.emptyConnectNew")
                    }
                    .padding(.vertical, 8)
                }
            } else if let connections = model.connections {
                Section {
                    ForEach(connections) { connection in
                        NavigationLink {
                            ThirdPartyConnectionDetailScreen(model: model, connection: connection)
                        } label: {
                            ThirdPartyConnectionRow(connection: connection, now: model.currentDate)
                        }
                        .accessibilityIdentifier("thirdParty.connection")
                    }
                } header: {
                    Text("已連結的存取(\(connections.count))")
                } footer: {
                    Text("實際權限為存取範圍與本人家庭角色的交集；帳號設定與家庭管理不在任何範圍內。")
                }
            }
        }
        .skeletonTransition(value: model.isLoading)
        .navigationTitle("第三方存取")
        .inlineNavigationTitle()
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("新增連線", systemImage: "plus") {
                    connectModel = model.makeConnectModel()
                }
                .accessibilityIdentifier("thirdParty.connectNew")
            }
        }
        .task { await model.load() }
        .refreshable { await model.load() }
        .sheet(isPresented: Binding(
            get: { connectModel != nil },
            set: { if !$0 { connectModel = nil } }
        )) {
            if let connectModel {
                ThirdPartyConnectSheet(model: connectModel)
            }
        }
        .errorAlert("無法撤銷存取", message: model.alertMessage) { model.alertMessage = nil }
    }
}

/// 第三方存取清單的一列:名稱、類型標籤(帳號登入／存取權杖)、即將到期／已失效標籤、存取範圍與時間。
private struct ThirdPartyConnectionRow: View {
    let connection: ThirdPartyConnection
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(connection.name)
                .font(.headline)
                .lineLimit(2)
            HStack(spacing: 6) {
                ConnectionBadge(label: connection.kindLabel, style: .neutral)
                if connection.isExpired {
                    ConnectionBadge(label: "已失效", style: .danger)
                } else if connection.isExpiringSoon(relativeTo: now) {
                    ConnectionBadge(label: "即將到期", style: .warning)
                }
            }
            let summary = ThirdPartyAccessModel.scopeSummary(connection.scopes)
            if !summary.isEmpty {
                Text(summary)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            switch connection {
            case let .oauth(session):
                Text("授權於 \(AccountSecurityModel.timeText(session.createdAt))")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            case let .personalAccessToken(token):
                Text("權杖尾碼 ••••\(token.last4)")
                    .font(.subheadline.monospaced())
                    .foregroundStyle(.secondary)
                Text(token.lastUsedAt.map { "最後使用 \(AccountSecurityModel.timeText($0))" } ?? "尚未使用")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Text("到期日 \(AccountSecurityModel.timeText(token.expiresAt))")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .opacity(connection.isExpired ? 0.65 : 1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spokenText)
    }

    private var spokenText: String {
        var parts = [connection.name, connection.kindLabel]
        if connection.isExpired {
            parts.append("已失效")
        } else if connection.isExpiringSoon(relativeTo: now) {
            parts.append("即將到期")
        }
        let summary = ThirdPartyAccessModel.scopeSummary(connection.scopes)
        if !summary.isEmpty {
            parts.append("存取範圍 \(summary)")
        }
        switch connection {
        case let .oauth(session):
            parts.append("授權於 \(AccountSecurityModel.timeText(session.createdAt))")
        case let .personalAccessToken(token):
            parts.append("末四碼 \(token.last4)")
            parts.append(token.lastUsedAt.map { "最後使用 \(AccountSecurityModel.timeText($0))" } ?? "尚未使用")
            parts.append("\(AccountSecurityModel.timeText(token.expiresAt)) 到期")
        }
        return parts.joined(separator: "，")
    }
}

/// 第三方連線詳情頁:檢視類型、末四碼、時間、完整存取範圍,並可重新建立(PAT)或二次確認撤銷。
private struct ThirdPartyConnectionDetailScreen: View {
    @Bindable var model: ThirdPartyAccessModel
    let connection: ThirdPartyConnection
    @State private var isConfirmingRevoke = false
    @State private var recreateModel: ThirdPartyConnectModel?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            infoSection
            scopesSection
            actionsSection
        }
        .navigationTitle(connection.name)
        .inlineNavigationTitle()
        .alert("撤銷「\(connection.name)」？", isPresented: $isConfirmingRevoke) {
            Button("撤銷", role: .destructive) {
                Task {
                    if await model.revoke(connection) {
                        dismiss()
                    }
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text(model.revokeConfirmation(for: connection))
        }
        .sheet(isPresented: Binding(
            get: { recreateModel != nil },
            set: { if !$0 { recreateModel = nil } }
        )) {
            if let recreateModel {
                ThirdPartyConnectSheet(model: recreateModel) { revokedOriginal in
                    if revokedOriginal {
                        dismiss()
                    }
                }
            }
        }
        .errorAlert("無法撤銷存取", message: model.alertMessage) { model.alertMessage = nil }
    }

    @ViewBuilder
    private var infoSection: some View {
        Section {
            LabeledContent("類型", value: connection.kindLabel)
            switch connection {
            case let .oauth(session):
                LabeledContent("授權於", value: AccountSecurityModel.timeText(session.createdAt))
                    .monospacedDigit()
                LabeledContent("最後使用", value: AccountSecurityModel.timeText(session.lastUsedAt))
                    .monospacedDigit()
            case let .personalAccessToken(token):
                LabeledContent("存取權杖") {
                    Text("••••\(token.last4)")
                        .monospaced()
                }
                LabeledContent("建立於", value: AccountSecurityModel.timeText(token.createdAt))
                    .monospacedDigit()
                LabeledContent("到期日") {
                    HStack(spacing: 6) {
                        Text(AccountSecurityModel.timeText(token.expiresAt))
                            .monospacedDigit()
                        if token.isExpired {
                            ConnectionBadge(label: "已失效", style: .danger)
                        } else if token.isExpiringSoon(relativeTo: model.currentDate) {
                            ConnectionBadge(label: "即將到期", style: .warning)
                        }
                    }
                }
                LabeledContent("最後使用", value: token.lastUsedAt.map(AccountSecurityModel.timeText) ?? "尚未使用")
                    .monospacedDigit()
            }
        } footer: {
            if case let .personalAccessToken(token) = connection, token.isExpiringSoon(relativeTo: model.currentDate) {
                Text("這組存取權杖快到期了。用「重新建立」建立一組新的，再把新的權杖換進工具設定。")
            }
        }
    }

    private var scopesSection: some View {
        Section {
            ForEach(ThirdPartyAccessModel.orderedScopes(connection.scopes), id: \.self) { scope in
                VStack(alignment: .leading, spacing: 2) {
                    Text(ThirdPartyAccessModel.scopeLabel(scope))
                    if let detail = ThirdPartyAccessModel.scopeDetail(scope) {
                        Text(detail)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        } header: {
            Text("存取範圍")
        } footer: {
            Text("實際權限為存取範圍與本人家庭角色的交集；帳號設定與家庭管理不在任何範圍內。")
        }
    }

    private var actionsSection: some View {
        Section {
            if case let .personalAccessToken(token) = connection {
                Button {
                    recreateModel = model.makeConnectModel(recreating: token)
                } label: {
                    ActionRowLabel(title: "重新建立", systemImage: "arrow.clockwise")
                }
                .disabled(model.isRevoking)
                .accessibilityIdentifier("thirdParty.recreate")
            }
            Button(role: .destructive) {
                isConfirmingRevoke = true
            } label: {
                ActionRowLabel(
                    title: connection.revokeActionTitle,
                    systemImage: "trash"
                )
            }
            .disabled(model.isRevoking)
            .accessibilityIdentifier("thirdParty.revoke")
        }
    }
}

/// 狀態膠囊標籤(類型、即將到期、已失效)。
struct ConnectionBadge: View {
    enum Style {
        case neutral, warning, danger, emphasized
    }

    let label: String
    let style: Style

    var body: some View {
        Text(label)
            .font(.footnote.weight(.medium))
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(backgroundColor, in: Capsule())
            .foregroundStyle(foregroundColor)
    }

    private var backgroundColor: Color {
        switch style {
        case .neutral: Color.secondary.opacity(0.14)
        case .warning: Color.orange.opacity(0.16)
        case .danger: Color.red.opacity(0.16)
        case .emphasized: Color.ciFill.opacity(0.15)
        }
    }

    private var foregroundColor: Color {
        switch style {
        case .neutral: .secondary
        case .warning: .orange
        case .danger: .red
        case .emphasized: Color.ciText
        }
    }
}
