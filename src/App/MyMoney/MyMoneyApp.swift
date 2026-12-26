import MyMoneyAPI
import MyMoneyDomain
import MyMoneyFeatures
import SwiftUI
import UIKit
#if DEBUG
// 只有 Debug 的 `-uiTesting` 會用到 in-memory repository;Release(TestFlight)不引用。
import MyMoneyTestSupport
#endif

/// 唯一的 composition root:依啟動參數組裝 live 依賴或 UI 測試用的 in-memory 依賴。
@main
struct MyMoneyApp: App {
    private let session: AppSession
    private let login: LoginModel
    private let signOut: SignOutModel
    private let accountDeletion: AccountDeletionModel
    private let signedIn: SignedInScreens
    /// App 鎖(#298):生物辨識鎖,純本機。
    private let appLock: AppLockModel
    /// 「我的」的外觀設定，套到整個 app(包含登入頁、sheet 和 alert)。
    private let appearance: AppearanceSetting
    /// UI 測試拉長「已複製」的顯示時間(見 `copiedFeedbackDuration`);`nil` 是沿用預設值。
    ///
    /// 不要在 `init()` 建立 `EnvironmentValues()` 來取預設值：這麼早建立會讓整個 app 的
    /// accent 色變回系統藍(TestFlight 1.0 (36381212551) 的標題、按鈕都是藍的)。
    private let copiedFeedbackOverride: Duration?
    /// UI 測試要量骨架屏的版面(#201):骨架不對 VoiceOver 隱藏。一般使用者永遠是 `false`。
    private let exposesSkeleton: Bool
    /// UI 測試要量收支明細列裡每個部分的位置(#246)。一般使用者永遠是 `false`。
    private let exposesRowParts: Bool
    @UIApplicationDelegateAdaptor private var appDelegate: AppDelegate
    /// 鎖畫面與隱私遮罩的獨立 window(蓋得住 sheet 與 alert)。
    private let lockWindow = AppLockWindowPresenter()
    /// body 文字樣式在預設 Dynamic Type 字級(Large)的點數,算登入頁 `font_scale` 的分母。
    private static let bodyDefaultPointSize: CGFloat = 17

