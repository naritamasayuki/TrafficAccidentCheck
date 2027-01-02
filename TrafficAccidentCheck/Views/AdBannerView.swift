import AppTrackingTransparency
import CoreLocation
import GoogleMobileAds
import SwiftUI
import UIKit
import UserMessagingPlatform

/// Google Mobile Ads SDK の初期化と UMP（GDPR同意）・ATT（App Tracking Transparency）許可リクエストを管理するサービス。
@MainActor
final class AdMobService: ObservableObject {
    static let shared = AdMobService()

    @Published private(set) var isInitialized = false
    /// UMP の同意状態に基づき広告リクエストが許可されているか
    @Published private(set) var canRequestAds = ConsentInformation.shared.canRequestAds
    /// UMP のプライバシーオプション（同意の変更）の入口を表示する必要があるか（EEA/UK など）
    @Published private(set) var isPrivacyOptionsRequired = false
    private var isRunningAdFlow = false
    private var isStartingSDK = false
    private var hasCompletedAdFlow = false
    private var hasScheduledLocationFallback = false
    @Published private(set) var needsATTRetry = false
    private let createdAt = Date()
    let configuration: AdMobConfiguration

    // 控えめなインタースティシャル広告管理（頻度制限・クールダウン・日次/セッション上限付き）
    private var interstitialAd: InterstitialAd?
    private var isLoadingInterstitial = false
    private var diagnosisActionCount = 0
    private var lastInterstitialShownAt: Date?
    private let interstitialIntervalCount = 3
    private let interstitialCooldownSeconds: TimeInterval = 180
    private let dailyCap = 2
    private var sessionShownCount = 0
    private let sessionStartedAt = Date()

    // リワード広告管理（ユーザーが任意で Pro 機能を一時開放したい場合のみ表示）
    private var rewardedAd: RewardedAd?
    @Published private(set) var isLoadingRewarded = false
    @Published private(set) var isRewardedReady = false

    private init() {
        self.configuration = AdMobConfiguration.current()
    }

    private var isOnboardingPending: Bool {
        !UserDefaults.standard.bool(forKey: "TrafficAccidentCheck.HasSeenOnboarding.v1")
            && CLLocationManager().authorizationStatus == .notDetermined
    }

