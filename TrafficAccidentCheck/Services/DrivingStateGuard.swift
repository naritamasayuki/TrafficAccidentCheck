import CoreLocation
import Foundation

/// 走行中の安全を確保するため、直近の移動履歴から「広告やレビュー依頼を出してよい停止状態か」を判定するガード。
/// 迷う場合は安全側（出さない側）に倒す。
struct DrivingStateGuard: Sendable {
    private(set) var lastFastMovementAt: Date?
    private(set) var lastFixAt: Date?
    private(set) var lastSpeedIsValid = false

    static let fastSpeedThreshold: CLLocationSpeed = 2.5
    static let recentMovementWindow: TimeInterval = 180
    static let staleFixInterval: TimeInterval = 120

    mutating func record(_ location: CLLocation) {
        lastFixAt = location.timestamp
        lastSpeedIsValid = location.speed >= 0 && location.speedAccuracy >= 0
        if !lastSpeedIsValid || location.speed >= Self.fastSpeedThreshold {
            // 速度不明（トンネル内・測位直後）も「動いていた」とみなして安全側に倒す
            lastFastMovementAt = location.timestamp
        }
    }

    func isSafeForInterruptions(now: Date = Date(), isFollowingUser: Bool, isAlertActive: Bool) -> Bool {
        if isAlertActive { return false }
        if let fast = lastFastMovementAt, now.timeIntervalSince(fast) < Self.recentMovementWindow {
            return false
        }
        if isFollowingUser {
            guard let fix = lastFixAt, now.timeIntervalSince(fix) < Self.staleFixInterval else {
                return true
            }
            return lastSpeedIsValid
        }
        return true
    }
}
