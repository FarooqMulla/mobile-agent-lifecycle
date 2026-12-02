import Foundation

// MARK: - 1. Background Quota Governor & Push Coalescing Rate Limiter

public enum MobileStandbyBucket: String, Sendable, Codable, Equatable {
    case active
    case workingSet = "working_set"
    case frequent
    case rare
}

public struct BackgroundQuotaBudget: Sendable, Equatable {
    public let remainingBackgroundSeconds: Int
    public let maxPushUpdatesPerHour: Int
    public let recommendedCheckpointIntervalSteps: Int
}

public struct OSBackgroundQuotaGovernor: Sendable {
    public init() {}

    public func evaluateQuota(
        bucket: MobileStandbyBucket,
        isCharging: Bool
    ) -> BackgroundQuotaBudget {
        if isCharging {
            return BackgroundQuotaBudget(
                remainingBackgroundSeconds: 600,
                maxPushUpdatesPerHour: 120,
                recommendedCheckpointIntervalSteps: 3
            )
        }
        switch bucket {
        case .active:
            return BackgroundQuotaBudget(
                remainingBackgroundSeconds: 180,
                maxPushUpdatesPerHour: 60,
                recommendedCheckpointIntervalSteps: 2
            )
        case .workingSet:
            return BackgroundQuotaBudget(
                remainingBackgroundSeconds: 90,
                maxPushUpdatesPerHour: 30,
                recommendedCheckpointIntervalSteps: 1
            )
        case .frequent:
            return BackgroundQuotaBudget(
                remainingBackgroundSeconds: 45,
                maxPushUpdatesPerHour: 15,
                recommendedCheckpointIntervalSteps: 1
            )
        case .rare:
            return BackgroundQuotaBudget(
                remainingBackgroundSeconds: 15,
                maxPushUpdatesPerHour: 5,
                recommendedCheckpointIntervalSteps: 1
            )
        }
    }
}

public actor PushCoalescingRateLimiter {
    private let minIntervalSeconds: Int
    private var lastDeliveredTimestampSeconds: Int?
    public private(set) var coalescedBuffer: LiveActivityProjection?
    public private(set) var deliveredSnapshots: [LiveActivityProjection] = []

    public init(minIntervalSeconds: Int = 5) {
        self.minIntervalSeconds = minIntervalSeconds
    }

    public func submit(
        projection: LiveActivityProjection,
        timestampSeconds: Int,
        forceTerminalFlush: Bool = false
    ) -> Bool {
        if forceTerminalFlush || projection.progressFraction >= 1.0 || projection.isPausedByOS {
            deliveredSnapshots.append(projection)
            lastDeliveredTimestampSeconds = timestampSeconds
            coalescedBuffer = nil
            return true
        }
        if let last = lastDeliveredTimestampSeconds, (timestampSeconds - last) < minIntervalSeconds {
            coalescedBuffer = projection
            return false
        }
        deliveredSnapshots.append(projection)
        lastDeliveredTimestampSeconds = timestampSeconds
        coalescedBuffer = nil
        return true
    }
}

// MARK: - 2. On-Screen & Lock-Screen Live Activity Banner Renderer

public struct LiveBackgroundScreenBannerRenderer: Sendable {
    public init() {}

    public static func renderBanner(_ projection: LiveActivityProjection) -> String {
        let pct = Int((projection.progressFraction * 100.0).rounded())
        let filled = Int((projection.progressFraction * 16.0).rounded())
        let bar = String(repeating: "█", count: filled) + String(repeating: "░", count: max(0, 16 - filled))
        let stateLabel = projection.isPausedByOS ? "PAUSED BY OS" : "BACKGROUND LIVE"
        return "[\(stateLabel)] \(projection.title) | [\(bar)] \(pct)% (\(projection.completedSteps)/\(projection.totalSteps)) — \(projection.subtitle)"
    }
}