    /// 位置情報権限が確定し、かつアプリがアクティブな状態で UMP → ATT → AdMob SDK 初期化を順番に実行する。
    func startAdFlowAfterActive() {
        guard !isOnboardingPending else { return }
        guard !hasCompletedAdFlow else {
            if needsATTRetry,
               ATTrackingManager.trackingAuthorizationStatus == .notDetermined,
               UIApplication.shared.applicationState == .active {
                needsATTRetry = false
                Task { @MainActor in
                    let newStatus = await ATTrackingManager.requestTrackingAuthorization()
                    AppLogger.ad.info("ATTトラッキング許可ステータス再試行更新: \(String(describing: newStatus.rawValue))")
                }
            }
            if !ConsentInformation.shared.canRequestAds, !isRunningAdFlow {
                isRunningAdFlow = true
                Task { @MainActor in
                    defer { self.isRunningAdFlow = false }
                    let allowed = await self.requestUMPConsentIfNeeded()
                    self.canRequestAds = allowed
                    if allowed {
                        self.initializeIfNeeded()
                    } else {
                        self.interstitialAd = nil
                    }
                }
                return
            }
            let allowed = ConsentInformation.shared.canRequestAds
            canRequestAds = allowed
            if allowed {
                initializeIfNeeded()
            } else {
                interstitialAd = nil
            }
            return
        }
        guard !isRunningAdFlow else { return }

        // 起動直後に位置情報ダイアログとATT/UMPダイアログが衝突するのを防ぐ
        // 打ち切りはアプリが .active（システムダイアログが出ていない）のときだけ行う
        let locStatus = CLLocationManager().authorizationStatus
        if locStatus == .notDetermined {
            let waitedLongEnough = Date().timeIntervalSince(createdAt) >= 15
            guard waitedLongEnough, UIApplication.shared.applicationState == .active else {
                if !hasScheduledLocationFallback {
                    hasScheduledLocationFallback = true
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 15_500_000_000)
                        self.hasScheduledLocationFallback = false
                        guard !self.hasCompletedAdFlow else { return }
                        self.startAdFlowAfterActive()
                    }
                }
                return
            }
        }

        isRunningAdFlow = true

        Task { @MainActor in
            defer { self.isRunningAdFlow = false }
            // iOS 17+ でウィンドウが完全に前面化してから同意・ATTダイアログを表示するための短い待機
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard UIApplication.shared.applicationState != .background else { return }

            let canRequest = await requestUMPConsentIfNeeded()
            guard UIApplication.shared.applicationState != .background else { return }

            // ダイアログ閉鎖直後は一時的に .inactive の場合があるため、短時間だけ .active 復帰を待つ
            if UIApplication.shared.applicationState != .active {
                try? await Task.sleep(nanoseconds: 300_000_000)
            }

            let status = ATTrackingManager.trackingAuthorizationStatus
            if status == .notDetermined {
                if UIApplication.shared.applicationState == .active {
                    let newStatus = await ATTrackingManager.requestTrackingAuthorization()
                    AppLogger.ad.info("ATTトラッキング許可ステータス更新: \(String(describing: newStatus.rawValue))")
                } else {
                    self.needsATTRetry = true
                }
            }
            self.hasCompletedAdFlow = true
            self.canRequestAds = canRequest
            if canRequest {
                self.initializeIfNeeded()
            } else {
                self.interstitialAd = nil
                AppLogger.ad.notice("UMP の同意が得られていないため、広告SDKを初期化しません")
            }
        }
    }

    /// Google UMP（User Messaging Platform）による同意情報の更新・必要時の同意フォーム表示を行う。
    /// 戻り値は広告をリクエストしてよいか（`canRequestAds`）。
    private func requestUMPConsentIfNeeded() async -> Bool {
        do {
            try await ConsentInformation.shared.requestConsentInfoUpdate(with: RequestParameters())
            if let rootVC = Self.findKeyRootViewController() {
                try await ConsentForm.loadAndPresentIfRequired(from: rootVC)
            }
        } catch {
            AppLogger.logError(AppLogger.ad, context: "UMP同意情報更新・フォーム表示エラー（続行）", error: error)
        }
        isPrivacyOptionsRequired = ConsentInformation.shared.privacyOptionsRequirementStatus == .required
        let allowed = ConsentInformation.shared.canRequestAds
        canRequestAds = allowed
        return allowed
    }

    /// 設定画面から UMP のプライバシーオプション（同意の変更）フォームを表示する。
    func presentPrivacyOptionsForm() async {
        guard let rootVC = Self.findTopViewController() else { return }
        do {
            try await ConsentForm.presentPrivacyOptionsForm(from: rootVC)
        } catch {
            AppLogger.logError(AppLogger.ad, context: "UMPプライバシーオプション表示エラー", error: error)
        }
        isPrivacyOptionsRequired = ConsentInformation.shared.privacyOptionsRequirementStatus == .required
        let allowed = ConsentInformation.shared.canRequestAds
        canRequestAds = allowed
        if allowed {
            initializeIfNeeded()
        } else {
            interstitialAd = nil
        }
    }

    /// シートを表示中でもその上に出せるよう、最前面の ViewController を返す。
    private static func findTopViewController() -> UIViewController? {
        var top = findKeyRootViewController()
        while let presented = top?.presentedViewController {
            top = presented
        }
        return top
    }

    /// Info.plist の `GADApplicationIdentifier` を検証した上で Google Mobile Ads SDK を安全に初期化する。
    func initializeIfNeeded() {
        guard !isInitialized, !isStartingSDK else { return }

        let plistAppID = (Bundle.main.object(forInfoDictionaryKey: "GADApplicationIdentifier") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        guard AdMobConfiguration.isValidAppID(plistAppID) else {
            AppLogger.ad.warning("GADApplicationIdentifier が未設定または不正なため、SDK初期化をスキップしプレースホルダ表示に切り替えます。")
            return
        }

        isStartingSDK = true
        MobileAds.shared.start { status in
            let adapterCount = status.adapterStatusesByClassName.count
            AppLogger.ad.info("Google Mobile Ads SDK 初期化完了 (アダプタ数: \(adapterCount), テスト広告モード: \(self.configuration.isUsingTestAds))")
            Task { @MainActor in
                self.isStartingSDK = false
                self.isInitialized = true
                self.loadInterstitialIfNeeded()
                self.loadRewardedIfNeeded()
            }
        }
    }

    /// インタースティシャル広告をバックグラウンドで事前読み込みする（失敗時もアプリ動作を妨げない）。
    func loadInterstitialIfNeeded() {
        guard isInitialized,
              canRequestAds,
              !StorePurchaseManager.shared.shouldHideAds,
              interstitialAd == nil,
              !isLoadingInterstitial else { return }
        isLoadingInterstitial = true
        let unitID = configuration.interstitialUnitID

        Task { @MainActor in
            do {
                let loaded = try await InterstitialAd.load(with: unitID, request: Request())
                if self.canRequestAds, !StorePurchaseManager.shared.shouldHideAds {
                    self.interstitialAd = loaded
                    AppLogger.ad.info("AdMob インタースティシャル広告の事前読み込みに成功しました")
                }
            } catch {
                AppLogger.logError(AppLogger.ad, context: "AdMob インタースティシャル広告の読み込み失敗", error: error)
            }
            self.isLoadingInterstitial = false
        }
    }

    /// リワード広告を事前読み込みする。
    func loadRewardedIfNeeded() {
        guard isInitialized, canRequestAds, rewardedAd == nil, !isLoadingRewarded else { return }
        isLoadingRewarded = true
        let unitID = configuration.rewardedUnitID

        Task { @MainActor in
            do {
                let loaded = try await RewardedAd.load(with: unitID, request: Request())
                if self.canRequestAds {
                    self.rewardedAd = loaded
                    self.isRewardedReady = true
                    AppLogger.ad.info("AdMob リワード広告の事前読み込みに成功しました")
                }
            } catch {
                AppLogger.logError(AppLogger.ad, context: "AdMob リワード広告の読み込み失敗", error: error)
            }
            self.isLoadingRewarded = false
        }
    }

    /// ユーザーの任意操作によりリワード広告を表示し、視聴完了時に報酬ハンドラを実行する。
    func presentRewardedAd(onRewardEarned: @escaping @MainActor () -> Void, onFailed: (@MainActor () -> Void)? = nil) {
        guard canRequestAds,
              let rootVC = Self.findKeyRootViewController() else {
            onFailed?()
            return
        }

        // 最前面に表示中のシートがあればその上から提示する
        var topVC = rootVC
        while let presented = topVC.presentedViewController {
            topVC = presented
        }

        if let ad = rewardedAd {
            self.rewardedAd = nil
            self.isRewardedReady = false
            ad.present(from: topVC) {
                Task { @MainActor in
                    onRewardEarned()
                }
            }
            loadRewardedIfNeeded()
            return
        }

        // 未読み込みの場合はその場でロードして表示を試みる
        guard !isLoadingRewarded else {
            onFailed?()
            return
        }
        isLoadingRewarded = true
        let unitID = configuration.rewardedUnitID
        Task { @MainActor in
            defer { self.isLoadingRewarded = false }
            do {
                let loaded = try await RewardedAd.load(with: unitID, request: Request())
                guard self.canRequestAds else {
                    onFailed?()
                    return
                }
                loaded.present(from: topVC) {
                    Task { @MainActor in
                        onRewardEarned()
                    }
                }
                self.loadRewardedIfNeeded()
            } catch {
                AppLogger.logError(AppLogger.ad, context: "AdMob リワード広告の即時読み込み失敗", error: error)
                onFailed?()
            }
        }
    }

    private func dailyInterstitialCountKey(for now: Date = Date()) -> String {
        "Interstitial.\(Calendar.current.startOfDay(for: now).timeIntervalSince1970)"
    }

    private func isWithinFrequencyCap(now: Date = Date()) -> Bool {
        let today = UserDefaults.standard.integer(forKey: dailyInterstitialCountKey(for: now))
        return today < dailyCap && sessionShownCount < 1 && now.timeIntervalSince(sessionStartedAt) > 300
    }

    /// 診断や地点移動などの区切りアクションを記録し、頻度条件を満たした場合のみ控えめにインタースティシャル広告を表示する。
    /// 走行中（高速移動中）およびバックグラウンドモード中は安全のため表示を抑止する。
    func recordActionAndPresentInterstitialIfReady(isMovingFast: Bool = false, isBackgroundMode: Bool = false) {
        guard canRequestAds, !StorePurchaseManager.shared.shouldHideAds, !isMovingFast, !isBackgroundMode else { return }
        diagnosisActionCount += 1
        guard diagnosisActionCount % interstitialIntervalCount == 0 else { return }

        let now = Date()
        guard isWithinFrequencyCap(now: now) else { return }
        if let lastShown = lastInterstitialShownAt,
           now.timeIntervalSince(lastShown) < interstitialCooldownSeconds {
            return
        }

        guard let ad = interstitialAd,
              let rootVC = Self.findKeyRootViewController(),
              rootVC.presentedViewController == nil else {
            loadInterstitialIfNeeded()
            return
        }

        interstitialAd = nil
        lastInterstitialShownAt = now
        sessionShownCount += 1
        let key = dailyInterstitialCountKey(for: now)
        UserDefaults.standard.set(UserDefaults.standard.integer(forKey: key) + 1, forKey: key)
        ad.present(from: rootVC)
        AppLogger.ad.info("AdMob インタースティシャル広告を表示しました")
        loadInterstitialIfNeeded()
    }

    private static func findKeyRootViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        for scene in scenes {
            if let root = scene.windows.first(where: \.isKeyWindow)?.rootViewController {
                return root
            }
        }
        return scenes.first?.windows.first?.rootViewController
    }

    /// iOS 14.5+ 向けの ATT（トラッキング許可）ダイアログを表示する。
    func requestTrackingAuthorizationIfNeeded() {
        startAdFlowAfterActive()
    }
}

