import Foundation
import StoreKit

/// StoreKit 2 を用いた「広告非表示（買い切り）」および「Pro 年額サブスクリプション」と
/// リワード広告による一時開放を統合管理するマネージャ。
@MainActor
final class StorePurchaseManager: ObservableObject {
    static let shared = StorePurchaseManager()

    static let removeAdsProductID = "com.narita.TrafficAccidentCheck.removeAds"
    static let proYearlyProductID = "com.narita.TrafficAccidentCheck.pro.yearly"
    static let allProductIDs = [removeAdsProductID, proYearlyProductID]

    private static let adsRemovedCacheKey = "TrafficAccidentCheck.IAP.AdsRemoved.v1"
    private static let proActiveCacheKey = "TrafficAccidentCheck.IAP.ProActive.v1"
    private static let rewardUnlockKey = "TrafficAccidentCheck.RewardUnlockExpiresAt.v1"

    @Published private(set) var products: [Product] = []
    @Published private(set) var isAdsRemoved: Bool
    @Published private(set) var isProActive: Bool
    @Published private(set) var rewardedUnlockExpiresAt: Date?
    @Published private(set) var isLoadingProducts = false
    @Published private(set) var isPurchasing = false
    @Published var errorMessage: String?

    private var transactionListenerTask: Task<Void, Never>?

    var removeAdsProduct: Product? {
        products.first { $0.id == Self.removeAdsProductID }
    }

    var proYearlyProduct: Product? {
        products.first { $0.id == Self.proYearlyProductID }
    }

    /// 広告を非表示にすべきか（買い切りまたは Pro 契約中）
    var shouldHideAds: Bool {
        isAdsRemoved || isProActive
    }

    /// Pro 特典（詳細レポート・長期推移等）が利用可能か（契約中またはリワード一時開放中）
    var isProFeatureUnlocked: Bool {
        if isProActive { return true }
        if let expiresAt = rewardedUnlockExpiresAt, expiresAt > Date() {
            return true
        }
        return false
    }

    private init() {
        let defaults = UserDefaults.standard
        self.isAdsRemoved = defaults.bool(forKey: Self.adsRemovedCacheKey)
        self.isProActive = defaults.bool(forKey: Self.proActiveCacheKey)
        if let ts = defaults.object(forKey: Self.rewardUnlockKey) as? TimeInterval {
            let date = Date(timeIntervalSince1970: ts)
            self.rewardedUnlockExpiresAt = date > Date() ? date : nil
        }

        transactionListenerTask = listenForTransactions()
        Task {
            await loadProducts()
            await refreshEntitlements()
        }
    }

    deinit {
        transactionListenerTask?.cancel()
    }

    /// App Store から商品情報（価格・ローカライズ済みタイトル）を取得する。
    func loadProducts() async {
        guard !isLoadingProducts else { return }
        isLoadingProducts = true
        defer { isLoadingProducts = false }

        do {
            let loaded = try await Product.products(for: Self.allProductIDs)
            self.products = loaded.sorted { $0.price < $1.price }
        } catch {
            AppLogger.logError(AppLogger.ad, context: "StoreKit 商品取得エラー", error: error)
        }
    }

    /// 指定した商品を購入する。
    func purchase(_ product: Product) async {
        guard !isPurchasing else { return }
        isPurchasing = true
        errorMessage = nil
        defer { isPurchasing = false }

        do {
            let result = try await product.purchase()
            switch result {
            case .success(let verification):
                let transaction = try Self.checkVerified(verification)
                await transaction.finish()
                await refreshEntitlements()
            case .userCancelled:
                break
            case .pending:
                errorMessage = L10n.tr("購入処理が承認待ちです。完了後に自動で反映されます。")
            @unknown default:
                break
            }
        } catch {
            AppLogger.logError(AppLogger.ad, context: "StoreKit 購入エラー", error: error)
            errorMessage = error.localizedDescription
        }
    }

    /// 過去の購入履歴を復元する（App Store 審査必須機能）。
    func restorePurchases() async {
        guard !isPurchasing else { return }
        isPurchasing = true
        errorMessage = nil
        defer { isPurchasing = false }

        do {
            try await AppStore.sync()
            await refreshEntitlements()
        } catch {
            AppLogger.logError(AppLogger.ad, context: "StoreKit 購入復元エラー", error: error)
            errorMessage = error.localizedDescription
        }
    }

    /// 現在の有効な権利（買い切り・サブスク）を再同期する。
    func refreshEntitlements() async {
        var adsRemoved = false
        var proActive = false

        for await result in Transaction.currentEntitlements {
            guard case .verified(let transaction) = result else { continue }
            if transaction.revocationDate != nil { continue }
            if let expiration = transaction.expirationDate, expiration <= Date() { continue }

            if transaction.productID == Self.removeAdsProductID {
                adsRemoved = true
            } else if transaction.productID == Self.proYearlyProductID {
                proActive = true
            }
        }

        self.isAdsRemoved = adsRemoved
        self.isProActive = proActive
        let defaults = UserDefaults.standard
        defaults.set(adsRemoved, forKey: Self.adsRemovedCacheKey)
        defaults.set(proActive, forKey: Self.proActiveCacheKey)
    }

    /// リワード広告視聴後の 24 時間限定 Pro 機能開放を付与する。
    func grantRewardedUnlock(hours: Int = 24) {
        let expiresAt = Date().addingTimeInterval(TimeInterval(hours) * 3600)
        self.rewardedUnlockExpiresAt = expiresAt
        UserDefaults.standard.set(expiresAt.timeIntervalSince1970, forKey: Self.rewardUnlockKey)
    }

    private func listenForTransactions() -> Task<Void, Never> {
        Task.detached(priority: .background) { [weak self] in
            for await result in Transaction.updates {
                guard case .verified(let transaction) = result else { continue }
                await transaction.finish()
                await self?.refreshEntitlements()
            }
        }
    }

    private static func checkVerified<T>(_ result: VerificationResult<T>) throws -> T {
        switch result {
        case .unverified(_, let error):
            throw error
        case .verified(let safe):
            return safe
        }
    }
}
