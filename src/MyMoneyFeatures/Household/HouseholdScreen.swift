import MyMoneyDomain
import SwiftUI

/// 「家庭」tab:建立或用邀請碼加入;已加入時數字優先(#121):分攤建議大數字、各成員代墊長條圖與平均線、
/// 我的累計代墊／已報銷／待報銷、成員(名字、身分與數字)，邀請與離開在 toolbar(parity.md「家庭」、ADR-0004)。
///
/// 永遠顯示這個 tab(HIG:不要隱藏 tab);toolbar 有邀請(管理員)、離開與頭像按鈕。
struct HouseholdScreen: View {
    @Bindable var model: HouseholdModel
    @State private var isLeaveConfirming = false
    @State private var pendingRemoval: HouseholdMember?
    /// 成員詳細頁的路徑:⋯ 的「明細」「標記處理」程式推入。
    @State private var path: [MemberRoute] = []
    /// 成員列 ⋯ 的「沖銷」直接在家庭頁開報銷表單(#274)。
    @State private var reimbursement: ReimbursementModel?
    @State private var skeletonWidth: Double?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    private enum Field: Hashable { case createName, joinCode }
    @FocusState private var focusedField: Field?

    /// 點成員列推入成員的代墊詳細頁(#246)。
    private struct MemberRoute: Hashable {
        let memberID: UserID
        /// 從 ⋯ 的「標記處理」進來:詳細頁直接進勾選模式。
        var startsSelecting = false
    }

    var body: some View {
        NavigationStack(path: $path) {
            screen
                .navigationDestination(for: MemberRoute.self) { route in
                    MemberAdvanceScreen(model: model, memberID: route.memberID, startsSelecting: route.startsSelecting)
                }
        }
    }

