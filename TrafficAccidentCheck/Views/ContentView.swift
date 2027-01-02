import CoreLocation
import StoreKit
import SwiftUI

/// メイン画面ビュー。
/// 地図表示、現在地自動追従、現在地周辺の危険度スコアカード、クイックフィルタ、SNS速報更新、事故多発地点の接近警告＆音声アナウンスを統合する。
struct ContentView: View {
    let isGoogleMapsConfigured: Bool

    @Environment(\.requestReview) private var requestReview
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var locationManager = LocationAndAlertManager()
    @State private var dataStore: AccidentDataStore = AccidentDataStore.emptyStore()
    @State private var dataLoadErrorMessage: String?

    @State private var filter = AccidentFilter.loadSaved()
    @State private var visibleRecords: [AccidentRecord] = []
    @State private var totalMatchedInBox: Int = 0
    @State private var hotspots: [AccidentHotspot] = []

    @State private var snsReports: [SNSAccidentReport] = []
    @State private var isRefreshingSNS = false
    @State private var lastSNSRefreshAt: Date?
    @State private var lastSNSUpdatedText: String = L10n.tr("同梱データ読込済")
    @State private var snsToastMessage: String?

    @State private var cameraCenter = LocationAndAlertManager.defaultCoordinate
    @State private var cameraZoom: Float = 17.5
    @State private var cameraMoveTrigger: Int = 0
    @State private var hasCenteredOnInitialUserLocation = false
    @State private var currentBoundingBox = CoordinateBoundingBox(
        minLatitude: LocationAndAlertManager.defaultCoordinate.latitude - 0.00125,
        maxLatitude: LocationAndAlertManager.defaultCoordinate.latitude + 0.00125,
        minLongitude: LocationAndAlertManager.defaultCoordinate.longitude - 0.00125,
        maxLongitude: LocationAndAlertManager.defaultCoordinate.longitude + 0.00125
    )

    @State private var dangerAssessment: AreaDangerAssessment?
    @State private var selectedAccident: AccidentRecord?
    @State private var selectedSNSReport: SNSAccidentReport?
    @State private var isShowingFilterSheet = false
    @State private var isShowingBugReportSheet = false
    @State private var isShowingDangerDetail = false
    @State private var savedLocations: [SavedLocationItem] = SavedLocationStore.load()
    @AppStorage("TrafficAccidentCheck.HasSeenOnboarding.v1") private var hasSeenOnboarding = false
    @ObservedObject private var purchaseManager = StorePurchaseManager.shared
    @State private var isShowingOnboardingSheet = false
    @State private var isShowingPaywallSheet = false
    @State private var isShowingSavedLocationsSheet = false
    @State private var isShowingShareReportSheet = false
    @State private var isShowingSaveLocationAlert = false
    @State private var isShowingLocationSettingsAlert = false
    @State private var newLocationName = ""
    @State private var refreshGeneration: Int = 0

    private let snsService = SNSAccidentService()

    private var isDiagnosingCurrentLocation: Bool {
        locationManager.isFollowingUser && locationManager.userCoordinate != nil
    }

    private var activeDiagnosisCoordinate: CLLocationCoordinate2D {
        isDiagnosingCurrentLocation ? (locationManager.userCoordinate ?? cameraCenter) : cameraCenter
    }

