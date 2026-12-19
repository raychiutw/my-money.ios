import MyMoneyDomain
import SwiftUI

/// 「新增連線」與「重新建立個人存取權杖」引導 sheet(#404)。
struct ThirdPartyConnectSheet: View {
    @Bindable var model: ThirdPartyConnectModel
    /// 關閉時回報是否已撤銷舊權杖(僅重新建立流程會為 `true`)。
    var onFinished: (Bool) -> Void = { _ in }
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Group {
            if let created = model.createdToken {
                // 獨立 NavigationStack 確保從 ConnectMethodView 推入的 PATSetupView 被完整取代，
                // 不會殘留在原 NavigationStack 頂端遮住完成頁。
                NavigationStack {
                    PATCreatedView(model: model, created: created) { revokedOriginal in
                        onFinished(revokedOriginal)
                        dismiss()
                    }
                }
            } else {
                NavigationStack {
                    if model.recreatingToken != nil {
                        PATSetupView(model: model, showsCloseButton: true) {
                            dismiss()
                        }
                    } else {
                        ConnectMethodView(model: model) {
                            dismiss()
                        }
                    }
                }
            }
        }
        .interactiveDismissDisabled(model.createdToken != nil)
    }
}

/// 步驟 1:選擇連線方式(帳號登入 MCP OAuth 或個人存取權杖 PAT)。
private struct ConnectMethodView: View {
    let model: ThirdPartyConnectModel
    let onClose: () -> Void

    var body: some View {
        List {
            Section {
                NavigationLink {
                    MCPOAuthGuideView(model: model, onDone: onClose)
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Label("帳號登入（MCP OAuth）", systemImage: "person.crop.circle.badge.checkmark")
                            .font(.headline)
                        Text("在 AI 工具（如 Claude、ChatGPT）登入我的記帳本帳號並同意權限，不需複製權杖。")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                }
                .accessibilityIdentifier("thirdParty.method.oauth")

                NavigationLink {
                    PATSetupView(model: model, showsCloseButton: false, onClose: onClose)
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Label("個人存取權杖（PAT）", systemImage: "key")
                            .font(.headline)
                        Text("建立一組長效存取權杖，填進第三方 MCP 工具（如 MuseBot）的連線設定。")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                }
                .accessibilityIdentifier("thirdParty.method.pat")
            } header: {
                Text("選擇連線方式")
            } footer: {
                Text("連線後可隨時在「第三方存取」檢視權限並撤銷。")
            }
        }
        .navigationTitle("新增連線")
        .inlineNavigationTitle()
        .toolbar {
            SheetCloseButton(action: onClose)
        }
    }
}

/// MCP OAuth 連線引導:顯示公開 MCP 網址與不含明文的 AI 設定說明。
private struct MCPOAuthGuideView: View {
    let model: ThirdPartyConnectModel
    let onDone: () -> Void

    var body: some View {
        List {
            Section {
                Text(model.mcpEndpointURL.absoluteString)
                    .font(.body.monospaced())
                    .textSelection(.enabled)
                    .accessibilityIdentifier("thirdParty.oauth.url")
                CopyButton(title: "複製網址", copiedTitle: "已複製網址", text: model.mcpEndpointURL.absoluteString)
                    .accessibilityIdentifier("thirdParty.oauth.copyURL")
            } header: {
                Text("公開 MCP 網址")
            } footer: {
                Text("把這個網址填進支援 MCP OAuth 的 AI 工具，連線時會跳出我的記帳本登入與授權頁面。")
            }

            Section {
                CopyButton(title: "複製給 AI 的設定說明", copiedTitle: "已複製設定說明", text: model.oauthInstructions)
                    .accessibilityIdentifier("thirdParty.oauth.copyInstructions")
            } header: {
                Text("給 AI 的設定說明")
            } footer: {
                Text("複製一段連線說明貼給 AI 助理，它會告訴你在設定裡的哪個欄位填入這個網址。")
            }
        }
        .navigationTitle("帳號登入（MCP OAuth）")
        .inlineNavigationTitle()
        .toolbar {
            SheetConfirmButton("完成", identifier: "thirdParty.oauth.done", action: onDone)
        }
    }
}

/// PAT 設定表單:存取範圍(讀取帳務必選鎖定、新增／編輯收支、刪除收支)、名稱與效期(7／30 建議／60／90 天或自訂日期)。
private struct PATSetupView: View {
    @Bindable var model: ThirdPartyConnectModel
    let showsCloseButton: Bool
    let onClose: () -> Void
    @Environment(\.locale) private var locale
    @State private var isPickingCustomDate = false
    @FocusState private var focusedField: Field?

    private enum Field: Hashable {
        case name
    }