    private var screen: some View {
        content
            .skeletonTransition(value: model.phase)
            .tabRootNavigation("家庭")
            .toolbar {
                // 邀請是對這個家庭的操作，放 toolbar(#248):只有家庭管理員(上游 ADR 0013，#132)。
                if model.household != nil, model.canInvite {
                    ToolbarItem(placement: .primaryAction) {
                        Button("邀請家庭成員", systemImage: "person.badge.plus") {
                            Task { await model.invite() }
                        }
                        .disabled(model.isInviting)
                        .accessibilityIdentifier("household.invite")
                    }
                }
                // 離開家庭是對這個家庭的破壞性操作，放右上方(#250);確認訊息掛在這顆按鈕上，泡泡的箭頭才指著它(#169)。
                // 無法用文字說清楚的圖示動作:VoiceOver 念「離開家庭」。toolbar 最多 3 顆(邀請、離開、頭像)。
                if model.household != nil {
                    ToolbarItem(placement: .primaryAction) {
                        Button("離開家庭", systemImage: "figure.walk.departure", role: .destructive) {
                            isLeaveConfirming = true
                        }
                        .accessibilityIdentifier("household.leave")
                        .confirmationDialog("離開家庭", isPresented: $isLeaveConfirming, titleVisibility: .visible) {
                            Button("離開", role: .destructive) {
                                Task { await model.leave() }
                            }
                            Button("取消", role: .cancel) {}
                        } message: {
                            Text(model.leaveConfirmation)
                        }
                    }
                }
                AccountToolbarItem()
            }
            .task { await model.load() }
            .sheet(item: $model.invitation) { invitation in
                InvitationSheet(invitation: invitation, expiry: model.expiryText(of: invitation))
            }
            // 移除成員是從列上滑出或長按選單觸發的,沒有按鈕可以當錨點:用 alert(置中,不會指到不相關的列，#169)。
            .alert(
                "移除成員",
                isPresented: Binding(get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } }),
                presenting: pendingRemoval
            ) { member in
                Button("移除", role: .destructive) {
                    Task { await model.remove(member) }
                }
                Button("取消", role: .cancel) {}
            } message: { member in
                Text(model.removeConfirmation(for: member))
            }
            .errorAlert("無法完成", message: model.alertMessage) { model.alertMessage = nil }
            .sheet(item: $reimbursement) { reimbursement in
                ReimbursementView(model: reimbursement) { message in
                    model.noticeMessage = message
                    Task { await model.load() }
                }
            }
            // 撥款報銷成功的訊息:在家庭頁開的表單由家庭頁顯示;詳細頁推在上面時由詳細頁顯示(兩邊不同時跳)。
            .alert(
                "完成",
                isPresented: Binding(
                    get: { model.noticeMessage != nil && path.isEmpty },
                    set: { if !$0 { model.noticeMessage = nil } }
                )
            ) {
                Button("好") {}
            } message: {
                Text(model.noticeMessage ?? "")
            }
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .loading:
            // 跟著實際內容(#204):上次載入時有沒有家庭、幾位成員、有沒有我的代墊統計;沒有記錄時畫成還沒加入。
            switch model.skeletonShape {
            case .notJoined:
                notJoinedSkeleton
            case .joined(let members, let hasMyAdvance):
                joinedSkeleton(members: members, hasMyAdvance: hasMyAdvance)
            }
        case .failed(let message):
            ContentUnavailableView {
                Label("無法載入家庭", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            } actions: {
                GlassCapsuleButton(title: "重試") {
                    Task { await model.load() }
                }
            }
        case .loaded:
            if let household = model.household {
                joined(household)
            } else {
                notJoined
            }
        }
    }

    /// 還沒加入家庭的骨架:兩個表單的形狀(建立家庭、用邀請碼加入),跟真實的 `notJoined` 一樣。
    private var notJoinedSkeleton: some View {
        Form {
            Section("建立家庭") {
                LabeledContent("名稱") { Text("例如：溫馨小家庭") }
                    .skeletonAnnouncement()
                Text("建立").frame(maxWidth: .infinity).padding(.vertical, 10)
                    .skeletonRow()
            }
            .skeletonCell("household.skeleton.notJoined")
            Section("用邀請碼加入") {
                LabeledContent("邀請碼") { Text(verbatim: "FAM-XXXX") }
                    .skeletonRow()
                Text("加入").frame(maxWidth: .infinity).padding(.vertical, 10)
                    .skeletonRow()
            }
        }
    }

    /// 已加入家庭的骨架:家庭名稱、分攤建議與圖、(我的代墊三格磚)、成員列。
    private func joinedSkeleton(members: Int, hasMyAdvance: Bool) -> some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 16) {
                    BigNumber(title: "分攤建議", amount: .plain(Skeleton.amount))
                    SkeletonChart(height: 160)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .skeletonAnnouncement()
                .clearListRow()
            }
            if hasMyAdvance {
                Section {
                    NumberTileRow(forcedSingleColumn: tileMemoryChoice) {
                        ForEach(["累計代墊", "已報銷", "待報銷"], id: \.self) { title in
                            NumberTile(title: title, amount: .plain(Skeleton.tileAmount))
                                .skeletonCell("household.skeleton.tile.\(title)")
                        }
                    }
                    .onGeometryChange(for: Double.self) { $0.size.width } action: { skeletonWidth = $0 }
                    .clearListRow()
                    .skeletonRow()
                }
            }
            SkeletonSection(title: "成員", count: max(members, 1)) { SkeletonItemRow() }
        }
    }

    private var tileMemoryChoice: Bool? {
        model.skeletonMemory.arrangement(forWidth: skeletonWidth, sizeKey: String(describing: dynamicTypeSize), for: "tiles")
    }

    private var notJoined: some View {
        Form {
            // 建立和加入是兩條互斥的路，各一個 Section、一個欄位、一顆按鈕。欄位要有看得見的標籤，placeholder 只放範例(DESIGN.md「列與欄位」第 8 條，#78)。
            // 按鈕用 bordered prominent:停用時仍然看得出是按鈕，不會跟欄位的 placeholder 一樣只剩灰字(研究 §9)。
            Section("建立家庭") {
                LabeledContent("名稱") {
                    TextField("家庭名稱", text: $model.createName, prompt: Text("例如：溫馨小家庭"))
                        .focused($focusedField, equals: .createName)
                        .accessibilityIdentifier("household.createName")
                }
                .tapToFocus($focusedField, equals: .createName)
                PrimaryCapsuleButton(title: "建立", fillsWidth: true) {
                    Task { await model.create() }
                }
                .disabled(!model.canCreate)
                .accessibilityIdentifier("household.create")
            }

            // 邀請碼的格式只放在 placeholder,不另外寫說明(parity 刻意偏離第 14、43 項)。
            Section("用邀請碼加入") {
                LabeledContent("邀請碼") {
                    TextField("邀請碼", text: $model.joinCode, prompt: Text(verbatim: "FAM-XXXX"))
                        .autocorrectionDisabled()
                        .focused($focusedField, equals: .joinCode)
                        .accessibilityIdentifier("household.joinCode")
                }
                .tapToFocus($focusedField, equals: .joinCode)
                PrimaryCapsuleButton(title: "加入", fillsWidth: true) {
                    Task { await model.join() }
                }
                .disabled(!model.canJoin)
                .accessibilityIdentifier("household.join")
            }
        }
    }

    private func joined(_ household: Household) -> some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 2) {
                    Text(household.name)
                        .font(.title3.bold())
                    Text("我的角色：\(household.myRole.title) · \(model.memberCountText)")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
                .padding(.horizontal, 8)
                .clearListRow()
                HouseholdHero(model: model)
                    .clearListRow()
            }
            .compactSectionSpacing()

            if let mine = model.myAdvance {
                Section {
                    MyAdvanceTiles(advance: mine, memory: model.skeletonMemory)
                        .clearListRow()
                }
            }

            membersSection
        }
    }
}