    init() {
        #if DEBUG
        // UI 測試不連網路：改用 in-memory repository。session 仍存在 Keychain
        // (另一個 service,不碰真的 session),才驗證得到「重開 app 直接進入 tab 外殼」。
        // 只在 Debug 生效,Release(TestFlight)不理會 -uiTesting。
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("-uiTesting") {
            let keychain = KeychainSessionStorage(service: "com.raychiu.mymoney.session.ui-testing")
            // 總覽選過的視角、外觀也另外存，每個 UI 測試從預設值開始。
            let defaultsSuite = "com.raychiu.mymoney.ui-testing"
            let defaults = UserDefaults(suiteName: defaultsSuite) ?? .standard
            if arguments.contains("-resetSession") {
                keychain.clear()
                defaults.removePersistentDomain(forName: defaultsSuite)
            }
            // `-uiTestingProtectedSession`:範例帳號已綁定 Face ID 登入(#364 登出保留與登入入口頁)。受保護的 Keychain 讀取會跳真的刷臉,
            // 改存在記憶體、用假刷臉(一律通過);重開 app 不保留。
            let storage: any SessionStorage = arguments.contains("-uiTestingProtectedSession")
                ? InMemorySessionStorage(session: InMemoryAuthRepository.Member.sample.session, protection: .biometric)
                : keychain
            // `-uiTestingAppLock`:範例帳號開著 App 鎖(重啟讀回 session 就會鎖);`-uiTestingAuthResult cancel|fail|unavailable`:假驗證器的結果(預設成功)。
            let fakeResult: DeviceAuthResult = switch UserDefaults.standard.string(forKey: "uiTestingAuthResult") {
            case "cancel": .cancelled
            case "fail": .failed
            case "unavailable": .unavailable
            default: .success
            }
            // 假驗證器預設「這支裝置不能驗證」:登入後不會跳出「要不要開啟 Face ID」的詢問,不干擾其他 UI 測試;
            // `-uiTestingBiometry`(或 `-uiTestingAppLock`)才當作有 Face ID。
            let hasBiometry = arguments.contains("-uiTestingBiometry") || arguments.contains("-uiTestingAppLock")
            // `-uiTestingLockGrace N`:離開 app 滿 N 秒再回來就鎖(預設 60 秒,UI 測試縮短才測得到)。
            let grace = UserDefaults.standard.string(forKey: "uiTestingLockGrace").flatMap(TimeInterval.init) ?? AppLockModel.gracePeriod
            let deviceAuthenticator = FakeDeviceAuthenticator(capability: hasBiometry ? .faceID : .unavailable, result: fakeResult)
            session = AppSession(storage: storage, authenticator: deviceAuthenticator)
            appLock = AppLockModel(authenticator: deviceAuthenticator, defaults: defaults, gracePeriod: grace)
            if arguments.contains("-uiTestingAppLock") {
                appLock.setEnabledWithoutAuthentication(true, for: InMemoryAuthRepository.Member.sample.user.id)
            }
            appearance = AppearanceSetting(defaults: defaults)
            // `-uiTestingDark`:用 app 自己的外觀設定切深色(`-AppleInterfaceStyle` 對 app 的 window 樣式沒有作用,實測)。
            if arguments.contains("-uiTestingDark") { appearance.appearance = .dark }
            // 未登入時自動「開登入視窗」不開系統視窗，直接以範例帳號登入(#334、#356)。
            // `-uiTestingSignInResults ok,cancel,fail`:依序每次登入的結果(用完都成功);fail 讓未登入畫面停在錯誤與「重試」。
            let signInErrors: [(any Error)?] = (UserDefaults.standard.string(forKey: "uiTestingSignInResults") ?? "")
                .split(separator: ",").map { result in
                    switch result {
                    case "cancel": CancellationError()
                    case "fail": RepositoryError.rejected("無法連線到伺服器")
                    default: nil
                    }
                }
            // `-uiTestingSlowSignIn`:每次登入先等 3 秒,看得到入口頁離開、登入視窗開著的期間(#367;XCUITest 約每秒才查一次畫面)。
            let auth = InMemoryAuthRepository(
                members: [.sample], signInErrors: signInErrors,
                signInDelay: arguments.contains("-uiTestingSlowSignIn") ? .seconds(3) : nil
            )
            login = LoginModel(auth: auth, session: session)
            signOut = SignOutModel(auth: auth, session: session)
            accountDeletion = AccountDeletionModel(auth: auth, session: session)
            // `-uiTestingFamilyEntries`:家人(小美)記的公帳交易、建立的家庭共同基金、替家庭代墊的個人信用卡(版型、編輯權限防呆與私卡代墊的 UI 測試)。
            let includesFamily = arguments.contains("-uiTestingFamilyEntries")
            // `-uiTestingHoldOverview`:帳戶查詢停 30 秒才放行(登入要打字,啟動後十幾秒才進到總覽),總覽的骨架屏停留夠久,UI 測試才量得到(#201)。
            // `-uiTestingHoldHousehold`:家庭查詢同樣停住(家庭頁骨架,#204)。
            // `-uiTestingHoldAccountsAfter N`:前 N 次帳戶查詢照常,第 N+1 次起才停住——帳戶頁已載入、表單內才載入選項的情境(#255)。
            let holdAfter = UserDefaults.standard.string(forKey: "uiTestingHoldAccountsAfter").flatMap(Int.init)
            let holdsAccounts = arguments.contains("-uiTestingHoldOverview") || holdAfter != nil
            let holdsHousehold = arguments.contains("-uiTestingHoldHousehold")
            // 每次查詢先等 30 秒(不用 Gate:切 tab 取消一個等待者會放行所有等待者,別的畫面就提早載入完成)。
            let hold = Duration.seconds(30)
            // `-uiTestingCardNoStatementDay`:多一張沒設結帳日的信用卡(出帳作業要先請使用者設定結帳日)。
            let extraCards = SampleAccounts.extraAccounts(noStatementDayCard: arguments.contains("-uiTestingCardNoStatementDay"))
            // `-uiTestingCardBoundBank`:範例信用卡綁定「iOS 測試存款」為預設扣款帳戶(上游 `3d09060`)。
            let baseAccounts = SampleAccounts.all(withBoundCard: arguments.contains("-uiTestingCardBoundBank"))
            // `-uiTestingNegativeAvailable`:淨可用餘額是負的(預測的最低餘額仍不是負的),首頁走勢線的說明(#321)。
            let balanceSummary = arguments.contains("-uiTestingNegativeAvailable") ? SampleAccounts.negativeAvailableSummary : SampleAccounts.summary
            let accounts = includesFamily
                ? InMemoryAccountRepository(
                    accounts: baseAccounts + extraCards + [.bank(SampleAccounts.meiJointFund), .creditCard(SampleAccounts.meiCardAdvance)],
                    summary: balanceSummary, statementPreviews: SampleAccounts.statementPreviews,
                    reconcilePreviews: SampleAccounts.reconcilePreviews,
                    loadDelay: holdsAccounts ? hold : nil, loadDelayStartsAfter: holdAfter ?? 0
                )
                : InMemoryAccountRepository(
                    accounts: baseAccounts + extraCards, summary: balanceSummary,
                    statementPreviews: SampleAccounts.statementPreviews, reconcilePreviews: SampleAccounts.reconcilePreviews,
                    loadDelay: holdsAccounts ? hold : nil,
                    loadDelayStartsAfter: holdAfter ?? 0
                )
            // `-uiTestingCardBilling`:信用卡的「已出帳」「延至下期」兩筆消費(收支明細列的帳單狀態標籤)。
            // `-uiTestingLongRows`:列版面最長的內容組合(公帳三態、長帳戶名稱、長記帳人、長標題的系統紀錄,#246)。
            // `-uiTestingManyTransactions`:本月再多 45 筆(每頁 20 筆要分三頁載入,#317);越舊的編號越小,「分頁測試0」在最後一頁。
            let manyToday = CalendarDay.today()
            let manyTransactions: [MyMoneyDomain.Transaction] = arguments.contains("-uiTestingManyTransactions")
                ? (0..<45).map { index in
                    MyMoneyDomain.Transaction(
                        id: TransactionID("many-\(index)"), accountID: SampleAccounts.savings.id, accountName: SampleAccounts.savings.name,
                        type: .expense, category: .dining, amount: Money(10), note: "分頁測試\(index)",
                        date: manyToday.firstOfMonth.addingDays(index * manyToday.day / 45), isShared: false, recorderName: "小明"
                    )
                }
                : []
            let transactions = InMemoryTransactionRepository(transactions: SampleTransactions.makeForToday(
                includeFamilyEntries: includesFamily, includeCardBilling: arguments.contains("-uiTestingCardBilling"),
                includeLongRows: arguments.contains("-uiTestingLongRows")
            ) + manyTransactions)
            let recurring = InMemoryRecurringRepository.sample(includesFamilyEntries: includesFamily)
            let quickPresets = InMemoryQuickEntryPresetRepository.sample()
            let goals = InMemorySavingsGoalRepository.sample()
            // 截圖巡覽要看 16 種分類的圓餅圖，其他 UI 測試用預設的 3 種。
            let statistics = arguments.contains("-uiTestingManyCategories")
                ? InMemoryStatisticsRepository.sampleWithEveryCategoryForToday(transactions: transactions)
                : InMemoryStatisticsRepository.sampleForToday(transactions: transactions)
            // 截圖巡覽要看走勢圖跨過零線的紅色段落，其他 UI 測試用不透支的預設範例。
            let forecast = arguments.contains("-uiTestingOverdraftForecast")
                ? InMemoryForecastRepository.overdraftSampleForToday()
                : InMemoryForecastRepository.sampleForToday()
            // 建立家庭之後，範例帳號有一筆用個人現金錢包墊付的晚餐 250,小美待報銷 600(撥款報銷的 UI 測試)。
            // `-uiTestingAdvanceStates`:各種狀態都有的代墊(公帳退款負項、信用卡出帳標示、已結清與已額外處理、溢撥、公帳待抵扣;上游 ADR 0027、0029)。
            let advances = arguments.contains("-uiTestingAdvanceStates")
                ? [InMemoryHouseholdRepository.myAdvanceWithStates, InMemoryHouseholdRepository.meiOffsetAdvance]
                : [InMemoryHouseholdRepository.myPendingAdvance, InMemoryHouseholdRepository.meiPendingAdvance]
            // 截圖巡覽要看已加入家庭的畫面，又不能在大字級打字建立家庭:啟動時就已加入(巡覽再用「離開家庭」拍建立與加入)。
            // `-uiTestingMemberRole`:範例帳號是一般成員(小美才是家庭管理員)，驗證邀請與撥款報銷的權限防呆(#132)。
            let household = arguments.contains("-uiTestingJoinedHousehold") || arguments.contains("-uiTestingMemberRole")
                ? InMemoryHouseholdRepository.sample(
                    myRole: arguments.contains("-uiTestingMemberRole") ? .member : .admin, advances: advances,
                    loadDelay: holdsHousehold ? hold : nil,
                    // `-uiTestingAdvanceHistoryPaging`:已結清與報銷單每批 1 筆(上游 ADR 0051 的「載入更多」)。
                    historyPageSize: arguments.contains("-uiTestingAdvanceHistoryPaging") ? 1 : nil
                )
                : InMemoryHouseholdRepository(household: nil, advances: advances, loadDelay: holdsHousehold ? hold : nil)
            // `-uiTestingHoldScreens`:記帳、統計、預測、週期收支、儲蓄目標的查詢各先等 30 秒(核對骨架屏,#204)。
            if arguments.contains("-uiTestingHoldScreens") {
                Task {
                    await transactions.setLoadDelay(hold)
                    await statistics.setLoadDelay(hold)
                    await forecast.setLoadDelay(hold)
                    await recurring.setLoadDelay(hold)
                    await goals.setLoadDelay(hold)
                }
            }
            let bot = InMemoryBotRepository.sample()
            let security = InMemoryAccountSecurityRepository.sample(includeThirdParty: true)
            let passkeys = InMemoryPasskeyRepository.sample()
            let personalAccessTokens = InMemoryPersonalAccessTokenRepository.sample()
            signedIn = SignedInScreens { user in
                MainScreens(
                    currentUser: user.id,
                    accountRepository: accounts, transactionRepository: transactions, recurringRepository: recurring,
                    quickEntryPresetRepository: quickPresets,
                    savingsGoalRepository: goals, statisticsRepository: statistics, forecastRepository: forecast,
                    householdRepository: household, botRepository: bot, accountSecurityRepository: security,
                    passkeyRepository: passkeys, personalAccessTokenRepository: personalAccessTokens, defaults: defaults
                )
            }
            copiedFeedbackOverride = .seconds(30)
            exposesSkeleton = true
            // `-uiTestingRowParts`:收支明細列不合成一個元素，圖示、標題、次要文字、金額、帳戶各自可查詢(量版面用,#246)。
            exposesRowParts = arguments.contains("-uiTestingRowParts")
            return
        }
        #endif
        // 舊版「Face ID 登入」存的帳密已無用途,升級後刪掉(#336)。
        LegacyCredentials.delete()
        let deviceAuthenticator = LiveDeviceAuthenticator()
        // 權杖綁定這台的 DPoP 金鑰(實機在 Secure Enclave,#337);受保護的 session 失效時保存一併刪掉金鑰。
        let dpopKeys = KeychainDPoPKeyStore(service: "com.raychiu.mymoney.dpop")
        session = AppSession(
            storage: KeychainSessionStorage(service: "com.raychiu.mymoney.session", dpopKeys: dpopKeys),
            authenticator: deviceAuthenticator
        )
        appLock = AppLockModel(authenticator: deviceAuthenticator, defaults: .standard)
        appearance = AppearanceSetting(defaults: .standard)
        // APIClient 透過 session 取得存取權杖,並在 401 帶 `WWW-Authenticate: … invalid_token` 時讓 session 回到登入頁。
        // User-Agent 帶裝置型號:後端依它把登入裝置顯示成「iPhone／iPad · My Money App」。
        let client = APIClient(session: session, deviceModel: UIDevice.current.model, dpopKeys: dpopKeys)
        let passkeyAuthenticator = LivePasskeyAuthenticator()
        // 登入頁跟著這台的生物辨識種類顯示「用 Face ID 登入」按鈕(#353),字級跟著 Dynamic Type 放大(#344)。
        let auth = LiveAuthRepository(
            client: client, browser: LiveBrowserAuthorizer(),
            loginPage: { @MainActor in
                LoginPageAppearance(
                    biometry: await deviceAuthenticator.capability(),
                    fontScale: UIFontMetrics(forTextStyle: .body).scaledValue(for: Self.bodyDefaultPointSize) / Self.bodyDefaultPointSize
                )
            }
        )
        login = LoginModel(auth: auth, session: session)
        signOut = SignOutModel(auth: auth, session: session)
        accountDeletion = AccountDeletionModel(auth: auth, session: session)
        let accounts = LiveAccountRepository(client: client)
        let transactions = LiveTransactionRepository(client: client)
        let recurring = LiveRecurringRepository(client: client)
        let quickPresets = LiveQuickEntryPresetRepository(client: client)
        let goals = LiveSavingsGoalRepository(client: client)
        let statistics = LiveStatisticsRepository(client: client)
        let forecast = LiveForecastRepository(client: client)
        let household = LiveHouseholdRepository(client: client)
        let bot = LiveBotRepository(client: client)
        let security = LiveAccountSecurityRepository(client: client)
        let passkeys = LivePasskeyRepository(client: client, authenticator: passkeyAuthenticator)
        let personalAccessTokens = LivePersonalAccessTokenRepository(client: client)
        // 登入後的畫面 model:每次有人登入時重建一份(見 `SignedInScreens`),
        // 資料版本也是每個 session 一份，這個 session 的所有畫面共用。
        signedIn = SignedInScreens { user in
            MainScreens(
                currentUser: user.id,
                accountRepository: accounts, transactionRepository: transactions, recurringRepository: recurring,
                quickEntryPresetRepository: quickPresets,
                savingsGoalRepository: goals, statisticsRepository: statistics, forecastRepository: forecast,
                householdRepository: household, botRepository: bot, accountSecurityRepository: security,
                passkeyRepository: passkeys, personalAccessTokenRepository: personalAccessTokens
            )
        }
        copiedFeedbackOverride = nil
        exposesSkeleton = false
        exposesRowParts = false
    }