    var body: some View {
        ZStack(alignment: .top) {
            mapLayer
                .ignoresSafeArea(edges: .top)

            VStack(spacing: 8) {
                topDangerBar
                quickControlBar

                if let errorMsg = dataLoadErrorMessage {
                    errorBanner(message: errorMsg)
                }

                if locationManager.isLocationDeniedOrRestricted {
                    locationDeniedBanner
                } else if locationManager.isReducedAccuracy {
                    reducedAccuracyNoticeBanner
                }

                if let toast = snsToastMessage {
                    Text(toast)
                        .font(.caption.bold())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Color.black.opacity(0.78), in: Capsule())
                        .transition(.opacity)
                }

                if let alertSpot = locationManager.activeHotspotAlert {
                    hotspotProximityBanner(spot: alertSpot)
                }

                Spacer()
                bottomStatusLegendBar
            }
            .padding(.horizontal, 12)
            .padding(.top, 6)
            .padding(.bottom, 8)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if locationManager.isSafeForInterruptions {
                AdBannerView(isSafeForInterruptions: locationManager.isSafeForInterruptions)
            }
        }
        .sheet(item: $selectedAccident) { record in
            AccidentDetailSheet(
                record: record,
                isSafeForInterruptions: locationManager.isSafeForInterruptions
            )
            .presentationDetents([.medium, .large])
        }
        .sheet(item: $selectedSNSReport) { report in
            SNSReportDetailSheet(
                report: report,
                onHideReport: {
                    filter.hiddenSNSReportIDs.insert(report.id)
                }
            )
            .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $isShowingFilterSheet, onDismiss: {
            scheduleInterstitialCheck()
        }) {
            FilterSheet(
                filter: $filter,
                isFollowingUser: $locationManager.isFollowingUser,
                isProximityAlertEnabled: $locationManager.isProximityAlertEnabled,
                isVoiceAnnouncementEnabled: $locationManager.isVoiceAnnouncementEnabled,
                isBackgroundModeEnabled: $locationManager.isBackgroundModeEnabled,
                latestYear: dataStore.latestYear,
                availableYears: dataStore.availableYears,
                significantYears: dataStore.significantYears,
                onJumpToCoordinate: { coord, _ in
                    locationManager.isFollowingUser = false
                    jumpToCoordinate(coord)
                },
                onSimulateHotspotAlert: {
                    let targetSpot = hotspots.first ?? AccidentHotspot(
                        id: "hotspot-demo",
                        coordinate: locationManager.userCoordinate ?? cameraCenter,
                        accidentCount: 6,
                        fatalCount: 1,
                        dominantType: "車両相互（衝突・追突等）"
                    )
                    locationManager.simulateApproach(to: targetSpot)
                },
                onOpenBugReport: {
                    isShowingBugReportSheet = true
                }
            )
        }
        .sheet(isPresented: $isShowingOnboardingSheet) {
            OnboardingSheet(latestYear: dataStore.latestYear > 0 ? Int(dataStore.latestYear) : 2025) {
                hasSeenOnboarding = true
                isShowingOnboardingSheet = false
                locationManager.requestPermissionsAndStart()
                if CLLocationManager().authorizationStatus != .notDetermined {
                    AdMobService.shared.startAdFlowAfterActive()
                }
            }
        }
        .sheet(isPresented: $isShowingPaywallSheet) {
            PaywallSheet()
                .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $isShowingBugReportSheet) {
            BugReportSheetView(filter: filter, isGoogleMapsConfigured: isGoogleMapsConfigured)
        }
        .sheet(isPresented: $isShowingSavedLocationsSheet, onDismiss: {
            scheduleInterstitialCheck()
        }) {
            SavedLocationsSheet(
                savedLocations: $savedLocations,
                isSafeForInterruptions: locationManager.isSafeForInterruptions
            ) { item in
                locationManager.isFollowingUser = false
                jumpToCoordinate(CLLocationCoordinate2D(latitude: item.latitude, longitude: item.longitude))
            }
        }
        .sheet(isPresented: $isShowingShareReportSheet, onDismiss: {
            scheduleInterstitialCheck()
        }) {
            if let assessment = dangerAssessment {
                let defaultTitle = isDiagnosingCurrentLocation
                    ? L10n.tr("現在地周辺エリア")
                    : L10n.tr("地図選択エリア周辺")
                SafetyReportShareSheet(
                    locationTitle: defaultTitle,
                    assessment: assessment,
                    periodLabel: filter.yearFilter.displayText(latestYear: dataStore.latestYear, coveredYears: dataStore.significantYears)
                )
            }
        }
        .alert("位置情報へのアクセスがオフです", isPresented: $isShowingLocationSettingsAlert) {
            Button("設定を開く") {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            }
            Button("キャンセル", role: .cancel) {}
        } message: {
            Text("現在地周辺の危険度診断や接近音声案内を利用するには、設定アプリから位置情報の利用を許可してください。")
        }
        .alert("お気に入り地点を保存", isPresented: $isShowingSaveLocationAlert) {
            TextField("例：自宅周辺、〇〇小学校通学路", text: $newLocationName)
            Button("キャンセル", role: .cancel) {
                newLocationName = ""
            }
            Button("保存") {
                saveCurrentLocationSnapshot()
            }
        } message: {
            Text("現在の診断地点に名前をつけて保存すると、他エリアと危険度スコアを比較できます。")
        }
        .onChange(of: filter) { _, newFilter in
            newFilter.save()
            refreshMapData()
        }
        .onChange(of: locationManager.locationUpdateCount) { _, _ in
            guard let userCoord = locationManager.userCoordinate else { return }
            if !hasCenteredOnInitialUserLocation || locationManager.isFollowingUser {
                hasCenteredOnInitialUserLocation = true
                followUserCoordinate(userCoord)
            } else {
                refreshMapData()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            // 72時間を過ぎた速報を地図から外し、10分以上たっていれば取り直す
            let beforeCount = snsReports.count
            snsReports.removeAll { !SNSAccidentService.isRecentPost($0.postedAt) }
            if snsReports.count != beforeCount {
                refreshMapData()
            }
            if let last = lastSNSRefreshAt, Date().timeIntervalSince(last) > 600 {
                Task { await refreshSNSFeed() }
            }
        }
        .task {
            await initializeAppData()
        }
    }