extension HouseholdScreen {
    /// 成員(#121、#246):每位成員一列，只有名字、身分和數字(待報銷);有代墊統計的成員點進去是代墊詳細頁
    /// (代墊統計、待報銷明細、報銷沖帳紀錄、報銷沖帳)。家庭管理員往左滑可以移除一般成員。
    private var membersSection: some View {
        Section("成員") {
            let members = model.household?.members ?? []
            ForEach(members) { member in
                let advance = model.advance(of: member.userID)
                let menuItems = model.memberMenuItems(for: member, advance: advance)
                memberRow(name: member.name, role: member.role, advance: advance, id: member.userID, reservesMenuSpace: !menuItems.isEmpty)
                    .overlayMoreMenu(
                        label: "\(member.name)的更多動作", identifier: "household.more.\(member.userID.rawValue)",
                        alignment: dynamicTypeSize.isAccessibilitySize ? .topTrailing : .trailing,
                        isShown: !menuItems.isEmpty, glyphAtTrailingEdge: true
                    ) {
                        memberMenu(menuItems, memberID: member.userID, member: member, advance: advance)
                    }
                    .swipeActions {
                        if model.canRemove(member) {
                            DestructiveSwipeButton("移除", systemImage: "person.badge.minus") { pendingRemoval = member }
                        }
                    }
            }
            // 代墊統計裡有、名冊裡沒有的人(例如剛離開家庭的成員):照樣列出，沒有身分。
            ForEach(model.advances.filter { advance in !members.contains { $0.userID == advance.memberID } }) { advance in
                let menuItems = model.memberMenuItems(for: nil, advance: advance)
                memberRow(name: advance.memberName, role: nil, advance: advance, id: advance.memberID, reservesMenuSpace: !menuItems.isEmpty)
                    .overlayMoreMenu(
                        label: "\(advance.memberName)的更多動作", identifier: "household.more.\(advance.memberID.rawValue)",
                        alignment: dynamicTypeSize.isAccessibilitySize ? .topTrailing : .trailing,
                        isShown: !menuItems.isEmpty, glyphAtTrailingEdge: true
                    ) {
                        memberMenu(menuItems, memberID: advance.memberID, member: nil, advance: advance)
                    }
            }
        }
    }

    /// ⋯ 選單(#274):明細、沖銷、標記處理，最後是破壞性的移除;項目與順序由 model 決定。
    @ViewBuilder
    private func memberMenu(
        _ items: [MemberMenuItem], memberID: UserID, member: HouseholdMember?, advance: HouseholdAdvance?
    ) -> some View {
        ForEach(items, id: \.self) { item in
            switch item {
            case .details:
                Button("明細", systemImage: "list.bullet.rectangle") { path.append(MemberRoute(memberID: memberID)) }
                    .accessibilityIdentifier("household.menu.details")
            case .reimburse:
                Button(advance.map { model.reimburseActionTitle(for: $0) } ?? Terms.reimburse, systemImage: "arrow.left.arrow.right") {
                    if let advance { reimbursement = model.makeReimbursement(for: advance) }
                }
                .accessibilityIdentifier("household.menu.reimburse")
            case .markSettled:
                Button("標記處理", systemImage: "checkmark.circle") {
                    path.append(MemberRoute(memberID: memberID, startsSelecting: true))
                }
                .accessibilityIdentifier("household.menu.markSettled")
            case .remove:
                if let member { Button("移除", systemImage: "person.badge.minus", role: .destructive) { pendingRemoval = member } }
            }
        }
    }

    @ViewBuilder
    private func memberRow(
        name: String, role: HouseholdRole?, advance: HouseholdAdvance?, id: UserID, reservesMenuSpace: Bool = false
    ) -> some View {
        // ⋯ 蓋在右側:讓出 44pt 的位置，待報銷金額才不被壓到。
        let menuSpace: CGFloat = reservesMenuSpace ? 56 : 0
        if advance != nil {
            // 不用 NavigationLink:它會自己畫右邊的「>」,而這一列右側已經有 ⋯ 選單(#291)。點整列仍進明細。
            Button {
                path.append(MemberRoute(memberID: id))
            } label: {
                MemberRow(name: name, role: role, advance: advance, reservedTrailing: menuSpace, colorKey: id.rawValue)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("household.member.\(id.rawValue)")
            .accessibilityHint("查看代墊明細")
        } else {
            MemberRow(name: name, role: role, advance: advance, reservedTrailing: menuSpace, colorKey: id.rawValue)
        }
    }
}

/// 成員的一列(#121):名稱開頭字、名字、身分(家庭管理員或一般成員)與待報銷的數字(已結清時是「已結清」加勾勾);
/// 家庭公帳代墊的累計與已報銷在我的數字磚(自己)與代墊明細(每個人)。
/// 放不下時(大字級)改成上下堆疊，金額單行。VoiceOver 念一句完整的話，跟以前的代墊摘要列一樣，最後多身分。
private struct MemberRow: View {
    let name: String
    /// 身分(家庭管理員或一般成員);不在名冊裡的人是 `nil`。畫面上寫短名稱，VoiceOver 念完整的。
    let role: HouseholdRole?
    /// 這位成員的代墊統計;後端沒有這位成員的紀錄時是 `nil`。
    let advance: HouseholdAdvance?
    /// 右邊留給 ⋯ 的寬度(#274):一般字級留在待報銷金額後面;無障礙字級 ⋯ 在右上角，只讓第一排(頭像與名字)讓位，
    /// 最下面一行的金額照舊靠右(#149)。
    var reservedTrailing: CGFloat = 0
    /// 頭像顏色的依據(使用者 ID,#307)。
    var colorKey = ""

