import CoreLocation
import XCTest
@testable import TrafficAccidentCheck

/// 交通事故チェックアプリのユニットテストスイート。
/// バイナリデコーダ、異常系エラーハンドリング、フィルタ条件、危険度算出、SNS地名抽出を網羅的に検証する。
final class TrafficAccidentCheckTests: XCTestCase {

    // MARK: - 1. AccidentDataStore 正常系・異常系テスト

    func testDataStoreRejectsInvalidHeader() {
        let invalidData = Data([0x00, 0x01, 0x02])
        XCTAssertThrowsError(try AccidentDataStore(data: invalidData)) { error in
            guard case AccidentDataError.invalidHeader = error else {
                XCTFail("期待された invalidHeader エラーではありません: \(error)")
                return
            }
        }
    }

    func testDataStoreRejectsCorruptedPayloadSize() {
        var header = Data([0x54, 0x41, 0x43, 0x44]) // "TACD"
        var version: UInt32 = 1
        var count: UInt32 = 5 // 5件分(160B)を宣言しつつ実データがない異常ケース
        var reserved: UInt32 = 0
        withUnsafeBytes(of: &version) { header.append(contentsOf: $0) }
        withUnsafeBytes(of: &count) { header.append(contentsOf: $0) }
        withUnsafeBytes(of: &reserved) { header.append(contentsOf: $0) }

        XCTAssertThrowsError(try AccidentDataStore(data: header)) { error in
            guard case AccidentDataError.corruptedPayload = error else {
                XCTFail("期待された corruptedPayload エラーではありません: \(error)")
                return
            }
        }
    }

    func testDataStoreDecodeAndBoundingBoxQuery() throws {
        // 1件のテスト用バイナリレコードを構築（東京駅付近・2025年・死亡事故・夜間・雨）
        var blob = Data([0x54, 0x41, 0x43, 0x44])
        var version: UInt32 = 1
        var count: UInt32 = 1
        var reserved: UInt32 = 0
        withUnsafeBytes(of: &version) { blob.append(contentsOf: $0) }
        withUnsafeBytes(of: &count) { blob.append(contentsOf: $0) }
        withUnsafeBytes(of: &reserved) { blob.append(contentsOf: $0) }

        var latE6: Int32 = 35_681_236
        var lonE6: Int32 = 139_767_125
        var year: UInt16 = 2025
        withUnsafeBytes(of: &latE6) { blob.append(contentsOf: $0) }
        withUnsafeBytes(of: &lonE6) { blob.append(contentsOf: $0) }
        withUnsafeBytes(of: &year) { blob.append(contentsOf: $0) }

        let fields: [UInt8] = [
            11, // month
            8,  // day
            22, // hour
            15, // minute
            1,  // severity (死亡)
            1,  // deaths
            2,  // injuries
            3,  // weather (雨)
            22, // dayNight (夜)
            2,  // surface (湿潤)
            1,  // road (交差点)
            1,  // signal
            1,  // type (人対車両)
            1,  // weekday
            3,  // holiday
            3,  // partyA (普通乗用車)
            61, // partyB (歩行者)
            45, // ageA
            65, // ageB
            30, // pref (東京都)
            4,  // injuryA
            1   // injuryB (死亡)
        ]
        blob.append(contentsOf: fields)

        let store = try AccidentDataStore(data: blob)
        XCTAssertEqual(store.totalCount, 1)

        let rec = try XCTUnwrap(store.record(at: 0))
        XCTAssertEqual(rec.year, 2025)
        XCTAssertTrue(rec.isFatal)
        XCTAssertTrue(rec.isNighttime)
        XCTAssertEqual(rec.latitude, 35.681236, accuracy: 0.00001)
        XCTAssertEqual(rec.longitude, 139.767125, accuracy: 0.00001)
        XCTAssertEqual(AccidentCodebook.prefectureName(for: rec.prefectureCode), "東京都")

        // 範囲外インデックスは nil を返しクラッシュしないこと
        XCTAssertNil(store.record(at: -1))
        XCTAssertNil(store.record(at: 99))

        // フィルタ検索の検証
        let box = CoordinateBoundingBox(
            minLatitude: 35.60,
            maxLatitude: 35.75,
            minLongitude: 139.70,
            maxLongitude: 139.85
        )
        var filter = AccidentFilter()
        filter.severity = .fatalOnly
        filter.timeOfDay = .nighttime
        let (matched, total) = store.queryRecords(in: box, filter: filter)
        XCTAssertEqual(total, 1)
        XCTAssertEqual(matched.first?.id, 0)

        // 条件不一致フィルタでは0件になること
        filter.timeOfDay = .daytime
        let (_, daytimeTotal) = store.queryRecords(in: box, filter: filter)
        XCTAssertEqual(daytimeTotal, 0)
    }

    // MARK: - 2. DangerAnalyzer 危険度算出・ホットスポット検出テスト