    var body: some Scene {
        WindowGroup {
            RootView(login: login, signedIn: signedIn, appLock: appLock)
                .environment(session)
                .environment(appearance)
                .environment(appLock)
                .environment(signOut)
                .task { lockWindow.start(appLock: appLock) }
                .environment(accountDeletion)
                .environment(\.appVersion, AppVersion(infoDictionary: Bundle.main.infoDictionary))
                .environment(\.exposesSkeletonToAccessibility, exposesSkeleton)
                .environment(\.exposesRowPartsToAccessibility, exposesRowParts)
                .transformEnvironment(\.copiedFeedbackDuration) { duration in
                    if let copiedFeedbackOverride { duration = copiedFeedbackOverride }
                }
                .onChange(of: appearance.appearance, initial: true) { _, selected in
                    Self.apply(selected)
                }
        }
    }

    /// 把外觀設在每個 window 上，登入頁、sheet 和 alert 都在 window 裡，一起跟著變。
    ///
    /// 不用 `preferredColorScheme`:在 iOS 27 上，「我的」開著時切到深色，之後再切成淺色或跟隨系統，
    /// sheet 都停在深色(#62 的截圖驗證)。window 的 `.unspecified` 就是跟隨系統，系統依時間自動切換也會跟著變;
    /// 增強對比是另一個 trait,不受影響。
    private static func apply(_ appearance: Appearance) {
        let style: UIUserInterfaceStyle = switch appearance {
        case .system: .unspecified
        case .light: .light
        case .dark: .dark
        }
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            for window in scene.windows {
                window.overrideUserInterfaceStyle = style
            }
        }
    }
}

/// 設定 UIKit appearance。要等 app 啟動完才設：在 `App.init()` 碰 UIKit,accent 色會變回系統藍
/// (`BrandColorUITests` 會失敗),跟 `EnvironmentValues()` 同一個雷。
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        // 分段控制的字不再用 appearance 設定:改由 `SegmentedPicker` 用 UIFontMetrics 即時跟著系統字級(#156)。
        return true
    }
}
