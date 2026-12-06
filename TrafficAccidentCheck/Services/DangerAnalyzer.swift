import CoreLocation
import Foundation

/// 周辺エリアの危険度ランク定義。
enum DangerLevel: String, Sendable {
    case safe = "低（記録少）"
    case caution = "中（注意）"
    case warning = "高（警戒）"
    case critical = "極めて高い（厳重警戒）"

    var localizedName: String { L10n.tr(rawValue) }

    var symbolName: String {
        switch self {
        case .safe: return "checkmark.shield.fill"
        case .caution: return "exclamationmark.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .critical: return "flame.fill"
        }
    }
}

/// 現在時刻に応じた時間帯区分（リアルタイム危険アドバイス用）。
enum CurrentTimeSlot: String, CaseIterable, Sendable {
    case morning = "朝（6〜9時）"
    case daytime = "日中（10〜15時）"
    case evening = "夕方（16〜19時）"
    case night = "夜間（20〜5時）"

    var localizedName: String { L10n.tr(rawValue) }

    static func from(hour: Int) -> CurrentTimeSlot {
        switch hour {
        case 6...9: return .morning
        case 10...15: return .daytime
        case 16...19: return .evening
        default: return .night
        }
    }

    func matches(hour: Int) -> Bool {
        Self.from(hour: hour) == self
    }
}

/// 指定座標（現在地またはマップ中心）周辺の危険度診断結果。
struct AreaDangerAssessment: Equatable, Sendable {
    /// 評価対象の半径（メートル）
    let radiusMeters: Double
    /// 危険度スコア（0〜100）
    let score: Int
    /// 危険度ランク
    let level: DangerLevel
    /// 半径内の公式事故件数
    let totalAccidents: Int
    /// 半径内の死亡事故件数
    let fatalAccidents: Int
    /// 夜間事故の割合（0.0〜1.0）
    let nightAccidentRatio: Double
    /// 半径内のSNS未確認速報件数
    let nearbySNSCount: Int
    /// 最も多い事故類型名
    let dominantAccidentType: String
    /// ドライバー・歩行者向けの注意アドバイス
    let safetyAdvice: String
    /// 現在の時間帯ラベル（例：「夕方（16〜19時）」）
    let currentTimeSlotLabel: String
    /// 現在の時間帯に発生した半径内の事故件数
    let currentTimeSlotAccidents: Int
    /// 現在の時間帯に特化した危険アドバイス
    let currentTimeSlotAdvice: String
}

/// 事故多発地点（ブラックスポット / 接近通知対象地点）。
struct AccidentHotspot: Identifiable, Equatable, Sendable {
    let id: String
    let coordinate: CLLocationCoordinate2D
    let accidentCount: Int
    let fatalCount: Int
    let dominantType: String

    static func == (lhs: AccidentHotspot, rhs: AccidentHotspot) -> Bool {
        lhs.id == rhs.id &&
            lhs.accidentCount == rhs.accidentCount &&
            lhs.fatalCount == rhs.fatalCount &&
            lhs.dominantType == rhs.dominantType &&
            lhs.coordinate.latitude == rhs.coordinate.latitude &&
            lhs.coordinate.longitude == rhs.coordinate.longitude
    }

    /// 特に事故が集中している「要注意ポイント」と判定する直近1年間の件数しきい値。
    static let highAlertThreshold = 10

    /// 死亡事故を含む、または直近1年間で10件以上の事故が発生している要注意ポイントかどうか。
    var isHighAlertHotspot: Bool {
        fatalCount > 0 || accidentCount >= Self.highAlertThreshold
    }

    var alertTitle: String {
        if fatalCount > 0 {
            return L10n.tr("⚠️ 死亡事故発生エリアに接近中")
        }
        if accidentCount >= Self.highAlertThreshold {
            return L10n.tr("⚠️ 要注意ポイントに接近中")
        }
        return L10n.tr("⚠️ 事故多発地点に接近中")
    }

    var alertBody: String {
        L10n.format(
            "直近1年・周辺150m以内で%d件の人身事故（うち死亡%d件・最多: %@）が発生しています。速度を落として周囲を確認してください。",
            accidentCount,
            fatalCount,
            dominantType
        )
    }
}