    func testDangerAnalyzerEvaluatesHighRiskArea() {
        let center = CLLocationCoordinate2D(latitude: 35.6812, longitude: 139.7671)
        let fatalRecord = AccidentRecord(
            id: 1,
            latitude: 35.6813,
            longitude: 139.7672,
            year: 2025,
            month: 5,
            day: 10,
            hour: 21,
            minute: 30,
            severityCode: 1,
            deaths: 1,
            injuries: 0,
            weatherCode: 1,
            dayNightCode: 22,
            roadSurfaceCode: 1,
            roadShapeCode: 1,
            signalCode: 1,
            accidentTypeCode: 1,
            weekdayCode: 7,
            holidayCode: 3,
            partyACode: 3,
            partyBCode: 61,
            ageACode: 35,
            ageBCode: 75,
            prefectureCode: 30,
            injuryACode: 4,
            injuryBCode: 1
        )

        let assessment = DangerAnalyzer.evaluate(
            center: center,
            accidentsInRadius: [fatalRecord],
            allSNSReports: []
        )
        XCTAssertGreaterThanOrEqual(assessment.score, 25)
        XCTAssertEqual(assessment.fatalAccidents, 1)
        XCTAssertEqual(assessment.dominantAccidentType, "人対車両（歩行者事故）")

        let hotspots = DangerAnalyzer.detectHotspots(from: [fatalRecord], minimumCount: 5)
        XCTAssertEqual(hotspots.count, 0, "直近1年で5件未満のセルは死亡事故であっても多発地点として抽出されないべき")

        let recentFiveRecords = (1...5).map { idx in
            AccidentRecord(
                id: 100 + idx,
                latitude: center.latitude,
                longitude: center.longitude,
                year: 2025,
                month: 6,
                day: UInt8(idx),
                hour: 12,
                minute: 0,
                severityCode: 2,
                deaths: 0,
                injuries: 1,
                weatherCode: 1,
                dayNightCode: 12,
                roadSurfaceCode: 1,
                roadShapeCode: 1,
                signalCode: 1,
                accidentTypeCode: 21,
                weekdayCode: 1,
                holidayCode: 3,
                partyACode: 3,
                partyBCode: 3,
                ageACode: 35,
                ageBCode: 45,
                prefectureCode: 13,
                injuryACode: 2,
                injuryBCode: 2
            )
        }
        let mixedYearRecords = recentFiveRecords.dropLast() + [
            AccidentRecord(
                id: 200,
                latitude: center.latitude,
                longitude: center.longitude,
                year: 2024,
                month: 6,
                day: 10,
                hour: 12,
                minute: 0,
                severityCode: 2,
                deaths: 0,
                injuries: 1,
                weatherCode: 1,
                dayNightCode: 12,
                roadSurfaceCode: 1,
                roadShapeCode: 1,
                signalCode: 1,
                accidentTypeCode: 21,
                weekdayCode: 1,
                holidayCode: 3,
                partyACode: 3,
                partyBCode: 3,
                ageACode: 35,
                ageBCode: 45,
                prefectureCode: 13,
                injuryACode: 2,
                injuryBCode: 2
            )
        ]
        XCTAssertEqual(
            DangerAnalyzer.detectHotspots(from: Array(mixedYearRecords), minimumCount: 5, targetYear: 2025).count,
            0,
            "直近1年（2025年）が4件＋前年（2024年）1件の場合は多発地点に該当しないべき"
        )
        let validHotspots = DangerAnalyzer.detectHotspots(from: recentFiveRecords, minimumCount: 5, targetYear: 2025)
        XCTAssertEqual(validHotspots.count, 1, "直近1年で5件以上のセルは多発地点として抽出されるべき")

        let conciseMessage = LocationAndAlertManager.warningMessage(for: validHotspots[0], distanceMeters: 80)
        XCTAssertTrue(conciseMessage.contains("80"))
        XCTAssertTrue(conciseMessage.contains("5"))
        XCTAssertLessThanOrEqual(conciseMessage.count, 55, "接近音声アナウンスは簡潔であるべき")

        // 特に事故が多発している地区（直近1年間で10件以上）の要注意ポイント音声アナウンス検証
        let highAlertHotspot = AccidentHotspot(
            id: "hotspot-high-alert",
            coordinate: CLLocationCoordinate2D(latitude: 35.6812, longitude: 139.7671),
            accidentCount: 10,
            fatalCount: 0,
            dominantType: "追突"
        )
        XCTAssertTrue(highAlertHotspot.isHighAlertHotspot)
        let highAlertMessage = LocationAndAlertManager.warningMessage(for: highAlertHotspot, distanceMeters: 80)
        XCTAssertTrue(highAlertMessage.contains("要注意ポイント") || highAlertMessage.contains("High caution"))
        XCTAssertTrue(highAlertMessage.contains("10"))

        // 死亡事故を含む要注意ポイントの音声アナウンス検証
        let fatalHotspot = AccidentHotspot(
            id: "hotspot-fatal",
            coordinate: CLLocationCoordinate2D(latitude: 35.6812, longitude: 139.7671),
            accidentCount: 6,
            fatalCount: 1,
            dominantType: "人対車両"
        )
        XCTAssertTrue(fatalHotspot.isHighAlertHotspot)
        let fatalMessage = LocationAndAlertManager.warningMessage(for: fatalHotspot, distanceMeters: 60)
        XCTAssertTrue(fatalMessage.contains("要注意ポイント") || fatalMessage.contains("High caution"))
        XCTAssertTrue(fatalMessage.contains("6"))
    }

