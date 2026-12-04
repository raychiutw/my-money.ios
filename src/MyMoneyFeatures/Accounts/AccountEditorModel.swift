import Foundation
import MyMoneyDomain
import Observation

/// 新增或編輯資產帳戶的 sheet(parity.md「帳戶」)。
@MainActor
@Observable
public final class AccountEditorModel: Submitting {
    /// 新增時可以切換類型，切換後套用該類型的預設值;編輯時不能改類型(後端的 PUT 也不接受)。
    ///
    /// 不用 `didSet` 把值改回去:`@Observable` 會把屬性改寫成 setter,在 `didSet` 裡指派會無限遞迴。
    public var kind: AccountKind {
        get { storedKind }
        set {
            guard canChangeKind, newValue != storedKind else { return }
            storedKind = newValue
            applyDefaults(for: newValue)
        }
    }

    private var storedKind: AccountKind

    public var name = ""
    public var colorHex: String

    /// 現金錢包和銀行存款帳戶的餘額。信用卡不輸入已出帳待繳款(web 在 `82d9124` 拿掉了)。
    public var amountText = ""
    public var unbilledText = ""
    public var creditLimitText = ""
    public var statementDay: Int?
    public var paymentDueDay: Int?

    /// 信用卡的預設扣款帳戶(選填,上游 `3d09060`):繳款時預設帶入。`nil` 是「不綁定」。
    /// 綁定的帳戶不在選項裡(已刪除、這個範圍看不到)時顯示成不綁定,但**使用者沒動它就不送這個欄位**(後端保留原值)。
    public var paymentAccountID: AccountID? {
        get { storedPaymentAccountID }
        set {
            storedPaymentAccountID = newValue
            didChangePaymentAccount = true
        }
    }

    private var storedPaymentAccountID: AccountID?
    @ObservationIgnored private var didChangePaymentAccount = false

    /// 預設扣款帳戶的選項:目前帳戶範圍的活存帳戶。
    public let paymentAccountOptions: [BankAccount]

    /// 只有信用卡有預設扣款帳戶這一列。
    public var showsPaymentAccount: Bool { kind == .creditCard }

    public package(set) var errorMessage: String?
    public package(set) var isSaving = false

    public var title: String {
        (editingID == nil ? "新增" : "編輯") + kind.title
    }

    /// 信用卡沒有餘額欄：新增時已出帳待繳款送 0,編輯時照原值送回。
    public var showsAmountField: Bool { kind != .creditCard }

    public var amountLabel: String {
        kind == .cash ? "目前現金餘額" : "餘額"
    }

    /// 信用卡專用的未出帳款欄。
    public var unbilledLabel: String { "未出帳款" }

    /// 歸屬的兩個選項(web 的「帳戶屬性歸屬」),依序是個人私帳(預設)和家庭公帳,所有類型都一樣(上游 ADR 0014，#138;
    /// 之前依類型叫家庭共同基金、家庭信用卡)。
    public var ownershipChoices: [(isJointFund: Bool, title: String)] {
        [(false, OwnershipName.personal), (true, OwnershipName.household)]
    }

    public var canChangeKind: Bool { editingID == nil }

    @ObservationIgnored private let editingID: AccountID?

    /// 編輯信用卡時原本的已出帳待繳款(表單不能改，照原值送回);新增時是 0。
    @ObservationIgnored private var originalBilledDebt: Money = .zero

    /// 新增時隨機挑的代表色;現金錢包改用固定的綠色(見 `applyDefaults`)。
    @ObservationIgnored private var randomDefaultColor = ""

    /// 家庭共同基金(信用卡叫家庭信用卡)或個人私帳，所有類型都能設。編輯時帶入原本的標記：
    /// 後端的 PUT 沒收到 `is_joint` 會寫成 0。
    public var isJointFund: Bool

    /// 預留金帳戶與所屬主帳戶(上游 ADR 0048、#377):只有活存帳戶有。
    public var isReserve = false
    public var parentAccountID: AccountID?
    /// 所屬主帳戶的選項：其他不是預留金帳戶的活存帳戶(不含自己)。
    public let parentAccountOptions: [BankAccount]
    public var showsReserveSettings: Bool { kind == .bank }

    @ObservationIgnored private let repository: any AccountRepository
    @ObservationIgnored private let dataVersion: DataVersion

    public init(
        adding kind: AccountKind,
        bankAccounts: [BankAccount] = [],
        allBankAccounts: [BankAccount] = [],
        repository: any AccountRepository,
        dataVersion: DataVersion,
        randomColor: () -> String = AccountColors.random
    ) {
        storedKind = kind
        paymentAccountOptions = bankAccounts
        parentAccountOptions = allBankAccounts.filter { !$0.isReserve }
        randomDefaultColor = randomColor()
        colorHex = randomDefaultColor
        editingID = nil
        isJointFund = false
        self.repository = repository
        self.dataVersion = dataVersion
        applyDefaults(for: kind)
    }

