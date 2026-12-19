import Foundation
import WidgetKit

/// ホーム画面ウィジェット向けに最新の危険度診断スナップショットを永続化するストア。
/// App Group が有効な環境では共有コンテナへ書き込み、ウィジェット側のタイムライン更新を促します。
struct WidgetSafetySnapshot: Codable, Equatable, Sendable {
    let locationLabel: String
    let score: Int
    let levelRawValue: String
    let totalAccidents: Int
    let fatalAccidents: Int
    let radiusMeters: Double
    let updatedAt: Date
}

enum WidgetSnapshotStore {
    static let appGroupIdentifier = "group.com.example.TrafficAccidentCheck"
    static let snapshotKey = "TrafficAccidentCheck.WidgetSnapshot.v1"

    static func save(_ assessment: AreaDangerAssessment, isCurrentLocation: Bool) {
        let snapshot = WidgetSafetySnapshot(
            locationLabel: isCurrentLocation ? L10n.tr("現在地周辺") : L10n.tr("選択エリア周辺"),
            score: assessment.score,
            levelRawValue: assessment.level.rawValue,
            totalAccidents: assessment.totalAccidents,
            fatalAccidents: assessment.fatalAccidents,
            radiusMeters: assessment.radiusMeters,
            updatedAt: Date()
        )
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        let defaults = UserDefaults(suiteName: appGroupIdentifier) ?? .standard
        defaults.set(data, forKey: snapshotKey)
        WidgetCenter.shared.reloadAllTimelines()
    }
}