    @ViewBuilder
    private var mapLayer: some View {
        let activeSNS = filter.showSNSReports
            ? snsReports.filter { !filter.hiddenSNSReportIDs.contains($0.id) }
            : []
        FallbackMapKitView(
            records: visibleRecords,
            snsReports: activeSNS,
            hotspots: hotspots,
            displayMode: filter.displayMode,
            userCoordinate: locationManager.userCoordinate,
            cameraCenter: $cameraCenter,
            cameraMoveTrigger: cameraMoveTrigger,
            onRegionChanged: { box, center, zoom in
                currentBoundingBox = box
                cameraCenter = center
                cameraZoom = zoom
                refreshMapData()
            },
            onSelectAccident: { selectedAccident = $0 },
            onSelectSNSReport: { selectedSNSReport = $0 },
            onUserInteraction: {
                if locationManager.isFollowingUser {
                    locationManager.isFollowingUser = false
                }
            }
        )
    }
}

// MARK: - ContentView Subviews & Logic

extension ContentView {
    private var topDangerBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                if let assessment = dangerAssessment {
                    Image(systemName: assessment.level.symbolName)
                        .font(.title2)
                        .foregroundStyle(colorForDanger(assessment.level))

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            let radiusInt = Int(assessment.radiusMeters)
                            let radiusText = radiusInt >= 1000 ? "\(radiusInt / 1000)km" : "\(radiusInt)m"
                            Text(isDiagnosingCurrentLocation ? "現在地" : "地図中心")
                                .font(.caption2.bold())
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(isDiagnosingCurrentLocation ? Color.blue : Color.secondary, in: Capsule())
                                .fixedSize()
                            Text(L10n.format("周辺%@: %@", radiusText, assessment.level.localizedName))
                                .font(.subheadline.bold())
                                .lineLimit(1)
                                .minimumScaleFactor(0.7)
                                .allowsTightening(true)
                            Text("(\(assessment.score)/100)")
                                .font(.caption.monospacedDigit().bold())
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(colorForDanger(assessment.level).opacity(0.18), in: Capsule())
                                .fixedSize()
                        }
                        let nightPct = Int((assessment.nightAccidentRatio * 100).rounded())
                        Text("人身事故 \(assessment.totalAccidents)件（死亡 \(assessment.fatalAccidents)件 / 夜間 \(nightPct)%）")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if assessment.radiusMeters < DangerAnalyzer.minimumEffectiveRadiusMeters {
                            // 件数は選んだ半径、スコアは300m圏で算出していることを明示する
                            Text(L10n.format("スコアは半径%dm圏の事故密度で算出", Int(DangerAnalyzer.minimumEffectiveRadiusMeters)))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                } else if dataLoadErrorMessage != nil {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                    Text("事故データを読み込めないため危険度を表示できません")
                        .font(.subheadline)
                } else {
                    ProgressView()
                    Text("事故統計データを集計中...")
                        .font(.subheadline)
                }

                Spacer()