    public init(
        editing account: Account, bankAccounts: [BankAccount] = [], allBankAccounts: [BankAccount] = [],
        repository: any AccountRepository, dataVersion: DataVersion
    ) {
        editingID = account.id
        paymentAccountOptions = bankAccounts
        parentAccountOptions = allBankAccounts.filter { !$0.isReserve && $0.id != account.id }
        self.repository = repository
        self.dataVersion = dataVersion
        switch account {
        case .cash(let wallet):
            storedKind = .cash
            name = wallet.name
            colorHex = wallet.colorHex
            amountText = Self.text(wallet.balance)
            isJointFund = wallet.isJointFund
        case .bank(let bank):
            storedKind = .bank
            name = bank.name
            colorHex = bank.colorHex
            amountText = Self.text(bank.balance)
            unbilledText = "0"
            isJointFund = bank.isJointFund
            isReserve = bank.isReserve
            parentAccountID = bank.parentAccountID
        case .creditCard(let card):
            storedKind = .creditCard
            name = card.name
            colorHex = card.colorHex
            originalBilledDebt = card.billedDebt
            unbilledText = Self.text(card.unbilledDebt)
            creditLimitText = card.creditLimit.map(Self.text) ?? ""
            statementDay = card.statementDay
            paymentDueDay = card.paymentDueDay
            isJointFund = card.isJointFund
            // 帶入原本的綁定,只改別的欄位儲存才不會把它清掉;綁定的活存帳戶不在選項裡(已刪除、或這個範圍看不到)就當作沒綁定。
            storedPaymentAccountID = card.paymentAccountID.flatMap { id in bankAccounts.contains { $0.id == id } ? id : nil }
        }
    }

    /// 儲存;成功時回傳 `true`(sheet 關閉),並遞增資料版本讓其他畫面重抓。
    public func save() async -> Bool {
        errorMessage = nil
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            errorMessage = "請輸入帳戶名稱"
            return false
        }
        let draft = draft(named: trimmedName)
        guard await submitting(failure: "儲存帳戶失敗", {
            if let editingID {
                try await repository.update(editingID, with: draft)
            } else {
                try await repository.create(draft)
            }
        }) != nil else { return false }
        dataVersion.bump()
        return true
    }

    private func draft(named name: String) -> AccountDraft {
        switch kind {
        case .cash:
            .cash(CashWalletDraft(
                name: name, colorHex: colorHex, balance: Self.money(amountText), isJointFund: isJointFund
            ))
        case .bank:
            .bank(BankAccountDraft(
                name: name, colorHex: colorHex, balance: Self.money(amountText), isJointFund: isJointFund,
                // 不是預留金就沒有所屬主帳戶(web 取消勾選時也清掉):否則後端照存，web 會把它縮排成子帳戶。
                isReserve: isReserve, parentAccountID: isReserve ? parentAccountID : nil
            ))
        case .creditCard:
            .creditCard(CreditCardDraft(
                name: name,
                colorHex: colorHex,
                billedDebt: originalBilledDebt,
                unbilledDebt: Self.money(unbilledText),
                creditLimit: Self.optionalMoney(creditLimitText),
                statementDay: statementDay,
                paymentDueDay: paymentDueDay,
                isJointFund: isJointFund,
                paymentAccount: paymentAccountSetting
            ))
        }
    }

    /// 編輯時使用者沒動過就是 `.unchanged`;新增、或動過:選了帳戶是 `.bank`,選「不綁定」是 `.none`(明確的 null)。
    private var paymentAccountSetting: PaymentAccountSetting {
        if editingID != nil, !didChangePaymentAccount { return .unchanged }
        return storedPaymentAccountID.map(PaymentAccountSetting.bank) ?? .none
    }

    /// 新增時各類型的預設值(web 的 handleOpenAdd)。web 預填的金額「0」在 iOS 是 placeholder,
    /// 欄位留空，存的時候一樣是 0:預填的「0」會讓游標停在 0 前面，輸入的數字接在 0 前面。
    private func applyDefaults(for kind: AccountKind) {
        unbilledText = ""
        colorHex = kind == .cash ? AccountColors.cashWallet : randomDefaultColor
        switch kind {
        case .cash, .bank:
            creditLimitText = ""
            statementDay = nil
            paymentDueDay = nil
            storedPaymentAccountID = nil
        case .creditCard:
            creditLimitText = "100000"
            statementDay = 15
            paymentDueDay = 5
        }
    }

    /// 跟 web 的 `parseFloat(x) || 0` 一樣：不是數字就當 0。
    private static func money(_ text: String) -> Money {
        optionalMoney(text) ?? .zero
    }

    /// 空白或不是數字時是 `nil`(信用額度選填)。
    private static func optionalMoney(_ text: String) -> Money? {
        Decimal(string: text.trimmingCharacters(in: .whitespaces), locale: Locale(identifier: "en_US_POSIX")).map(Money.init)
    }

    private static func text(_ money: Money) -> String {
        "\(money.amount)"
    }
}

/// 資產帳戶可選的 8 種代表色(web 的 ACCOUNT_COLORS),附 VoiceOver 念的名稱。
public enum AccountColors {
    public static let all: [(hex: String, name: String)] = [
        ("#FF8A8A", "珊瑚粉"),
        ("#FFD4A0", "杏桃"),
        ("#A8D8EA", "天空藍"),
        ("#95E1D3", "薄荷綠"),
        ("#F38181", "玫瑰紅"),
        ("#FCE38A", "檸檬黃"),
        ("#EAFFD0", "淺綠"),
        ("#C9D6FF", "薰衣草"),
    ]

    /// 新增現金錢包的預設色(web 的 `openAdd`),不在 8 色裡。
    public static let cashWallet = "#10B981"

    public static func random() -> String {
        all.randomElement()!.hex
    }
}