/// 事故統計およびSNS速報から周辺の危険度と事故多発ホットスポットを算出するアナライザー。
enum DangerAnalyzer {
    /// この密度（件/km²/年）で100点になる
    static let saturationDensityPerKm2PerYear = 400.0
    /// 小さい半径で1件の偶然が過大評価されないよう、面積の下限を半径300m相当にする
    static let minimumEffectiveRadiusMeters = 300.0

    /// 事故密度スコア（0〜100）。死亡事故は1件を計11件分として数える。
    static func densityScore(total: Int, fatal: Int, radiusMeters: Double, yearsCovered: Int) -> Int {
        guard total > 0, radiusMeters > 0 else { return 0 }
        let effectiveRadius = max(radiusMeters, minimumEffectiveRadiusMeters)
        let areaKm2 = Double.pi * effectiveRadius * effectiveRadius / 1_000_000
        let weighted = Double(total + fatal * 10)
        let density = weighted / areaKm2 / Double(max(1, yearsCovered))
        let normalized = log1p(density) / log1p(saturationDensityPerKm2PerYear)
        return min(100, max(0, Int((normalized * 100).rounded())))
    }

    /// 指定座標から半径 `radiusMeters` 以内の事故とSNS速報を集計し、危険度診断結果を返す。
    static func evaluate(
        center: CLLocationCoordinate2D,
        accidentsInRadius: [AccidentRecord],
        allSNSReports: [SNSAccidentReport],
        radiusMeters: Double = 100.0,
        yearsCovered: Int = 1,
        referenceDate: Date = Date(),
        calendar: Calendar = .current
    ) -> AreaDangerAssessment {
        let total = accidentsInRadius.count
        let fatalCount = accidentsInRadius.filter(\.isFatal).count
        let nightCount = accidentsInRadius.filter(\.isNighttime).count
        let nightRatio = total > 0 ? Double(nightCount) / Double(total) : 0.0

        let centerLocation = CLLocation(latitude: center.latitude, longitude: center.longitude)
        let nearbySNS = allSNSReports.filter { report in
            let loc = CLLocation(latitude: report.latitude, longitude: report.longitude)
            return loc.distance(from: centerLocation) <= radiusMeters * 2.0
        }.count

        let score = densityScore(total: total, fatal: fatalCount, radiusMeters: radiusMeters, yearsCovered: yearsCovered)

        let level: DangerLevel
        switch score {
        case 0..<15: level = .safe
        case 15..<40: level = .caution
        case 40..<70: level = .warning
        default: level = .critical
        }

        // 最多事故類型を 집계
        var typeHistogram: [UInt8: Int] = [:]
        for record in accidentsInRadius {
            typeHistogram[record.accidentTypeCode, default: 0] += 1
        }
        let topCode = typeHistogram.max(by: { $0.value < $1.value })?.key
        let dominantType = topCode.map { AccidentCodebook.accidentTypeName(for: $0) } ?? L10n.tr("データなし")

        let advice: String
        if fatalCount > 0 {
            advice = L10n.format(
                "半径%dm以内で死亡事故が%d件発生しています。交差点進入時や横断歩道手前での一時停止・減速を徹底してください。",
                Int(radiusMeters),
                fatalCount
            )
        } else if total >= 20 {
            advice = L10n.format(
                "事故が非常に集中しているエリアです（%@が多発）。車間距離を十分にとり、右左折時の巻き込みに注意してください。",
                dominantType
            )
        } else if nightRatio >= 0.45 && total >= 5 {
            advice = L10n.format(
                "夜間・薄暮時の事故割合が%d%%と高い地点です。早めのライト点灯と歩行者の見落としに注意してください。",
                Int((nightRatio * 100).rounded())
            )
        } else if total > 0 {
            advice = L10n.format(
                "過去に%d件の人身事故が記録されています。見通しの悪い交差点や自転車の飛び出しに注意しましょう。",
                total
            )
        } else {
            advice = L10n.format(
                "半径%dm以内の公式事故記録は僅少ですが、引き続き安全運転を心がけてください。",
                Int(radiusMeters)
            )
        }

        // 現在の時間帯に特化した事故件数・最多類型を集計
        let currentHour = calendar.component(.hour, from: referenceDate)
        let timeSlot = CurrentTimeSlot.from(hour: currentHour)
        let sameSlotRecords = accidentsInRadius.filter { timeSlot.matches(hour: Int($0.hour)) }
        let slotCount = sameSlotRecords.count
        var slotTypeHistogram: [UInt8: Int] = [:]
        for record in sameSlotRecords {
            slotTypeHistogram[record.accidentTypeCode, default: 0] += 1
        }
        let slotDominantType = slotTypeHistogram.max(by: { $0.value < $1.value })
            .map { AccidentCodebook.accidentTypeName(for: $0.key) } ?? dominantType

        let timeSlotAdvice: String
        if slotCount >= 5 {
            timeSlotAdvice = L10n.format(
                "現在の時間帯（%@）は周辺で%d件の事故が集中しています（最多: %@）。特に慎重な運転・横断を心がけてください。",
                timeSlot.localizedName,
                slotCount,
                slotDominantType
            )
        } else if slotCount > 0 {
            timeSlotAdvice = L10n.format(
                "現在の時間帯（%@）に周辺で%d件の事故記録があります（最多: %@）。周囲の確認を徹底しましょう。",
                timeSlot.localizedName,
                slotCount,
                slotDominantType
            )
        } else {
            timeSlotAdvice = L10n.format(
                "現在の時間帯（%@）の周辺事故記録は0件ですが、見通しの悪い場所では引き続きご注意ください。",
                timeSlot.localizedName
            )
        }

        return AreaDangerAssessment(
            radiusMeters: radiusMeters,
            score: score,
            level: level,
            totalAccidents: total,
            fatalAccidents: fatalCount,
            nightAccidentRatio: nightRatio,
            nearbySNSCount: nearbySNS,
            dominantAccidentType: dominantType,
            safetyAdvice: advice,
            currentTimeSlotLabel: timeSlot.localizedName,
            currentTimeSlotAccidents: slotCount,
            currentTimeSlotAdvice: timeSlotAdvice
        )
    }