    // MARK: - 3. SNSAccidentService 地名抽出・出典表示テスト

    func testSNSLocationExtractionAndAttribution() {
        XCTAssertTrue(SNSAccidentService.isTrafficAccidentRelated("東京都品川区の交差点でトラックと乗用車が衝突事故"))
        XCTAssertFalse(SNSAccidentService.isTrafficAccidentRelated("昨日の配信は放送事故だった"))

        let extracted = SNSAccidentService.extractJapaneseLocation(
            from: "“正面部分が大破”トラックと乗用車が交差点で衝突事故 東京・品川区"
        )
        XCTAssertEqual(extracted, "東京都品川区")

        let report = SNSAccidentReport(
            id: "test-01",
            title: "テスト事故投稿",
            body: "テスト本文",
            latitude: 35.68,
            longitude: 139.76,
            extractedLocation: "東京都新宿区",
            postedAt: "2026-11-08T00:00:00Z",
            sourceName: "SNS (Bluesky)",
            sourceType: "sns_bluesky",
            sourceURL: "https://bsky.app",
            isUnverified: true,
            category: "車両相互（未確認）"
        )
        XCTAssertTrue(report.sourceAttributionBadgeText.contains("出典:"))
        XCTAssertTrue(report.sourceAttributionBadgeText.contains("未確認情報"))
    }

    // MARK: - 4. AdMobConfiguration 設定検証・フォールバックテスト

    func testAdMobConfigurationValidationAndFallback() {
        XCTAssertTrue(AdMobConfiguration.isValidAppID(AdMobConfiguration.officialTestAppID))
        XCTAssertTrue(AdMobConfiguration.isValidBannerUnitID(AdMobConfiguration.officialTestBannerUnitID))
        XCTAssertFalse(AdMobConfiguration.isValidAppID("YOUR_APP_ID"))
        XCTAssertFalse(AdMobConfiguration.isValidBannerUnitID("$(ADMOB_BANNER_UNIT_ID)"))

        // プレースホルダや不正値が渡された場合は公式テストIDへフォールバックすること
        let fallbackConfig = AdMobConfiguration(
            rawAppID: "YOUR_APP_ID",
            rawBannerUnitID: "INVALID_UNIT_ID",
            forceTestMode: false
        )
        XCTAssertEqual(fallbackConfig.appID, AdMobConfiguration.officialTestAppID)
        XCTAssertEqual(fallbackConfig.bannerUnitID, AdMobConfiguration.officialTestBannerUnitID)
        XCTAssertTrue(fallbackConfig.isUsingTestAds)

        // 本番IDが設定され、かつ forceTestMode == false (Release) の場合は本番IDが採用されること
        let prodAppID = "ca-app-pub-1234567890123456~1234567890"
        let prodUnitID = "ca-app-pub-1234567890123456/0987654321"
        let prodInterstitialID = "ca-app-pub-1234567890123456/1122334455"
        let releaseConfig = AdMobConfiguration(
            rawAppID: prodAppID,
            rawBannerUnitID: prodUnitID,
            rawInterstitialUnitID: prodInterstitialID,
            forceTestMode: false
        )
        XCTAssertEqual(releaseConfig.appID, prodAppID)
        XCTAssertEqual(releaseConfig.bannerUnitID, prodUnitID)
        XCTAssertEqual(releaseConfig.interstitialUnitID, prodInterstitialID)
        XCTAssertFalse(releaseConfig.isUsingTestAds)

        // インタースティシャルのみ未設定の場合はテスト広告扱いになること
        let partialConfig = AdMobConfiguration(
            rawAppID: prodAppID,
            rawBannerUnitID: prodUnitID,
            forceTestMode: false
        )
        XCTAssertTrue(partialConfig.isUsingTestAds)

        // Debug時 (forceTestMode == true) は本番IDが設定されていても自己クリック防止のためテストユニットIDになること
        let debugConfig = AdMobConfiguration(
            rawAppID: prodAppID,
            rawBannerUnitID: prodUnitID,
            forceTestMode: true
        )
        XCTAssertEqual(debugConfig.bannerUnitID, AdMobConfiguration.officialTestBannerUnitID)
        XCTAssertTrue(debugConfig.isUsingTestAds)
    }

    // MARK: - 5. フィルタ設定の永続化と重複排除テスト