                Button {
                    withAnimation(.spring(duration: 0.25)) {
                        isShowingDangerDetail.toggle()
                    }
                } label: {
                    Image(systemName: isShowingDangerDetail ? "chevron.up.circle.fill" : "info.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
                .accessibilityLabel(L10n.tr(isShowingDangerDetail ? "診断詳細を閉じる" : "診断詳細を開く"))
            }

            if isShowingDangerDetail, let assessment = dangerAssessment {
                Divider()
                Text(assessment.safetyAdvice)
                    .font(.caption)
                    .foregroundStyle(.primary)

                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "clock.badge.exclamationmark.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                    Text(assessment.currentTimeSlotAdvice)
                        .font(.caption)
                        .foregroundStyle(.primary)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                HStack {
                    Label("最多類型: \(assessment.dominantAccidentType)", systemImage: "car.2.fill")
                    Spacer()
                    Label("多発地点監視: \(locationManager.monitoredHotspots.count)箇所", systemImage: "bell.badge.fill")
                }
                .font(.caption2)
                .foregroundStyle(.secondary)

                HStack(spacing: 8) {
                    Button {
                        newLocationName = ""
                        isShowingSaveLocationAlert = true
                    } label: {
                        Label("お気に入り保存", systemImage: "star.fill")
                            .font(.caption.bold())
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.bordered)

                    Button {
                        isShowingShareReportSheet = true
                    } label: {
                        Label("診断カードをシェア", systemImage: "square.and.arrow.up")
                            .font(.caption.bold())
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        }
        .padding(12)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .shadow(color: .black.opacity(0.12), radius: 6, y: 3)
    }

    private var quickControlBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if !purchaseManager.isProActive {
                    Button {
                        isShowingPaywallSheet = true
                    } label: {
                        Image(systemName: "crown.fill")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.orange)
                            .frame(width: 34, height: 34)
                            .background(.ultraThinMaterial, in: Circle())
                            .overlay(Circle().stroke(Color.orange.opacity(0.45), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L10n.tr("事故マップ Pro（年額プラン）"))
                }

                pillButton(
                    title: locationManager.isFollowingUser ? "現在地追従中" : "現在地へ移動",
                    icon: locationManager.isFollowingUser ? "location.fill" : "location",
                    activeColor: locationManager.isFollowingUser ? .blue : nil
                ) {
                    if locationManager.isLocationDeniedOrRestricted {
                        locationManager.isFollowingUser = false
                        isShowingLocationSettingsAlert = true
                        return
                    }
                    locationManager.isFollowingUser.toggle()
                    if locationManager.isFollowingUser {
                        if let coord = locationManager.userCoordinate {
                            followUserCoordinate(coord)
                        } else {
                            locationManager.requestPermissionsAndStart()
                        }
                    }
                }

                pillButton(
                    title: locationManager.isVoiceAnnouncementEnabled ? "音声案内ON" : "音声案内OFF",
                    icon: locationManager.isVoiceAnnouncementEnabled ? "speaker.wave.2.fill" : "speaker.slash.fill",
                    activeColor: locationManager.isVoiceAnnouncementEnabled ? .teal : nil
                ) {
                    locationManager.isVoiceAnnouncementEnabled.toggle()
                }

                pillButton(
                    title: L10n.format("お気に入り(%d)", savedLocations.count),
                    icon: "star.fill",
                    activeColor: savedLocations.isEmpty ? nil : .orange
                ) {
                    isShowingSavedLocationsSheet = true
                }

                pillButton(
                    title: filter.hasActiveCriteria ? "絞り込み中" : "絞り込み・都市選択",
                    icon: "slider.horizontal.3",
                    activeColor: filter.hasActiveCriteria ? .accentColor : nil
                ) {
                    isShowingFilterSheet = true
                }

                let activeSNSCount = snsReports.filter { !filter.hiddenSNSReportIDs.contains($0.id) }.count
                Menu {
                    Button {
                        locationManager.isBackgroundModeEnabled.toggle()
                    } label: {
                        Label(
                            locationManager.isBackgroundModeEnabled ? L10n.tr("バックグラウンドON") : L10n.tr("バックグラウンドOFF"),
                            systemImage: locationManager.isBackgroundModeEnabled ? "moon.stars.fill" : "moon.stars"
                        )
                    }

                    Button {
                        filter.displayMode = (filter.displayMode == .cluster) ? .heatmap : .cluster
                    } label: {
                        Label(
                            filter.displayMode == .cluster ? L10n.tr("ヒートマップへ切替") : L10n.tr("ピン表示へ切替"),
                            systemImage: filter.displayMode == .cluster ? "flame.fill" : "mappin.and.ellipse"
                        )
                    }

                    Button {
                        filter.severity = (filter.severity == .fatalOnly) ? .all : .fatalOnly
                    } label: {
                        Label(
                            filter.severity == .fatalOnly ? L10n.tr("死亡事故のみ（表示中）") : L10n.tr("死亡事故のみ"),
                            systemImage: "xmark.octagon.fill"
                        )
                    }

                    Divider()

                    Button {
                        filter.showSNSReports.toggle()
                    } label: {
                        Label(
                            L10n.format("SNS速報(未確認): %d件", activeSNSCount),
                            systemImage: filter.showSNSReports ? "checkmark.circle.fill" : "circle"
                        )
                    }

                    Button {
                        guard !isRefreshingSNS else { return }
                        Task { await refreshSNSFeed(showToast: true) }
                    } label: {
                        Label(
                            isRefreshingSNS ? L10n.tr("更新中...") : L10n.tr("SNS更新"),
                            systemImage: "arrow.clockwise"
                        )
                    }

                    Divider()

                    Button {
                        isShowingBugReportSheet = true
                    } label: {
                        Label("バグ報告", systemImage: "ladybug.fill")
                    }
                } label: {
                    let hasExtraActive = locationManager.isBackgroundModeEnabled || filter.severity == .fatalOnly || filter.displayMode == .heatmap
                    Label("その他", systemImage: "ellipsis.circle.fill")
                        .font(.caption.bold())
                        .padding(.horizontal, 11)
                        .padding(.vertical, 7)
                        .background(hasExtraActive ? Color.indigo : Color(.secondarySystemBackground))
                        .foregroundStyle(hasExtraActive ? .white : .primary)
                        .clipShape(Capsule())
                        .shadow(color: .black.opacity(0.1), radius: 2, y: 1)
                }
            }
        }
    }