/// `BannerView` を SwiftUI で表示するための UIViewRepresentable。
struct GADBannerRepresentableView: UIViewRepresentable {
    let adUnitID: String
    let width: CGFloat
    let reloadTrigger: Int
    @Binding var isAdLoaded: Bool
    @Binding var isLoadInFlight: Bool
    @Binding var loadErrorDescription: String?

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> BannerView {
        let adSize = largeAnchoredAdaptiveBanner(width: max(320, width))
        let bannerView = BannerView(adSize: adSize)
        bannerView.adUnitID = adUnitID
        bannerView.delegate = context.coordinator
        bannerView.rootViewController = Self.findRootViewController()
        context.coordinator.lastReloadTrigger = reloadTrigger
        bannerView.load(Request())
        return bannerView
    }

    func updateUIView(_ bannerView: BannerView, context: Context) {
        context.coordinator.parent = self
        if bannerView.rootViewController == nil {
            bannerView.rootViewController = Self.findRootViewController()
        }
        let targetWidth = max(320, width)
        if abs(bannerView.adSize.size.width - targetWidth) > 8 {
            let newSize = largeAnchoredAdaptiveBanner(width: targetWidth)
            bannerView.adSize = newSize
            context.coordinator.resetAndReload(bannerView, trigger: reloadTrigger)
        } else if reloadTrigger != context.coordinator.lastReloadTrigger && !isAdLoaded {
            context.coordinator.resetAndReload(bannerView, trigger: reloadTrigger)
        }
    }