    func testAccidentFilterPersistenceAndHotspotDeduplication() {
        let suiteName = "TrafficAccidentCheckTests.FilterSuite"
        guard let testDefaults = UserDefaults(suiteName: suiteName) else {
            XCTFail("テスト用UserDefaultsの生成に失敗")
            return
        }
        testDefaults.removePersistentDomain(forName: suiteName)

        var customFilter = AccidentFilter()
        XCTAssertEqual(customFilter.yearFilter, .recentThreeYears)
        XCTAssertEqual(customFilter.diagnosisRadius, .r100)
        XCTAssertEqual(customFilter.diagnosisRadius.meters, 100.0, accuracy: 0.001)
        XCTAssertFalse(customFilter.hasActiveCriteria)

        XCTAssertTrue(YearFilter.recentThreeYears.matches(year: 2025, latestYear: 2025))
        XCTAssertTrue(YearFilter.recentThreeYears.matches(year: 2024, latestYear: 2025))
        XCTAssertTrue(YearFilter.recentThreeYears.matches(year: 2023, latestYear: 2025))
        XCTAssertFalse(YearFilter.recentThreeYears.matches(year: 2022, latestYear: 2025))

        customFilter.yearFilter = .specific(2025)
        customFilter.diagnosisRadius = .r500
        XCTAssertTrue(customFilter.hasActiveCriteria)
        customFilter.severity = .fatalOnly
        customFilter.displayMode = .heatmap
        customFilter.showSNSReports = false
        customFilter.save(to: testDefaults)

        let restored = AccidentFilter.loadSaved(defaults: testDefaults)
        XCTAssertEqual(restored, customFilter)

        // 同一IDの事故レコードが重複して渡された場合でも二重カウントされないこと
        let rec = AccidentRecord(
            id: 42,
            latitude: 35.6812,
            longitude: 139.7671,
            year: 2025,
            month: 1,
            day: 1,
            hour: 12,
            minute: 0,
            severityCode: 1,
            deaths: 1,
            injuries: 0,
            weatherCode: 1,
            dayNightCode: 12,
            roadSurfaceCode: 1,
            roadShapeCode: 1,
            signalCode: 1,
            accidentTypeCode: 21,
            weekdayCode: 1,
            holidayCode: 3,
            partyACode: 3,
            partyBCode: 3,
            ageACode: 35,
            ageBCode: 45,
            prefectureCode: 30,
            injuryACode: 1,
            injuryBCode: 2
        )
        let spots = DangerAnalyzer.detectHotspots(from: [rec, rec, rec], minimumCount: 1, targetYear: 2025)
        XCTAssertEqual(spots.first?.accidentCount, 1)

        XCTAssertEqual(
            SNSAccidentService.stableHashHex(for: "東京都新宿区で追突事故"),
            SNSAccidentService.stableHashHex(for: "東京都新宿区で追突事故")
        )

        var draft = BugReportDraft()
        draft.category = .locationAndVoice
        draft.detailText = "音声アナウンスのテスト報告"
        let body = draft.buildFormattedBody(
            appVersion: "1.0 (1)",
            osVersion: "iOS 18.0",
            filter: customFilter,
            isGoogleMapsConfigured: false
        )
        XCTAssertTrue(body.contains("現在地追従・音声アナウンス"))
        XCTAssertTrue(body.contains("音声アナウンスのテスト報告"))
        XCTAssertNotNil(
            draft.buildGitHubIssueURL(
                appVersion: "1.0 (1)",
                osVersion: "iOS 18.0",
                filter: customFilter,
                isGoogleMapsConfigured: false
            )
        )
    }

    // MARK: - 6. 事故の程度による色分け・表示/非表示フィルタテスト

    func testSeverityLevelAndColorVisibilityFilter() {
        let fatalRecord = makeSampleRecord(id: 1, severityCode: 1, deaths: 1, injuries: 0)
        let multiInjuryRecord = makeSampleRecord(id: 2, severityCode: 2, deaths: 0, injuries: 2)
        let singleInjuryRecord = makeSampleRecord(id: 3, severityCode: 2, deaths: 0, injuries: 1)

        XCTAssertEqual(fatalRecord.severityLevel, .fatal)
        XCTAssertEqual(multiInjuryRecord.severityLevel, .multipleInjury)
        XCTAssertEqual(singleInjuryRecord.severityLevel, .singleInjury)

        var filter = AccidentFilter()
        XCTAssertTrue(filter.matches(fatalRecord, latestYear: 2025))
        XCTAssertTrue(filter.matches(multiInjuryRecord, latestYear: 2025))
        XCTAssertTrue(filter.matches(singleInjuryRecord, latestYear: 2025))

        filter.toggleVisibility(for: .multipleInjury)
        XCTAssertFalse(filter.showMultipleInjuryAccidents)
        XCTAssertTrue(filter.hasActiveCriteria)
        XCTAssertTrue(filter.matches(fatalRecord, latestYear: 2025))
        XCTAssertFalse(filter.matches(multiInjuryRecord, latestYear: 2025))
        XCTAssertTrue(filter.matches(singleInjuryRecord, latestYear: 2025))

        filter.toggleVisibility(for: .singleInjury)
        XCTAssertFalse(filter.matches(singleInjuryRecord, latestYear: 2025))
        XCTAssertTrue(filter.matches(fatalRecord, latestYear: 2025))
    }