    /// 圓形頭像跟著字級放大，大字級時開頭字才放得進去。
    @ScaledMetric(relativeTo: .headline) private var avatarSize: CGFloat = 40
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        // 結構只跟字級走、不跟名字長短走(#248):無障礙字級上下堆疊，其他字級一律名字在左、待報銷在右。
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 12) {
                        avatar
                        names
                    }
                    .padding(.trailing, reservedTrailing)
                    // 堆疊時待報銷金額在最下面一行、靠右(#149)。
                    pending
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
            } else {
                HStack(spacing: 12) {
                    avatar
                    names
                    Spacer(minLength: 8)
                    pending
                        .padding(.trailing, reservedTrailing)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spokenText)
    }

    private var avatar: some View {
        let swatch = MemberAvatarColor.swatch(for: colorKey)
        return Text(name.first.map { String($0).uppercased() } ?? "?")
            .font(.headline)
            .frame(width: avatarSize, height: avatarSize)
            .foregroundStyle(swatch.letter.color)
            .background(Circle().fill(swatch.fill.color))
    }

    private var names: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(name)
                .font(.headline)
            if let role {
                Text(role.memberRowTitle)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var pending: some View {
        if let advance {
            if advance.isOffsetPending {
                // 公帳退款比待報銷的支出多:留待之後的代墊沖抵(綠色,不是欠款)。
                VStack(alignment: .trailing, spacing: 2) {
                    Text("公帳待抵扣")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    AmountText(.inflow(.zero - advance.pendingReimbursement))
                        .font(.headline)
                        .monospacedDigit()
                        .lineLimit(1)
                        .fixedSize()
                }
            } else if advance.isSettled {
                Label("已結清", systemImage: "checkmark.circle")
                    .font(.subheadline)
                    .foregroundStyle(.green)
            } else {
                VStack(alignment: .trailing, spacing: 2) {
                    Text("待報銷")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    AmountText(.outflow(advance.pendingReimbursement))
                        .font(.headline)
                        .monospacedDigit()
                        .lineLimit(1)
                        .fixedSize()
                }
            }
        }
    }

    /// 例如「小明,有待請款代墊,累計公帳墊付 250 元,已獲撥款報銷 0 元,待報銷 250 元,家庭管理員」;已結清是「已全數結清」。
    private var spokenText: String {
        guard let advance else { return [name, role?.title].compactMap { $0 }.joined(separator: ",") }
        return ["\(advance.memberName)", advance.statusTitle,
                "累計公帳墊付 \(advance.totalAdvanced.spokenText)", "已獲撥款報銷 \(advance.totalReimbursed.spokenText)",
                "待報銷 \(advance.pendingReimbursement.spokenText)", role?.title]
            .compactMap { $0 }.joined(separator: ",")
    }
}

/// 剛產生的邀請碼：邀請碼、有效期限(系統格式，台灣時間)與「複製」。
private struct InvitationSheet: View {
    let invitation: HouseholdInvitation
    /// 有效期限(畫面 model 依系統格式產生，台灣時間)。
    let expiry: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(invitation.code)
                        .font(.largeTitle.monospaced().bold())
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity)
                        .accessibilityIdentifier("household.invitationCode")
                    CopyButton(text: invitation.code)
                        .accessibilityIdentifier("household.copy")
                } footer: {
                    // 只留有效期限(資料);怎麼使用邀請碼不另外說明(DESIGN.md「說明文字」)。
                    Text("有效期限：\(expiry)")
                }
            }
            .navigationTitle("邀請家庭成員")
            .inlineNavigationTitle()
            .toolbar {
                SheetConfirmButton("完成", identifier: "household.invitation.done") { dismiss() }
            }
        }
        .presentationDetents([.medium])
    }
}