    private static func findRootViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        for scene in scenes {
            if let root = scene.windows.first(where: \.isKeyWindow)?.rootViewController {
                return root
            }
        }
        return scenes.first?.windows.first?.rootViewController
    }

    final class Coordinator: NSObject, BannerViewDelegate {
        var parent: GADBannerRepresentableView
        var lastReloadTrigger: Int = 0
        private var retryCount = 0
        private let maxRetryCount = 3
        private var retryTask: Task<Void, Never>?

        init(parent: GADBannerRepresentableView) {
            self.parent = parent
        }

        deinit {
            retryTask?.cancel()
        }

        @MainActor
        func resetAndReload(_ bannerView: BannerView, trigger: Int) {
            lastReloadTrigger = trigger
            retryTask?.cancel()
            retryTask = nil
            retryCount = 0
            parent.isLoadInFlight = true
            bannerView.load(Request())
        }

        func bannerViewDidReceiveAd(_ bannerView: BannerView) {
            AppLogger.ad.info("AdMob バナー広告の読み込みに成功しました (UnitID: \(bannerView.adUnitID ?? "-"))")
            retryTask?.cancel()
            retryTask = nil
            retryCount = 0
            Task { @MainActor in
                parent.isLoadInFlight = false
                parent.isAdLoaded = true
                parent.loadErrorDescription = nil
            }
        }

        func bannerView(_ bannerView: BannerView, didFailToReceiveAdWithError error: Error) {
            AppLogger.logError(AppLogger.ad, context: "AdMob バナー広告の読み込み失敗", error: error)
            Task { @MainActor in
                parent.isLoadInFlight = false
                parent.isAdLoaded = false
                parent.loadErrorDescription = error.localizedDescription
            }
            guard retryCount < maxRetryCount else { return }
            retryCount += 1
            let delaySeconds = UInt64(retryCount * 10)
            retryTask?.cancel()
            retryTask = Task { @MainActor [weak bannerView] in
                try? await Task.sleep(nanoseconds: delaySeconds * 1_000_000_000)
                guard !Task.isCancelled, let bannerView else { return }
                AppLogger.ad.info("AdMob バナー広告を再読み込みします (リトライ \(self.retryCount)/\(self.maxRetryCount))")
                self.parent.isLoadInFlight = true
                bannerView.load(Request())
            }
        }
    }
}