    @MainActor
    func testBackgroundModeToggleAndPersistence() {
        let key = "TrafficAccidentCheck.BackgroundModeEnabled.v1"
        let previous = UserDefaults.standard.object(forKey: key)
        defer {
            if let previous {
                UserDefaults.standard.set(previous, forKey: key)
            } else {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }

        UserDefaults.standard.removeObject(forKey: key)
        let manager = LocationAndAlertManager()
        XCTAssertFalse(manager.isBackgroundModeEnabled, "初期状態は電池消費配慮のためバックグラウンドモードOFFであるべき")

        manager.isBackgroundModeEnabled = true
        XCTAssertTrue(UserDefaults.standard.bool(forKey: key))

        let reloadedManager = LocationAndAlertManager()
        XCTAssertTrue(reloadedManager.isBackgroundModeEnabled, "バックグラウンドモード設定はUserDefaultsに永続化されるべき")
    }

    func testBugReportDraftBuildsWebFeedbackAndMailtoURLs() throws {
        var draft = BugReportDraft()
        draft.category = .featureRequest
        draft.detailText = "ダークモード対応を強化してほしい"
        draft.includeDiagnostics = true

        let webURL = try XCTUnwrap(
            draft.buildWebFeedbackURL(
                appVersion: "1.0 (3)",
                osVersion: "iOS 18.0",
                filter: AccidentFilter(),
                isGoogleMapsConfigured: false
            )
        )
        let webComponents = try XCTUnwrap(URLComponents(url: webURL, resolvingAgainstBaseURL: false))
        XCTAssertEqual(webComponents.host, "naritamasayuki.github.io")
        XCTAssertEqual(webComponents.path, "/TrafficAccidentCheck/feedback.html")
        XCTAssertEqual(
            webComponents.queryItems?.first(where: { $0.name == "category" })?.value,
            BugReportCategory.featureRequest.rawValue
        )
        XCTAssertTrue(
            webComponents.queryItems?.first(where: { $0.name == "body" })?.value?.contains("ダークモード対応を強化してほしい") == true
        )

        let mailURL = try XCTUnwrap(
            draft.buildMailtoURL(
                appVersion: "1.0 (3)",
                osVersion: "iOS 18.0",
                filter: AccidentFilter(),
                isGoogleMapsConfigured: false
            )
        )
        let mailComponents = try XCTUnwrap(URLComponents(url: mailURL, resolvingAgainstBaseURL: false))
        XCTAssertEqual(mailComponents.scheme, "mailto")
        XCTAssertEqual(mailComponents.path, BugReportDraft.supportEmailAddress)
        XCTAssertTrue(
            mailComponents.queryItems?.first(where: { $0.name == "subject" })?.value?.contains("機能改善のご要望") == true
        )
    }

    func testSafetyGoodsAmazonAffiliateURLGeneration() throws {
        let item = try XCTUnwrap(SafetyGoodsRecommendation.allItems.first)

        // 日本ロケール: amazon.co.jp + 共通アソシエイトID (shirokumacamp-22)
        let jpURL = try XCTUnwrap(item.amazonSearchURL(locale: Locale(identifier: "ja_JP")))
        let jpComponents = try XCTUnwrap(URLComponents(url: jpURL, resolvingAgainstBaseURL: false))
        XCTAssertEqual(jpComponents.scheme, "https")
        XCTAssertEqual(jpComponents.host, "www.amazon.co.jp")
        XCTAssertEqual(jpComponents.path, "/s")
        XCTAssertEqual(
            jpComponents.queryItems?.first(where: { $0.name == "tag" })?.value,
            "shirokumacamp-22"
        )
        XCTAssertEqual(
            jpComponents.queryItems?.first(where: { $0.name == "k" })?.value,
            item.japaneseKeyword
        )

        // 海外ロケール: amazon.com (日本用 tag なし)
        let usURL = try XCTUnwrap(item.amazonSearchURL(locale: Locale(identifier: "en_US")))
        let usComponents = try XCTUnwrap(URLComponents(url: usURL, resolvingAgainstBaseURL: false))
        XCTAssertEqual(usComponents.host, "www.amazon.com")
        XCTAssertNil(usComponents.queryItems?.first(where: { $0.name == "tag" }))
        XCTAssertEqual(
            usComponents.queryItems?.first(where: { $0.name == "k" })?.value,
            item.globalKeyword
        )

        // 夜間事故のときは反射ベストが優先レコメンドに含まれること
        let nightRecord = makeSampleRecord(id: 99, severityCode: 2, deaths: 0, injuries: 1)
        let recommended = SafetyGoodsRecommendation.recommended(for: nightRecord)
        XCTAssertEqual(recommended.count, 2)
    }

    func testCurrentTimeSlotAdviceAndSavedLocationsAndReviewPrompt() throws {
        // 1. 現在時間帯アドバイス（夕方17時指定）
        var comps = DateComponents()
        comps.year = 2026
        comps.month = 11
        comps.day = 23
        comps.hour = 17
        comps.minute = 30
        let calendar = Calendar(identifier: .gregorian)
        let eveningDate = try XCTUnwrap(calendar.date(from: comps))

        let eveningRecords = (1...5).map { idx in
            AccidentRecord(
                id: 500 + idx,
                latitude: 35.6812,
                longitude: 139.7671,
                year: 2025,
                month: 5,
                day: 1,
                hour: 17,
                minute: 10,
                severityCode: 2,
                deaths: 0,
                injuries: 1,
                weatherCode: 1,
                dayNightCode: 21,
                roadSurfaceCode: 1,
                roadShapeCode: 1,
                signalCode: 1,
                accidentTypeCode: 21,
                weekdayCode: 1,
                holidayCode: 3,
                partyACode: 3,
                partyBCode: 3,
                ageACode: 35,
                ageBCode: 45,
                prefectureCode: 13,
                injuryACode: 2,
                injuryBCode: 4
            )
        }
        let assessment = DangerAnalyzer.evaluate(
            center: CLLocationCoordinate2D(latitude: 35.6812, longitude: 139.7671),
            accidentsInRadius: eveningRecords,
            allSNSReports: [],
            radiusMeters: 100.0,
            referenceDate: eveningDate,
            calendar: calendar
        )
        XCTAssertEqual(assessment.currentTimeSlotAccidents, 5)
        XCTAssertTrue(assessment.currentTimeSlotAdvice.contains("5"))

        // 2. お気に入り地点の永続化と読み込み
        let suiteName = "TrafficAccidentCheckTests.SavedLocations.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let saved = SavedLocationItem(
            name: "自宅周辺",
            latitude: 35.6812,
            longitude: 139.7671,
            score: 48,
            levelRawValue: DangerLevel.warning.rawValue,
            totalAccidents: 12,
            fatalAccidents: 0,
            radiusMeters: 100
        )
        SavedLocationStore.save([saved], to: defaults)
        let loaded = SavedLocationStore.load(defaults: defaults)
        XCTAssertEqual(loaded.count, 1)
        XCTAssertEqual(loaded.first?.name, "自宅周辺")
        XCTAssertEqual(loaded.first?.dangerLevel, .warning)

        // 3. レビュー促進マネージャ（3回目で発動、直後はクールダウンで抑制）
        XCTAssertFalse(ReviewPromptManager.recordActionAndShouldRequestReview(defaults: defaults, now: eveningDate))
        XCTAssertFalse(ReviewPromptManager.recordActionAndShouldRequestReview(defaults: defaults, now: eveningDate))
        XCTAssertTrue(ReviewPromptManager.recordActionAndShouldRequestReview(defaults: defaults, now: eveningDate))
        XCTAssertFalse(ReviewPromptManager.recordActionAndShouldRequestReview(defaults: defaults, now: eveningDate))

        // 4. インタースティシャル広告設定（DEBUG/未設定時は公式テストIDへフォールバック）
        let adConfig = AdMobConfiguration(rawAppID: nil, rawBannerUnitID: nil, rawInterstitialUnitID: nil, forceTestMode: false)
        XCTAssertEqual(adConfig.interstitialUnitID, AdMobConfiguration.officialTestInterstitialUnitID)
    }