    /// 表示領域内の事故レコード群から、直近1年（最新年）で約150mメッシュ単位に5件以上集中しているホットスポット（多発地点）を抽出する。
    static func detectHotspots(
        from records: [AccidentRecord],
        minimumCount: Int = 5,
        maxHotspots: Int = 15,
        targetYear: UInt16? = nil
    ) -> [AccidentHotspot] {
        guard !records.isEmpty else { return [] }
        guard let latestYear = targetYear ?? records.map(\.year).max() else { return [] }

        // 約0.00135度 ≒ 150m グリッドでバケット化（直近1年分のみ対象）
        let gridStep = 0.00135
        struct GridKey: Hashable {
            let latBucket: Int
            let lonBucket: Int
        }

        var buckets: [GridKey: [AccidentRecord]] = [:]
        var seenIDs = Set<Int>()
        for rec in records {
            guard rec.year == latestYear else { continue }
            guard seenIDs.insert(rec.id).inserted else { continue }
            let key = GridKey(
                latBucket: Int((rec.latitude / gridStep).rounded()),
                lonBucket: Int((rec.longitude / gridStep).rounded())
            )
            buckets[key, default: []].append(rec)
        }

        var hotspots: [AccidentHotspot] = []
        for (key, group) in buckets {
            // 直近1年で minimumCount 件（デフォルト5件）以上発生したセルのみを事故多発地点とする
            guard group.count >= minimumCount else { continue }
            let fatalCount = group.filter(\.isFatal).count

            let avgLat = group.map(\.latitude).reduce(0, +) / Double(group.count)
            let avgLon = group.map(\.longitude).reduce(0, +) / Double(group.count)

            var typeHist: [UInt8: Int] = [:]
            for r in group { typeHist[r.accidentTypeCode, default: 0] += 1 }
            let topType = typeHist.max(by: { $0.value < $1.value })
                .map { AccidentCodebook.accidentTypeName(for: $0.key) } ?? "人身事故"

            hotspots.append(
                AccidentHotspot(
                    id: "hotspot-\(key.latBucket)-\(key.lonBucket)",
                    coordinate: CLLocationCoordinate2D(latitude: avgLat, longitude: avgLon),
                    accidentCount: group.count,
                    fatalCount: fatalCount,
                    dominantType: topType
                )
            )
        }

        return hotspots
            .sorted { ($0.fatalCount * 10 + $0.accidentCount) > ($1.fatalCount * 10 + $1.accidentCount) }
            .prefix(maxHotspots)
            .map { $0 }
    }
}