    private func pillButton(title: String, icon: String, activeColor: Color?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(LocalizedStringKey(title), systemImage: icon)
                .font(.caption.bold())
                .padding(.horizontal, 11)
                .padding(.vertical, 7)
                .background(activeColor ?? Color(.secondarySystemBackground))
                .foregroundStyle(activeColor != nil ? .white : .primary)
                .clipShape(Capsule())
        }
    }

    private var reducedAccuracyNoticeBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "location.slash.circle.fill")
                .foregroundStyle(.orange)
            Text("「正確な位置情報」がオフのため、事故多発地点への接近警告は動作しません（設定アプリ > プライバシー > 位置情報 で変更できます）。")
                .font(.caption2)
                .foregroundStyle(.primary)
            Spacer()
        }
        .padding(8)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10))
    }

    private func errorBanner(message: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
            Text(message)
                .font(.caption)
            Spacer()
        }
        .padding(8)
        .background(Color.red.opacity(0.15), in: RoundedRectangle(cornerRadius: 10))
    }

    private var locationDeniedBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "location.slash.fill")
                .foregroundStyle(.orange)
            Text("位置情報がオフのため地図中心を診断中です")
                .font(.caption2)
                .foregroundStyle(.primary)
            Spacer()
            Button("設定を開く") {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            }
            .font(.caption2.bold())
            .buttonStyle(.bordered)
        }
        .padding(8)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10))
    }

    private func hotspotProximityBanner(spot: AccidentHotspot) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "speaker.wave.3.fill")
                .font(.title3)
                .foregroundStyle(.white)
            VStack(alignment: .leading, spacing: 3) {
                Text(spot.alertTitle)
                    .font(.caption.bold())
                    .foregroundStyle(.white)
                Text(spot.alertBody)
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.95))
            }
            Spacer()
            Button {
                locationManager.activeHotspotAlert = nil
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.white.opacity(0.85))
            }
            .accessibilityLabel(L10n.tr("接近通知を閉じる"))
        }
        .padding(10)
        .background(Color.red.gradient, in: RoundedRectangle(cornerRadius: 12))
        .shadow(radius: 5)
    }

    private var bottomStatusLegendBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                legendToggleChip(
                    label: "死亡",
                    color: .red,
                    isActive: filter.showFatalAccidents
                ) {
                    filter.toggleVisibility(for: .fatal)
                }
                legendToggleChip(
                    label: "複数負傷",
                    color: .orange,
                    isActive: filter.showMultipleInjuryAccidents
                ) {
                    filter.toggleVisibility(for: .multipleInjury)
                }
                legendToggleChip(
                    label: "負傷(1名)",
                    color: .yellow,
                    isActive: filter.showSingleInjuryAccidents
                ) {
                    filter.toggleVisibility(for: .singleInjury)
                }
                legendToggleChip(
                    label: "SNS",
                    color: .purple,
                    isActive: filter.showSNSReports
                ) {
                    filter.showSNSReports.toggle()
                }
            }

            HStack {
                Text(
                    dataStore.latestYear > 0
                        ? String(format: L10n.tr("タップで表示切替・出典: 警察庁(〜%d年)"), Int(dataStore.latestYear))
                        : L10n.tr("タップで表示切替")
                )
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                Spacer()
                Text("表示 \(visibleRecords.count)/\(totalMatchedInBox)件")
                    .font(.caption.weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18))
        .shadow(color: .black.opacity(0.08), radius: 4, y: 2)
    }

    private func legendToggleChip(
        label: String,
        color: Color,
        isActive: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Circle()
                    .fill(isActive ? color : Color.gray.opacity(0.35))
                    .overlay(Circle().stroke(color, lineWidth: isActive ? 0 : 1.5))
                    .frame(width: 12, height: 12)
                Text(LocalizedStringKey(label))
                    .font(.footnote.weight(.bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .strikethrough(!isActive)
                    .foregroundStyle(isActive ? .primary : .secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 8)
            .padding(.vertical, 9)
            .background(
                isActive ? color.opacity(0.18) : Color.secondary.opacity(0.08),
                in: Capsule()
            )
            .overlay(
                Capsule()
                    .stroke(isActive ? color.opacity(0.65) : Color.gray.opacity(0.3), lineWidth: 1.2)
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L10n.format("%@の表示切り替え", L10n.tr(label)))
        .accessibilityValue(L10n.tr(isActive ? "表示中" : "非表示"))
    }

    private func initializeAppData() async {
        if !hasSeenOnboarding && CLLocationManager().authorizationStatus != .notDetermined {
            hasSeenOnboarding = true
        }
        if hasSeenOnboarding {
            locationManager.requestPermissionsAndStart()
        } else {
            isShowingOnboardingSheet = true
        }

        do {
            let store = try await Task.detached(priority: .userInitiated) {
                try AccidentDataStore()
            }.value
            self.dataStore = store
            locationManager.attachDataStore(store)
            rescoreSavedLocationsIfNeeded()
        } catch {
            self.dataLoadErrorMessage = error.localizedDescription
        }

        self.snsReports = snsService.loadBundledReports()

        if let userCoord = locationManager.userCoordinate {
            hasCenteredOnInitialUserLocation = true
            followUserCoordinate(userCoord)
        } else {
            refreshMapData()
        }

        await refreshSNSFeed()
    }

    private func refreshMapData() {
        let store = dataStore
        guard store.totalCount > 0 else { return } // 読み込み完了前は「0件・低」を出さない
        refreshGeneration += 1
        let generation = refreshGeneration
        let box = currentBoundingBox
        let currentFilter = filter
        let targetCoord = activeDiagnosisCoordinate
        let radius = currentFilter.diagnosisRadius.meters
        let latestYear = store.latestYear
        let visibleSNS = snsReports.filter { !currentFilter.hiddenSNSReportIDs.contains($0.id) }

        Task.detached(priority: .userInitiated) {
            // 地図に描く件数（300/450）と取得件数を揃え、「表示 n/m件」を実際の描画数にする
            var displayFilter = currentFilter
            displayFilter.maxVisibleRecords = FallbackMapKitView.maxDrawnRecords(for: currentFilter.displayMode)
            let queryResult = store.queryRecords(in: box, filter: displayFilter)
            let neutralFilter = AccidentFilter()
            let nearbyRecords = store.recordsNear(coordinate: targetCoord, radiusMeters: radius, filter: neutralFilter)
            let scoringRadius = max(radius, DangerAnalyzer.minimumEffectiveRadiusMeters)
            let scoringRecords = scoringRadius > radius
                ? store.recordsNear(coordinate: targetCoord, radiusMeters: scoringRadius, filter: neutralFilter)
                : nearbyRecords

            // 地図の多発地点は表示フィルタ・間引きに左右されない最新年の全件から求める（広域表示では出さない）
            let boxSpan = max(box.maxLatitude - box.minLatitude, box.maxLongitude - box.minLongitude)
            var hotspotFilter = AccidentFilter()
            hotspotFilter.yearFilter = .specific(latestYear)
            hotspotFilter.maxVisibleRecords = 50_000
            let hotspotSource = boxSpan <= 0.12 ? store.queryRecords(in: box, filter: hotspotFilter).records : []
            let detectedHotspots = DangerAnalyzer.detectHotspots(
                from: hotspotSource,
                minimumCount: 5,
                targetYear: latestYear
            )
            let assessment = DangerAnalyzer.evaluate(
                center: targetCoord,
                accidentsInRadius: nearbyRecords,
                allSNSReports: visibleSNS,
                radiusMeters: radius,
                yearsCovered: max(1, store.significantYears.count),
                scoringAccidents: scoringRecords,
                scoringRadiusMeters: scoringRadius
            )

            await MainActor.run {
                guard generation == self.refreshGeneration else { return }
                self.visibleRecords = queryResult.records
                self.totalMatchedInBox = queryResult.totalMatchedInBox
                self.hotspots = detectedHotspots
                self.dangerAssessment = assessment
                WidgetSnapshotStore.save(assessment, isCurrentLocation: self.isDiagnosingCurrentLocation)
            }
        }
    }

    private func refreshSNSFeed(showToast: Bool = false) async {
        guard !isRefreshingSNS else { return }
        isRefreshingSNS = true
        defer { isRefreshingSNS = false }

        let result = await snsService.fetchLatestFreeSNSReports(existingReports: snsReports)
        snsReports = result.reports
        lastSNSRefreshAt = Date()
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        lastSNSUpdatedText = L10n.format("%@ 更新", formatter.string(from: Date()))
        refreshMapData()

        if showToast {
            let msg = result.didFetchAny
                ? L10n.format("SNS速報を更新しました（新着 %d件）", result.newCount)
                : L10n.tr("オフラインのため最新データを取得できませんでした")
            withAnimation { snsToastMessage = msg }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                withAnimation {
                    if self.snsToastMessage == msg {
                        self.snsToastMessage = nil
                    }
                }
            }
        }
    }

    private func followUserCoordinate(_ coord: CLLocationCoordinate2D) {
        cameraCenter = coord
        cameraMoveTrigger += 1
        let halfSpanLat = max(0.00125, (currentBoundingBox.maxLatitude - currentBoundingBox.minLatitude) / 2.0)
        let halfSpanLon = max(0.00125, (currentBoundingBox.maxLongitude - currentBoundingBox.minLongitude) / 2.0)
        currentBoundingBox = CoordinateBoundingBox(
            minLatitude: coord.latitude - halfSpanLat,
            maxLatitude: coord.latitude + halfSpanLat,
            minLongitude: coord.longitude - halfSpanLon,
            maxLongitude: coord.longitude + halfSpanLon
        )
        refreshMapData()
    }

    private func jumpToCoordinate(_ coord: CLLocationCoordinate2D) {
        cameraCenter = coord
        cameraZoom = 17.5
        cameraMoveTrigger += 1
        currentBoundingBox = CoordinateBoundingBox(
            minLatitude: coord.latitude - 0.00125,
            maxLatitude: coord.latitude + 0.00125,
            minLongitude: coord.longitude - 0.00125,
            maxLongitude: coord.longitude + 0.00125
        )
        refreshMapData()
    }

    private func saveCurrentLocationSnapshot() {
        guard let assessment = dangerAssessment else { return }
        let targetCoord = activeDiagnosisCoordinate
        let trimmed = newLocationName.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName = trimmed.isEmpty
            ? L10n.format("保存地点 #%d", savedLocations.count + 1)
            : trimmed
        let item = SavedLocationItem(
            name: displayName,
            latitude: targetCoord.latitude,
            longitude: targetCoord.longitude,
            score: assessment.score,
            levelRawValue: assessment.level.rawValue,
            totalAccidents: assessment.totalAccidents,
            fatalAccidents: assessment.fatalAccidents,
            radiusMeters: assessment.radiusMeters
        )
        savedLocations.insert(item, at: 0)
        SavedLocationStore.save(savedLocations)
        newLocationName = ""
        if savedLocations.count >= 2 {
            recordEngagementAction()
        }
    }

    /// v1.0.4 以前の式で保存されたお気に入りのスコアを、現在の式で計算し直す。
    private func rescoreSavedLocationsIfNeeded() {
        let store = dataStore
        let items = savedLocations
        guard store.totalCount > 0,
              items.contains(where: { $0.scoreVersion != SavedLocationItem.currentScoreVersion }) else { return }
        Task.detached(priority: .utility) {
            let years = max(1, store.significantYears.count)
            let updated = items.map { item -> SavedLocationItem in
                guard item.scoreVersion != SavedLocationItem.currentScoreVersion else { return item }
                let coord = CLLocationCoordinate2D(latitude: item.latitude, longitude: item.longitude)
                let neutral = AccidentFilter()
                let near = store.recordsNear(coordinate: coord, radiusMeters: item.radiusMeters, filter: neutral)
                let scoringRadius = max(item.radiusMeters, DangerAnalyzer.minimumEffectiveRadiusMeters)
                let scoring = scoringRadius > item.radiusMeters
                    ? store.recordsNear(coordinate: coord, radiusMeters: scoringRadius, filter: neutral)
                    : near
                let a = DangerAnalyzer.evaluate(
                    center: coord,
                    accidentsInRadius: near,
                    allSNSReports: [],
                    radiusMeters: item.radiusMeters,
                    yearsCovered: years,
                    scoringAccidents: scoring,
                    scoringRadiusMeters: scoringRadius
                )
                return SavedLocationItem(
                    id: item.id,
                    name: item.name,
                    latitude: item.latitude,
                    longitude: item.longitude,
                    score: a.score,
                    levelRawValue: a.level.rawValue,
                    totalAccidents: a.totalAccidents,
                    fatalAccidents: a.fatalAccidents,
                    radiusMeters: item.radiusMeters,
                    savedAt: item.savedAt
                )
            }
            await MainActor.run {
                // 計算中に追加・削除された地点を上書きしないよう、id で突き合わせて反映する
                let rescored = Dictionary(updated.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                savedLocations = savedLocations.map { current in
                    guard current.scoreVersion != SavedLocationItem.currentScoreVersion,
                          var item = rescored[current.id] else { return current }
                    item.name = current.name
                    return item
                }
                SavedLocationStore.save(savedLocations)
            }
        }
    }

    private func recordEngagementAction() {
        guard locationManager.isSafeForInterruptions else { return }
        if ReviewPromptManager.recordActionAndShouldRequestReview() {
            requestReview()
            return
        }
        AdMobService.shared.recordActionAndPresentInterstitialIfReady(
            isMovingFast: false,
            isBackgroundMode: locationManager.isBackgroundModeEnabled
        )
    }

    private func scheduleInterstitialCheck() {
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(500))
            guard locationManager.isSafeForInterruptions else { return }
            AdMobService.shared.recordActionAndPresentInterstitialIfReady(
                isMovingFast: false,
                isBackgroundMode: locationManager.isBackgroundModeEnabled
            )
        }
    }

    private func colorForDanger(_ level: DangerLevel) -> Color {
        level.displayColor
    }
}

/// 危険度ランクの色（全画面で共通。白背景で 3:1 以上、隣り合うランクは色相を20°以上離す）
extension DangerLevel {
    var displayColor: Color {
        switch self {
        case .safe: return Color(red: 0.12, green: 0.55, blue: 0.25)    // 白との比 4.3:1
        case .caution: return Color(red: 0.60, green: 0.50, blue: 0.0)  // 黄土色 3.9:1（色相50°）
        case .warning: return Color(red: 0.90, green: 0.40, blue: 0.0)  // 濃い橙 3.4:1（色相27°）
        case .critical: return .red                                      // 3.5:1
        }
    }
}