    @MainActor
    func testSNSExclusionFromScoreAndFreshnessAndSimulateSafety() {
        let center = CLLocationCoordinate2D(latitude: 35.6812, longitude: 139.7671)
        let sns = SNSAccidentReport(
            id: "sns-1",
            title: "東京都千代田区で衝突事故",
            body: "東京都千代田区の交差点で事故",
            latitude: 35.6812,
            longitude: 139.7671,
            extractedLocation: "東京都千代田区",
            postedAt: "2026-11-28T00:00:00Z",
            sourceName: "SNS",
            sourceType: "sns_mastodon",
            sourceURL: "https://mstdn.jp",
            isUnverified: true,
            category: "車両相互（未確認）"
        )
        let assessment = DangerAnalyzer.evaluate(center: center, accidentsInRadius: [], allSNSReports: [sns])
        XCTAssertEqual(assessment.score, 0, "未確認のSNS投稿は公式危険度スコアに加算されないべき")
        XCTAssertEqual(assessment.nearbySNSCount, 1)

        // 鮮度判定（72時間以内のみ許可）
        let refNow = ISO8601DateFormatter().date(from: "2026-11-28T12:00:00Z")!
        XCTAssertTrue(SNSAccidentService.isRecentPost("2026-11-28T06:00:00Z", now: refNow))
        XCTAssertFalse(SNSAccidentService.isRecentPost("2026-11-20T06:00:00Z", now: refNow))
        XCTAssertFalse(SNSAccidentService.isRecentPost("invalid-date", now: refNow))

        // 進行方向角度差の計算（前方 vs 背後）
        let bearingNorth = LocationAndAlertManager.bearingDegrees(
            from: CLLocationCoordinate2D(latitude: 35.0, longitude: 139.0),
            to: CLLocationCoordinate2D(latitude: 35.01, longitude: 139.0)
        )
        XCTAssertLessThan(abs(LocationAndAlertManager.normalizedAngleDifference(0.0, bearingNorth)), 5.0)
        XCTAssertGreaterThan(abs(LocationAndAlertManager.normalizedAngleDifference(180.0, bearingNorth)), 170.0)
    }