/// 画面最下部に常駐する広告バナーコンテナビュー。
/// オフライン時や広告取得エラー時もレイアウト崩れや強制終了を起こさず、控えめな枠を維持する。
struct AdBannerContainerView: View {
    var isSafeForInterruptions: Bool = true

    @ObservedObject private var adService = AdMobService.shared
    @ObservedObject private var purchaseManager = StorePurchaseManager.shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var isAdLoaded = false
    @State private var isLoadInFlight = false
    @State private var lastForegroundReloadAt = Date.distantPast
    @State private var loadErrorDescription: String?
    @State private var bannerHeight: CGFloat = 52
    @State private var reloadTrigger = 0

    var body: some View {
        if purchaseManager.shouldHideAds {
            EmptyView()
        } else {
            bannerBody
        }
    }

    private var bannerBody: some View {
        GeometryReader { proxy in
            let containerWidth = max(320, proxy.size.width)
            let adaptiveHeight = max(52, ceil(largeAnchoredAdaptiveBanner(width: containerWidth).size.height))

            ZStack {
                Color(.secondarySystemBackground)

                if adService.isInitialized && adService.canRequestAds {
                    GADBannerRepresentableView(
                        adUnitID: adService.configuration.bannerUnitID,
                        width: containerWidth,
                        reloadTrigger: reloadTrigger,
                        isAdLoaded: $isAdLoaded,
                        isLoadInFlight: $isLoadInFlight,
                        loadErrorDescription: $loadErrorDescription
                    )
                    .frame(width: containerWidth, height: adaptiveHeight)
                    .opacity(isAdLoaded ? 1.0 : 0.0)
                }

                if !isAdLoaded {
                    HStack(spacing: 6) {
                        Image(systemName: "megaphone.fill")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Text(adService.configuration.isUsingTestAds ? "広告スペース（AdMob テストモード）" : "広告スペース")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .onAppear {
                bannerHeight = adaptiveHeight
            }
            .onChange(of: adaptiveHeight) { _, newHeight in
                bannerHeight = newHeight
            }
        }
        .frame(height: bannerHeight)
        .overlay(alignment: .top) {
            Divider()
        }
        .onAppear {
            adService.startAdFlowAfterActive()
        }
        .onChange(of: adService.canRequestAds) { _, allowed in
            if !allowed {
                isAdLoaded = false
                isLoadInFlight = false
                loadErrorDescription = nil
            }
        }
        .onChange(of: scenePhase) { _, newPhase in
            guard newPhase == .active else { return }
            adService.startAdFlowAfterActive()
            guard adService.isInitialized,
                  adService.canRequestAds,
                  !purchaseManager.shouldHideAds,
                  !isAdLoaded,
                  !isLoadInFlight,
                  isSafeForInterruptions,
                  Date().timeIntervalSince(lastForegroundReloadAt) > 60 else { return }
            lastForegroundReloadAt = Date()
            reloadTrigger += 1
        }
    }
}

/// 停止中シート（お気に入り比較・事故詳細等）の末尾に表示するコンパクトなネイティブ広告カード。
/// 「広告」バッジを明示し、購入済み・同意なし・走行中は自動的に非表示になる。
struct NativeAdCardView: View {
    var isSafeForInterruptions: Bool = true

    @ObservedObject private var adService = AdMobService.shared
    @ObservedObject private var purchaseManager = StorePurchaseManager.shared
    @StateObject private var loader = NativeAdCardLoader()

    var body: some View {
        if !purchaseManager.shouldHideAds,
           adService.isInitialized,
           adService.canRequestAds,
           isSafeForInterruptions {
            Group {
                if let nativeAd = loader.nativeAd {
                    GADNativeAdRepresentableView(nativeAd: nativeAd)
                        .frame(minHeight: 112)
                }
            }
            .onAppear {
                loader.loadIfNeeded(adUnitID: adService.configuration.nativeUnitID)
            }
        }
    }
}

@MainActor
private final class NativeAdCardLoader: NSObject, ObservableObject, NativeAdLoaderDelegate {
    @Published var nativeAd: NativeAd?
    private var adLoader: AdLoader?
    private var isLoading = false

    func loadIfNeeded(adUnitID: String) {
        guard nativeAd == nil, !isLoading else { return }
        isLoading = true
        let loader = AdLoader(
            adUnitID: adUnitID,
            rootViewController: nil,
            adTypes: [.native],
            options: nil
        )
        loader.delegate = self
        self.adLoader = loader
        loader.load(Request())
    }

    nonisolated func adLoader(_ adLoader: AdLoader, didReceive nativeAd: NativeAd) {
        Task { @MainActor in
            self.nativeAd = nativeAd
            self.isLoading = false
        }
    }

    nonisolated func adLoader(_ adLoader: AdLoader, didFailToReceiveAdWithError error: Error) {
        Task { @MainActor in
            self.isLoading = false
            AppLogger.logError(AppLogger.ad, context: "AdMob ネイティブ広告読み込み失敗", error: error)
        }
    }
}

private struct GADNativeAdRepresentableView: UIViewRepresentable {
    let nativeAd: NativeAd

    func makeUIView(context: Context) -> NativeAdView {
        let adView = NativeAdView()
        adView.backgroundColor = .secondarySystemBackground
        adView.layer.cornerRadius = 12
        adView.clipsToBounds = true

        let badge = UILabel()
        badge.text = L10n.tr("広告")
        badge.font = .systemFont(ofSize: 10, weight: .bold)
        badge.textColor = .white
        badge.backgroundColor = .systemOrange
        badge.layer.cornerRadius = 4
        badge.clipsToBounds = true
        badge.textAlignment = .center
        badge.translatesAutoresizingMaskIntoConstraints = false

        let headline = UILabel()
        headline.font = .preferredFont(forTextStyle: .subheadline)
        headline.numberOfLines = 1
        headline.translatesAutoresizingMaskIntoConstraints = false

        let body = UILabel()
        body.font = .preferredFont(forTextStyle: .caption1)
        body.textColor = .secondaryLabel
        body.numberOfLines = 2
        body.translatesAutoresizingMaskIntoConstraints = false

        var ctaConfig = UIButton.Configuration.filled()
        ctaConfig.baseBackgroundColor = .systemBlue
        ctaConfig.baseForegroundColor = .white
        ctaConfig.cornerStyle = .medium
        ctaConfig.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12)
        let cta = UIButton(configuration: ctaConfig)
        cta.titleLabel?.font = .systemFont(ofSize: 13, weight: .semibold)
        cta.isUserInteractionEnabled = false
        cta.translatesAutoresizingMaskIntoConstraints = false

        adView.addSubview(badge)
        adView.addSubview(headline)
        adView.addSubview(body)
        adView.addSubview(cta)

        adView.headlineView = headline
        adView.bodyView = body
        adView.callToActionView = cta

        NSLayoutConstraint.activate([
            badge.topAnchor.constraint(equalTo: adView.topAnchor, constant: 10),
            badge.leadingAnchor.constraint(equalTo: adView.leadingAnchor, constant: 12),
            badge.widthAnchor.constraint(greaterThanOrEqualToConstant: 28),
            badge.heightAnchor.constraint(equalToConstant: 16),

            headline.centerYAnchor.constraint(equalTo: badge.centerYAnchor),
            headline.leadingAnchor.constraint(equalTo: badge.trailingAnchor, constant: 8),
            headline.trailingAnchor.constraint(equalTo: adView.trailingAnchor, constant: -12),

            body.topAnchor.constraint(equalTo: badge.bottomAnchor, constant: 6),
            body.leadingAnchor.constraint(equalTo: adView.leadingAnchor, constant: 12),
            body.trailingAnchor.constraint(equalTo: cta.leadingAnchor, constant: -10),
            body.bottomAnchor.constraint(lessThanOrEqualTo: adView.bottomAnchor, constant: -10),

            cta.trailingAnchor.constraint(equalTo: adView.trailingAnchor, constant: -12),
            cta.centerYAnchor.constraint(equalTo: body.centerYAnchor)
        ])

        return adView
    }

    func updateUIView(_ adView: NativeAdView, context: Context) {
        (adView.headlineView as? UILabel)?.text = nativeAd.headline
        (adView.bodyView as? UILabel)?.text = nativeAd.body
        adView.bodyView?.isHidden = nativeAd.body == nil
        (adView.callToActionView as? UIButton)?.setTitle(nativeAd.callToAction, for: .normal)
        adView.callToActionView?.isHidden = nativeAd.callToAction == nil
        adView.nativeAd = nativeAd
    }
}

/// 共通UI仕様に基づく下部バナー広告ビューの型エイリアス。
typealias AdBannerView = AdBannerContainerView
