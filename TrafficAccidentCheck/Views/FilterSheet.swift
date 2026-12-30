import CoreLocation
import MapKit
import SwiftUI

/// 絞り込み・表示設定・都市ジャンプシート。
struct FilterSheet: View {
    @Binding var filter: AccidentFilter
    @Binding var isFollowingUser: Bool
    @Binding var isProximityAlertEnabled: Bool
    @Binding var isVoiceAnnouncementEnabled: Bool
    @Binding var isBackgroundModeEnabled: Bool
    var latestYear: UInt16 = AccidentFilter.defaultReferenceYear
    var availableYears: [UInt16] = []
    var significantYears: [UInt16] = []
    let onJumpToCoordinate: (CLLocationCoordinate2D, String) -> Void
    let onSimulateHotspotAlert: () -> Void
    var onOpenBugReport: (() -> Void)?
    @ObservedObject private var adService = AdMobService.shared
    @ObservedObject private var purchaseManager = StorePurchaseManager.shared
    @Environment(\.dismiss) private var dismiss

    @State private var isShowingFirstResetAlert = false
    @State private var isShowingSecondResetAlert = false
    @StateObject private var placeSearcher = PlaceSearchCompleter()

    private let majorCities: [(name: String, coord: CLLocationCoordinate2D)] = [
        ("東京（新宿・都心）", CLLocationCoordinate2D(latitude: 35.6895, longitude: 139.6917)),
        ("東京（東京駅・丸の内）", CLLocationCoordinate2D(latitude: 35.6812, longitude: 139.7671)),
        ("大阪（梅田・キタ）", CLLocationCoordinate2D(latitude: 34.7024, longitude: 135.4959)),
        ("愛知（名古屋・栄）", CLLocationCoordinate2D(latitude: 35.1681, longitude: 136.9066)),
        ("北海道（札幌・大通）", CLLocationCoordinate2D(latitude: 43.0618, longitude: 141.3545)),
        ("福岡（博多駅前）", CLLocationCoordinate2D(latitude: 33.5902, longitude: 130.4207))
    ]