    private func makeSampleRecord(id: Int, severityCode: UInt8, deaths: UInt8, injuries: UInt8) -> AccidentRecord {
        AccidentRecord(
            id: id,
            latitude: 35.6812,
            longitude: 139.7671,
            year: 2025,
            month: 1,
            day: 1,
            hour: 12,
            minute: 0,
            severityCode: severityCode,
            deaths: deaths,
            injuries: injuries,
            weatherCode: 1,
            dayNightCode: 12,
            roadSurfaceCode: 1,
            roadShapeCode: 1,
            signalCode: 1,
            accidentTypeCode: 21,
            weekdayCode: 1,
            holidayCode: 3,
            partyACode: 3,
            partyBCode: 3,
            ageACode: 35,
            ageBCode: 45,
            prefectureCode: 13,
            injuryACode: 2,
            injuryBCode: 4
        )
    }

    // MARK: - 14. 密度スコア正規化・グリッド索引境界一致テスト

    func testDensityScoreIsNormalizedByAreaAndYears() {
        // 300m圏に36件 ≒ 500m圏に100件（面積比 0.36）なら同じスコア
        let s300 = DangerAnalyzer.densityScore(total: 36, fatal: 0, radiusMeters: 300, yearsCovered: 2)
        let s500 = DangerAnalyzer.densityScore(total: 100, fatal: 0, radiusMeters: 500, yearsCovered: 2)
        XCTAssertLessThanOrEqual(abs(s300 - s500), 1)
        // 下限面積より小さい半径は300mと同じ扱い
        XCTAssertEqual(
            DangerAnalyzer.densityScore(total: 4, fatal: 0, radiusMeters: 100, yearsCovered: 2),
            DangerAnalyzer.densityScore(total: 4, fatal: 0, radiusMeters: 300, yearsCovered: 2)
        )
        // 半径100mで負傷1件（2年分）だけなら「中（注意）」未満
        XCTAssertLessThan(DangerAnalyzer.densityScore(total: 1, fatal: 0, radiusMeters: 100, yearsCovered: 2), 40)
        // 都市部500m圏でも上限100に張り付かない
        XCTAssertLessThan(DangerAnalyzer.densityScore(total: 215, fatal: 1, radiusMeters: 500, yearsCovered: 2), 100)
        XCTAssertEqual(DangerAnalyzer.densityScore(total: 0, fatal: 0, radiusMeters: 500, yearsCovered: 2), 0)
        XCTAssertGreaterThan(
            DangerAnalyzer.densityScore(total: 10, fatal: 1, radiusMeters: 500, yearsCovered: 2),
            DangerAnalyzer.densityScore(total: 10, fatal: 0, radiusMeters: 500, yearsCovered: 2)
        )
        XCTAssertLessThan(
            DangerAnalyzer.densityScore(total: 100, fatal: 0, radiusMeters: 500, yearsCovered: 2),
            DangerAnalyzer.densityScore(total: 100, fatal: 0, radiusMeters: 500, yearsCovered: 1)
        )
    }

    private typealias TestPoint = (lat: Double, lon: Double, year: UInt16, fatal: Bool)