    var body: some View {
        List {
            if let original = model.recreatingToken {
                Section {
                    Text("將以「\(original.name)」的設定建立一組新的個人存取權杖，每個欄位都可以調整。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }

            if let errorMessage = model.errorMessage {
                Section {
                    Label(errorMessage, systemImage: "exclamationmark.triangle")
                        .id(FormError.id)
                        .foregroundStyle(.red)
                }
            }

            Section {
                Toggle(isOn: .constant(true)) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("讀取帳務（必選）")
                        Text("查詢帳戶、餘額、收支明細、統計、預算、週期收支與現金流預測")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                .tint(Color.ciFill)
                .disabled(true)
                .accessibilityIdentifier("thirdParty.scope.read")

                Toggle(isOn: $model.allowsWrite) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("新增／編輯收支")
                        Text("新增與修改收支明細")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                .tint(Color.ciFill)
                .accessibilityIdentifier("thirdParty.scope.write")

                Toggle(isOn: $model.allowsDelete) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("刪除收支")
                        Text("刪除收支明細，無法復原")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                .tint(Color.ciFill)
                .accessibilityIdentifier("thirdParty.scope.delete")
            } header: {
                Text("存取範圍")
            } footer: {
                Text("實際權限為存取範圍與本人家庭角色的交集；帳號設定與家庭管理不在任何範圍內。")
            }

            Section("名稱") {
                TextField("名稱", text: $model.name, prompt: Text("例如：MuseBot 家庭群組"))
                    .focused($focusedField, equals: .name)
                    .submitLabel(.done)
                    .accessibilityIdentifier("thirdParty.pat.name")
                    .tapToFocus($focusedField, equals: .name)
            }

            Section {
                ForEach(ThirdPartyConnectModel.expiryPresets, id: \.self) { days in
                    let isSelected = model.customExpiryDay == nil && model.expiresInDays == days
                    Button {
                        isPickingCustomDate = false
                        model.chooseExpiryPreset(days)
                    } label: {
                        HStack {
                            Text(days == PersonalAccessToken.defaultExpiryDays ? "\(days) 天（建議）" : "\(days) 天")
                                .foregroundStyle(.primary)
                            Spacer()
                            if isSelected {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(Color.ciText)
                            }
                        }
                    }
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                    .accessibilityIdentifier("thirdParty.pat.expiry.\(days)")
                }

                let isCustomSelected = model.customExpiryDay != nil
                Button {
                    isPickingCustomDate = true
                    if model.customExpiryDay == nil {
                        model.chooseCustomExpiry(model.minimumCustomExpiryDay.addingDays(model.expiresInDays - 1))
                    }
                } label: {
                    HStack {
                        Text("自訂日期")
                            .foregroundStyle(.primary)
                        Spacer()
                        if let custom = model.customExpiryDay {
                            Text(custom.startOfDay.formatted(Date.FormatStyle.taipei(locale).year().month().day()))
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                            Image(systemName: "checkmark")
                                .foregroundStyle(Color.ciText)
                        }
                    }
                }
                .accessibilityAddTraits(isCustomSelected ? .isSelected : [])
                .accessibilityIdentifier("thirdParty.pat.expiry.custom")

                if isPickingCustomDate || model.customExpiryDay != nil {
                    DayPickerRow(
                        title: "到期日",
                        day: Binding(
                            get: { model.customExpiryDay ?? model.minimumCustomExpiryDay },
                            set: { model.chooseCustomExpiry($0) }
                        ),
                        minimum: model.minimumCustomExpiryDay,
                        maximum: model.maximumCustomExpiryDay
                    )
                    .accessibilityIdentifier("thirdParty.pat.expiry.picker")
                }
            } header: {
                Text("效期")
            } footer: {
                Text("效期為 1 至 90 天，閒置超過 90 天自動失效；每人最多同時持有 10 張有效權杖。")
            }

            Section {
                Label(
                    "若將權杖用於群組機器人（如 MuseBot），群組內成員等同使用你的權限，建議僅勾選「讀取帳務」。",
                    systemImage: "exclamationmark.triangle"
                )
                .font(.subheadline)
                .foregroundStyle(.secondary)
            }
        }
        .navigationTitle(model.recreatingToken == nil ? "個人存取權杖" : "重新建立存取權杖")
        .inlineNavigationTitle()
        .keyboardDismissal(clearing: $focusedField)
        .revealsError(model.errorMessage, clearing: $focusedField)
        .toolbar {
            if showsCloseButton {
                SheetCloseButton(action: onClose)
            }
            SheetConfirmButton(
                model.isSubmitting ? "建立中…" : "建立",
                isDisabled: !model.canSubmit,
                identifier: "thirdParty.pat.submit"
            ) {
                focusedField = nil
                Task { await model.submit() }
            }
        }
    }
}

/// PAT 建立完成頁:明文「只會顯示這一次」、本機限時(5 分鐘)複製、不含明文的 AI 設定指引、未複製離開攔截、重新建立撤銷舊權杖確認。
private struct PATCreatedView: View {
    @Bindable var model: ThirdPartyConnectModel
    let created: CreatedPersonalAccessToken
    let onDone: (Bool) -> Void
    @State private var isConfirmingUncopiedLeave = false
    @State private var isAskingRevokeOriginal = false
    @State private var copiedSecretFeedback = false
    @Environment(\.copiedFeedbackDuration) private var copiedFeedbackDuration

    var body: some View {
        List {
            if let finishError = model.finishErrorMessage {
                Section {
                    Label(finishError, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.red)
                }
            }

            Section {
                Text(model.mcpEndpointURL.absoluteString)
                    .font(.body.monospaced())
                    .textSelection(.enabled)
                CopyButton(title: "複製網址", copiedTitle: "已複製網址", text: model.mcpEndpointURL.absoluteString)
            } header: {
                Text("公開 MCP 網址")
            }

            Section {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        Text(created.name)
                            .font(.headline)
                        ConnectionBadge(label: "只會顯示這一次", style: .emphasized)
                    }
                    Text(created.token)
                        .font(.body.monospaced())
                        .textSelection(.enabled)
                        .accessibilityIdentifier("thirdParty.pat.secret")
                    PrimaryCapsuleButton(
                        title: copiedSecretFeedback ? "已複製存取權杖" : "複製存取權杖",
                        systemImage: copiedSecretFeedback ? "checkmark" : "doc.on.doc",
                        fillsWidth: true
                    ) {
                        copySensitiveToPasteboard(created.token)
                        model.markTokenCopied()
                        copiedSecretFeedback = true
                        Task {
                            try? await Task.sleep(for: copiedFeedbackDuration)
                            copiedSecretFeedback = false
                        }
                    }
                    .accessibilityIdentifier("thirdParty.pat.copySecret")
                }
                .padding(.vertical, 4)
            } header: {
                Text("個人存取權杖")
            } footer: {
                Text("存取權杖請貼進工具的連線設定欄位，不要直接貼進對話或提示詞。複製後僅保留於本機剪貼簿 5 分鐘。")
            }

            Section {
                Label(
                    "若將權杖用於群組機器人（如 MuseBot），群組內成員等同使用你的權限查詢或記帳。",
                    systemImage: "exclamationmark.triangle"
                )
                .font(.subheadline)
                .foregroundStyle(.secondary)
            }

            Section {
                CopyButton(title: "複製給 AI 的設定說明", copiedTitle: "已複製設定說明", text: model.patInstructions)
                    .accessibilityIdentifier("thirdParty.pat.copyInstructions")
            } header: {
                Text("給 AI 的設定說明")
            } footer: {
                Text("說明裡不含存取權杖明文，可安全貼給 AI 助理請它指引填寫位置。")
            }
        }
        .navigationTitle("存取權杖已建立")
        .inlineNavigationTitle()
        .navigationBarBackButtonHidden(true)
        .toolbar {
            SheetConfirmButton("完成", isDisabled: model.isFinishing, identifier: "thirdParty.pat.done") {
                handleDoneTapped()
            }
        }
        .alert("還沒複製存取權杖", isPresented: $isConfirmingUncopiedLeave) {
            Button("仍要離開", role: .destructive) {
                proceedAfterCopyCheck()
            }
            Button("返回複製", role: .cancel) {}
        } message: {
            Text("離開後就看不到完整的存取權杖，只能撤銷再建立一組。")
        }
        .alert(
            "撤銷舊的「\(model.recreatingToken?.name ?? "")」？",
            isPresented: $isAskingRevokeOriginal
        ) {
            Button("撤銷舊權杖", role: .destructive) {
                Task {
                    if await model.revokeOriginalToken() {
                        onDone(true)
                    }
                }
            }
            Button("先保留", role: .cancel) {
                onDone(false)
            }
        } message: {
            Text("「\(model.recreatingToken?.name ?? "")」會立即失去存取權，已經貼在工具裡的設定會失效，無法復原。也可以先保留，等新的權杖換進設定後再撤銷。")
        }
    }

    private func handleDoneTapped() {
        if model.shouldConfirmUncopiedLeave {
            isConfirmingUncopiedLeave = true
        } else {
            proceedAfterCopyCheck()
        }
    }

    private func proceedAfterCopyCheck() {
        if model.shouldAskRevokeOriginal {
            isAskingRevokeOriginal = true
        } else {
            onDone(false)
        }
    }
}