    var body: some View {
        NavigationStack {
            Form {
                Section("現在地追従・音声アナウンス・接近通知") {
                    Toggle("移動に合わせてマップを現在地に追従する", isOn: $isFollowingUser)
                    Toggle("事故多発エリア接近時に通知する", isOn: $isProximityAlertEnabled)
                    Toggle("事故現場接近時に音声アナウンスで警告する", isOn: $isVoiceAnnouncementEnabled)
                    Toggle("バックグラウンドモード（画面消灯中も案内を継続）", isOn: $isBackgroundModeEnabled)
                    if isBackgroundModeEnabled {
                        Text("アプリを開いたまま画面を消灯しても現在地を監視し、多発地点への接近を音声と通知でお知らせします（アプリを完全に終了した場合は動作しません）。")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Button {
                        onSimulateHotspotAlert()
                        dismiss()
                    } label: {
                        Label("音声アナウンス・接近警告のサンプル再生（音量確認）", systemImage: "speaker.wave.3.fill")
                    }
                }

                Section("マップ表示モード") {
                    Picker("表示形式", selection: $filter.displayMode) {
                        ForEach(MapDisplayMode.allCases) { mode in
                            Text(mode.localizedName).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)

                    Toggle(isOn: $filter.showSNSReports) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("最新データ（出典: SNS・未確認）を表示")
                            Text("紫色のピンでSNS・ニュース速報からの抽出地点を重ねて表示します")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Section("事故の程度（色分け）ごとの表示") {
                    Toggle(isOn: $filter.showFatalAccidents) {
                        HStack(spacing: 8) {
                            Circle().fill(Color.red).frame(width: 12, height: 12)
                            Text("死亡事故（赤）")
                        }
                    }
                    Toggle(isOn: $filter.showMultipleInjuryAccidents) {
                        HStack(spacing: 8) {
                            Circle().fill(Color.orange).frame(width: 12, height: 12)
                            Text("複数負傷・2名以上（橙）")
                        }
                    }
                    Toggle(isOn: $filter.showSingleInjuryAccidents) {
                        HStack(spacing: 8) {
                            Circle().fill(Color.yellow).frame(width: 12, height: 12)
                            Text("負傷・1名（黄）")
                        }
                    }
                }

                Section("公式オープンデータの絞り込み") {
                    Picker("発生年", selection: $filter.yearFilter) {
                        Text(YearFilter.recentThreeYears.displayText(latestYear: latestYear, coveredYears: significantYears))
                            .tag(YearFilter.recentThreeYears)
                        Text(YearFilter.all.displayText(latestYear: latestYear))
                            .tag(YearFilter.all)
                        ForEach(availableYears, id: \.self) { year in
                            Text(L10n.format("%d年のみ", Int(year))).tag(YearFilter.specific(year))
                        }
                    }

                    Picker("事故内容（重大度）", selection: $filter.severity) {
                        ForEach(SeverityFilter.allCases) { item in
                            Text(item.localizedName).tag(item)
                        }
                    }

                    Picker("発生時間帯（昼夜）", selection: $filter.timeOfDay) {
                        ForEach(TimeOfDayFilter.allCases) { item in
                            Text(item.localizedName).tag(item)
                        }
                    }

                    Picker("天候", selection: $filter.weather) {
                        ForEach(WeatherFilter.allCases) { item in
                            Text(item.localizedName).tag(item)
                        }
                    }

                    Picker("事故類型", selection: $filter.accidentType) {
                        ForEach(AccidentTypeFilter.allCases) { item in
                            Text(item.localizedName).tag(item)
                        }
                    }

                    Picker("周辺危険度の診断範囲", selection: $filter.diagnosisRadius) {
                        ForEach(DiagnosisRadiusFilter.allCases) { item in
                            Text(item.displayText).tag(item)
                        }
                    }
                }

                Section("住所・駅・地名で検索") {
                    TextField("駅名・住所・施設名を入力", text: $placeSearcher.query)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    ForEach(placeSearcher.results.prefix(5), id: \.self) { completion in
                        Button {
                            Task {
                                if let coord = await placeSearcher.resolveCoordinate(for: completion) {
                                    onJumpToCoordinate(coord, completion.title)
                                    dismiss()
                                }
                            }
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(completion.title)
                                    .font(.subheadline)
                                    .foregroundStyle(.primary)
                                if !completion.subtitle.isEmpty {
                                    Text(completion.subtitle)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }

                Section("主要都市へジャンプ") {
                    ForEach(majorCities, id: \.name) { city in
                        Button {
                            onJumpToCoordinate(city.coord, L10n.tr(city.name))
                            dismiss()
                        } label: {
                            HStack {
                                Image(systemName: "location.magnifyingglass")
                                Text(LocalizedStringKey(city.name))
                                Spacer()
                            }
                        }
                    }
                }

                Section {
                    ForEach(SafetyGoodsRecommendation.allItems) { item in
                        if let url = item.amazonSearchURL() {
                            SafetyGoodsLinkRow(item: item, url: url)
                        }
                    }
                } header: {
                    HStack(spacing: 6) {
                        Text("おすすめ交通安全グッズ（Amazon）")
                        Text("PR")
                            .font(.caption2.bold())
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.orange.opacity(0.2))
                            .foregroundStyle(.orange)
                            .clipShape(Capsule())
                    }
                } footer: {
                    Text("※PR：Amazonのアソシエイトとして、当アプリは適格販売により収入を得ています。")
                }

                Section("サポート・設定リセット") {
                    if let onOpenBugReport {
                        Button {
                            dismiss()
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                                onOpenBugReport()
                            }
                        } label: {
                            Label("バグ・不具合・改善要望を報告する", systemImage: "ladybug.fill")
                        }
                    }

                    Button(role: .destructive) {
                        isShowingFirstResetAlert = true
                    } label: {
                        Label("絞り込み条件をリセット", systemImage: "arrow.counterclockwise")
                    }
                }

                Section("プレミアム・広告設定") {
                    if purchaseManager.isProActive {
                        Label("事故マップ Pro ご利用中", systemImage: "checkmark.seal.fill")
                            .foregroundStyle(.green)
                    } else {
                        if purchaseManager.isAdsRemoved {
                            Label("広告非表示オプション 購入済み", systemImage: "checkmark.seal.fill")
                                .foregroundStyle(.green)
                        } else if let removeAds = purchaseManager.removeAdsProduct {
                            Button {
                                Task { await purchaseManager.purchase(removeAds) }
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("広告を完全に非表示にする（買い切り）")
                                            .font(.subheadline.bold())
                                        Text("バナー・全画面広告を永久に非表示にします")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Text(removeAds.displayPrice)
                                        .font(.subheadline.bold())
                                }
                            }
                            .disabled(purchaseManager.isPurchasing)
                        }

                        if let proYearly = purchaseManager.proYearlyProduct {
                            Button {
                                Task { await purchaseManager.purchase(proYearly) }
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("事故マップ Pro（年額プラン）")
                                            .font(.subheadline.bold())
                                        Text(
                                            purchaseManager.isAdsRemoved
                                                ? "地点安全レポートPDF出力を常時解放"
                                                : "広告非表示＋地点安全レポートPDF出力"
                                        )
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Text("\(proYearly.displayPrice)/年")
                                        .font(.subheadline.bold())
                                }
                            }
                            .disabled(purchaseManager.isPurchasing)
                        }

                        if (purchaseManager.isAdsRemoved || purchaseManager.removeAdsProduct == nil)
                            && purchaseManager.proYearlyProduct == nil {
                            Button {
                                Task { await purchaseManager.loadProducts() }
                            } label: {
                                Label(
                                    purchaseManager.isLoadingProducts ? "ストア情報を読み込み中..." : "有料プラン情報を再読み込み",
                                    systemImage: "arrow.clockwise"
                                )
                                .font(.subheadline)
                            }
                            .disabled(purchaseManager.isLoadingProducts)
                        }
                    }

                    Button {
                        Task { await purchaseManager.restorePurchases() }
                    } label: {
                        Label("購入履歴を復元する", systemImage: "arrow.triangle.2.circlepath")
                            .font(.subheadline)
                    }
                    .disabled(purchaseManager.isPurchasing)

                    if let error = purchaseManager.errorMessage {
                        Text(error)
                            .font(.caption2)
                            .foregroundStyle(.red)
                    }

                    Text("Pro年額プランは購入確認時にApple IDへ請求され、現在の期間終了の24時間前までに自動更新をオフにしない限り自動更新されます。購入後はApp Storeのアカウント設定から管理・解約できます。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)

                    HStack(spacing: 16) {
                        if let termsURL = URL(string: "https://www.apple.com/legal/internet-services/itunes/dev/stdeula/") {
                            Link("利用規約（EULA）", destination: termsURL)
                                .font(.caption2)
                        }
                        if let privacyURL = URL(string: "https://naritamasayuki.github.io/TrafficAccidentCheck/privacy-policy.html") {
                            Link("プライバシーポリシー", destination: privacyURL)
                                .font(.caption2)
                        }
                    }

                    if adService.isPrivacyOptionsRequired {
                        Button {
                            Task { await adService.presentPrivacyOptionsForm() }
                        } label: {
                            Label("広告のプライバシー設定（同意の変更）", systemImage: "hand.raised.fill")
                        }
                    }
                }

                Section("安全運転に関するご注意・データ出典・免責事項") {
                    Text("⚠️ 運転中のスマートフォンの画面注視・操作は大変危険ですので絶対におやめください。走行中は音声アナウンス機能をご活用いただき、画面操作は安全な場所に停車してから行ってください。")
                        .font(.caption)
                        .foregroundStyle(.primary)

                    Text("【公的機関との非提携に関する明記】\n本アプリは警察庁および国土地理院が公開しているオープンデータを加工して作成した独自の民間アプリケーションであり、警察庁・政府機関・自治体等を代表するものではなく、提携・承認関係もありません。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)

                    if let npaURL = URL(
                        string: "https://www.npa.go.jp/publications/statistics/koutsuu/opendata/index_opendata.html"
                    ) {
                        Link(destination: npaURL) {
                            Label("出典1: 警察庁 交通事故統計情報のオープンデータ", systemImage: "link")
                                .font(.caption)
                        }
                    }

                    if let gsiURL = URL(string: "https://www.gsi.go.jp/") {
                        Link(destination: gsiURL) {
                            Label("出典2: 国土地理院 住所検索API（位置座標変換）", systemImage: "link")
                                .font(.caption)
                        }
                    }
                }
            }
            .navigationTitle("絞り込み・設定")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完了") { dismiss() }
                }
            }
            .alert("絞り込み条件をリセットしますか？", isPresented: $isShowingFirstResetAlert) {
                Button("いいえ", role: .cancel) {}
                Button("はい", role: .destructive) {
                    isShowingSecondResetAlert = true
                }
            } message: {
                Text("現在設定されている絞り込み条件や表示モードが初期状態に戻ります。")
            }
            .alert("最終確認：本当にリセットしてよろしいですか？", isPresented: $isShowingSecondResetAlert) {
                Button("いいえ", role: .cancel) {}
                Button("リセットする", role: .destructive) {
                    let hiddenIDs = filter.hiddenSNSReportIDs // 誤報として隠した速報は戻さない
                    filter = AccidentFilter()
                    filter.hiddenSNSReportIDs = hiddenIDs
                    filter.save()
                }
            } message: {
                Text("この操作を実行すると、保存されている絞り込み設定が初期化されます。")
            }
        }
    }
}

/// Amazon アソシエイトの交通安全グッズリンク行（PR 表記付き）。
struct SafetyGoodsLinkRow: View {
    let item: SafetyGoodsRecommendation
    let url: URL

    var body: some View {
        Link(destination: url) {
            HStack(spacing: 12) {
                Image(systemName: item.systemImage)
                    .font(.body)
                    .foregroundStyle(.orange)
                    .frame(width: 24)

                VStack(alignment: .leading, spacing: 2) {
                    Text(LocalizedStringKey(item.titleKey))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(LocalizedStringKey(item.subtitleKey))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Image(systemName: "arrow.up.right.square")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 2)
        }
    }
}


/// MKLocalSearchCompleter を用いて住所・駅名・施設名の候補検索と座標解決を行うヘルパー（無料）。
@MainActor
private final class PlaceSearchCompleter: NSObject, ObservableObject, MKLocalSearchCompleterDelegate {
    @Published var query: String = "" {
        didSet {
            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                results = []
            } else {
                completer.queryFragment = trimmed
            }
        }
    }
    @Published private(set) var results: [MKLocalSearchCompletion] = []

    private let completer = MKLocalSearchCompleter()

    override init() {
        super.init()
        completer.delegate = self
        completer.resultTypes = [.address, .pointOfInterest]
        completer.region = MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: 36.2048, longitude: 138.2529),
            span: MKCoordinateSpan(latitudeDelta: 15.0, longitudeDelta: 15.0)
        )
    }

    nonisolated func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
        let items = completer.results
        Task { @MainActor in
            self.results = items
        }
    }

    nonisolated func completer(_ completer: MKLocalSearchCompleter, didFailWithError error: Error) {
        AppLogger.logError(AppLogger.map, context: "地名検索補完エラー", error: error)
    }

    func resolveCoordinate(for completion: MKLocalSearchCompletion) async -> CLLocationCoordinate2D? {
        let request = MKLocalSearch.Request(completion: completion)
        do {
            let response = try await MKLocalSearch(request: request).start()
            return response.mapItems.first?.placemark.coordinate
        } catch {
            AppLogger.logError(AppLogger.map, context: "地名座標解決エラー", error: error)
            return nil
        }
    }
}