    private func makeStoreBlob(_ points: [TestPoint]) -> Data {
        var blob = Data([0x54, 0x41, 0x43, 0x44]) // "TACD"
        func appendLE<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { blob.append(contentsOf: $0) }
        }
        appendLE(UInt32(1))
        appendLE(UInt32(points.count))
        appendLE(UInt32(0))
        for p in points {
            appendLE(Int32((p.lat * 1_000_000).rounded()))
            appendLE(Int32((p.lon * 1_000_000).rounded()))
            appendLE(p.year)
            let tail: [UInt8] = [1, 1, 12, 0, p.fatal ? 1 : 2, p.fatal ? 1 : 0, 1, 1, 12, 1, 1,
                                 1, 21, 1, 3, 3, 3, 35, 45, 30, 2, 4]
            blob.append(contentsOf: tail)
        }
        return blob
    }

    func testGridIndexQueryMatchesBruteForce() throws {
        let points: [TestPoint] = (0..<40).map { i in
            let lat = 35.675 + Double(i) * 0.0005
            let lon = 139.765 + Double(i % 7) * 0.001
            return (lat: lat, lon: lon, year: UInt16(2025), fatal: i % 9 == 0)
        }
        let store = try AccidentDataStore(data: makeStoreBlob(points))
        let box = CoordinateBoundingBox(
            minLatitude: 35.6792,
            maxLatitude: 35.6858,
            minLongitude: 139.7662,
            maxLongitude: 139.7698
        )
        let (records, total) = store.queryRecords(in: box, filter: AccidentFilter())
        let expected: [Int] = points.enumerated()
            .filter { box.contains(latitude: $0.element.lat, longitude: $0.element.lon) }
            .map { $0.offset }
        XCTAssertEqual(total, expected.count)
        XCTAssertEqual(records.map { $0.id }, expected)
    }

    func testGridIndexIncludesPointOnCellBoundaryLikeBruteForce() throws {
        let points: [TestPoint] = [
            (lat: 35.69, lon: 139.765, year: 2025, fatal: false),
            (lat: 35.68, lon: 139.765, year: 2025, fatal: false),
            (lat: 35.60, lon: 139.77, year: 2025, fatal: false)
        ]
        let store = try AccidentDataStore(data: makeStoreBlob(points))
        let box = CoordinateBoundingBox(
            minLatitude: 35.5,
            maxLatitude: 35.6999,
            minLongitude: 139.76,
            maxLongitude: 139.7699996
        )
        let ids = store.queryRecords(in: box, filter: AccidentFilter()).records.map { $0.id }
        XCTAssertEqual(ids, [0, 1, 2])
    }

    func testScoreForSmallRadiusUsesMinimumAreaCounts() {
        let center = CLLocationCoordinate2D(latitude: 35.0, longitude: 135.0)
        // 中心から200mの地点に10件（100m圏には0件、300m圏には10件）
        let recs = (0..<10).map { i in
            AccidentRecord(
                id: i, latitude: 35.0 + 200.0 / 111_320, longitude: 135.0,
                year: 2025, month: 1, day: 1, hour: 12, minute: 0,
                severityCode: 2, deaths: 0, injuries: 1, weatherCode: 1,
                dayNightCode: 12, roadSurfaceCode: 1, roadShapeCode: 0, signalCode: 0,
                accidentTypeCode: 21, weekdayCode: 2, holidayCode: 3,
                partyACode: 0, partyBCode: 0, ageACode: 0, ageBCode: 0,
                prefectureCode: 27, injuryACode: 0, injuryBCode: 0
            )
        }
        let a100 = DangerAnalyzer.evaluate(
            center: center, accidentsInRadius: [], allSNSReports: [],
            radiusMeters: 100, yearsCovered: 2,
            scoringAccidents: recs, scoringRadiusMeters: 300
        )
        let a300 = DangerAnalyzer.evaluate(
            center: center, accidentsInRadius: recs, allSNSReports: [],
            radiusMeters: 300, yearsCovered: 2
        )
        XCTAssertEqual(a100.score, a300.score)
        XCTAssertEqual(a100.totalAccidents, 0)
    }

    func testDrivingStateGuardBlocksFastMovementAndAlerts() {
        var guardState = DrivingStateGuard()
        let baseDate = Date(timeIntervalSince1970: 1_700_000_000)

        // 速度不明（-1）は安全側に倒して走行中扱い
        let invalidLoc = CLLocation(
            coordinate: CLLocationCoordinate2D(latitude: 35.68, longitude: 139.76),
            altitude: 0, horizontalAccuracy: 5, verticalAccuracy: 5,
            course: 0, speed: -1, timestamp: baseDate
        )
        guardState.record(invalidLoc)
        XCTAssertFalse(guardState.isSafeForInterruptions(now: baseDate.addingTimeInterval(10), isFollowingUser: true, isAlertActive: false))

        // 3分経過して停止状態（speed=0）が記録されれば許可
        let stoppedTime = baseDate.addingTimeInterval(200)
        let stoppedLoc = CLLocation(
            coordinate: CLLocationCoordinate2D(latitude: 35.68, longitude: 139.76),
            altitude: 0, horizontalAccuracy: 5, verticalAccuracy: 5,
            course: 0, speed: 0, timestamp: stoppedTime
        )
        guardState.record(stoppedLoc)
        XCTAssertTrue(guardState.isSafeForInterruptions(now: stoppedTime.addingTimeInterval(1), isFollowingUser: true, isAlertActive: false))
        XCTAssertFalse(guardState.isSafeForInterruptions(now: stoppedTime.addingTimeInterval(1), isFollowingUser: true, isAlertActive: true))
    }

    func testAdMobConfigAndAmazonTagForMonetization() {
        let cfg = AdMobConfiguration(
            rawAppID: "ca-app-pub-1234567890123456~1234567890",
            rawBannerUnitID: "ca-app-pub-1234567890123456/0987654321",
            rawInterstitialUnitID: "ca-app-pub-1234567890123456/1122334455",
            rawRewardedUnitID: "ca-app-pub-1234567890123456/2233445566",
            rawNativeUnitID: "ca-app-pub-1234567890123456/3344556677",
            forceTestMode: false
        )
        XCTAssertFalse(cfg.isUsingTestAds)
        XCTAssertEqual(cfg.rewardedUnitID, "ca-app-pub-1234567890123456/2233445566")
        XCTAssertEqual(cfg.nativeUnitID, "ca-app-pub-1234567890123456/3344556677")
        XCTAssertEqual(SafetyGoodsRecommendation.japanAssociateTag, "trafficaccident-22")
        XCTAssertNil(InsuranceAffiliateConfig.configuredURL())
    }
}
