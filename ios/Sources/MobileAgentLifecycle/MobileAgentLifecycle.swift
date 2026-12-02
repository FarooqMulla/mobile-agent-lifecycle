import Foundation

// MARK: - Mobile OS Lifecycle States & Primitives

public enum AgentLifecyclePhase: String, Sendable, Codable, Equatable {
    case idle
    case foregroundRunning = "foreground_running"
    case backgroundGracePeriod = "background_grace_period"
    case suspendedCheckpointed = "suspended_checkpointed"
    case resumedViaPushOrBGTask = "resumed_via_push_or_bgtask"
    case completed
}

public enum IOSBackgroundPrimitive: String, Sendable, Codable, Equatable {
    case uiBackgroundTask = "UIApplication.beginBackgroundTask"
    case bgProcessingTask = "BGProcessingTask"
    case bgContinuedProcessingTask = "BGContinuedProcessingTask"
    case silentPushWake = "APNs.content-available:1"
    case liveActivityPush = "APNs.liveactivity"
}

public struct LiveActivityProjection: Sendable, Codable, Equatable {
    public let runId: String
    public let title: String
    public let subtitle: String
    public let completedSteps: Int
    public let totalSteps: Int
    public let isPausedByOS: Bool
    public let requiresUserAction: Bool

    public var progressFraction: Double {
        guard totalSteps > 0 else { return 0.0 }
        return min(1.0, max(0.0, Double(completedSteps) / Double(totalSteps)))
    }

    public init(
        runId: String,
        title: String,
        subtitle: String,
        completedSteps: Int,
        totalSteps: Int,
        isPausedByOS: Bool = false,
        requiresUserAction: Bool = false
    ) {
        self.runId = runId
        self.title = title
        self.subtitle = subtitle
        self.completedSteps = completedSteps
        self.totalSteps = totalSteps
        self.isPausedByOS = isPausedByOS
        self.requiresUserAction = requiresUserAction
    }
}

public struct FrozenAgentCursor: Sendable, Codable, Equatable {
    public let runId: String
    public let goal: String
    public let nextStepIndex: Int
    public let totalSteps: Int
    public let partialOutputs: [String]
    public let continuationIdentifier: String

    public init(
        runId: String,
        goal: String,
        nextStepIndex: Int,
        totalSteps: Int,
        partialOutputs: [String],
        continuationIdentifier: String
    ) {
        self.runId = runId
        self.goal = goal
        self.nextStepIndex = nextStepIndex
        self.totalSteps = totalSteps
        self.partialOutputs = partialOutputs
        self.continuationIdentifier = continuationIdentifier
    }
}

public struct WakePushPayload: Sendable, Codable, Equatable {
    public let runId: String
    public let stepOutput: String?
    public let isTerminal: Bool

    public init(runId: String, stepOutput: String? = nil, isTerminal: Bool = false) {
        self.runId = runId
        self.stepOutput = stepOutput
        self.isTerminal = isTerminal
    }
}

// MARK: - Lifecycle Coordinator (BGTask + LiveActivity + APNs Wake)

public actor AgentLifecycleCoordinator {
    public private(set) var phase: AgentLifecyclePhase = .idle
    public private(set) var activePrimitives: Set<IOSBackgroundPrimitive> = []
    public private(set) var currentLiveActivity: LiveActivityProjection?
    public private(set) var frozenCursor: FrozenAgentCursor?
    public private(set) var scheduledBGTaskIdentifiers: [String] = []

    private var runId: String = ""
    private var goal: String = ""
    private var completedSteps: Int = 0
    private var totalSteps: Int = 0
    private var outputs: [String] = []

    public init() {}

    public func startForegroundRun(
        runId: String,
        goal: String,
        totalSteps: Int
    ) -> LiveActivityProjection {
        self.runId = runId
        self.goal = goal
        self.completedSteps = 0
        self.totalSteps = totalSteps
        self.outputs = []
        self.frozenCursor = nil
        self.phase = .foregroundRunning

        let projection = LiveActivityProjection(
            runId: runId,
            title: goal,
            subtitle: "Starting step 1 of \(totalSteps)",
            completedSteps: 0,
            totalSteps: totalSteps
        )
        self.currentLiveActivity = projection
        return projection
    }

    public func recordStepCompletion(stepOutput: String) -> LiveActivityProjection? {
        guard phase == .foregroundRunning ||
              phase == .backgroundGracePeriod ||
              phase == .resumedViaPushOrBGTask else {
            return currentLiveActivity
        }
        outputs.append(stepOutput)
        completedSteps += 1

        if completedSteps >= totalSteps {
            phase = .completed
            activePrimitives.removeAll()
        }

        let subtitle = completedSteps >= totalSteps
            ? "Completed all \(totalSteps) steps"
            : "Completed step \(completedSteps) of \(totalSteps)"

        let projection = LiveActivityProjection(
            runId: runId,
            title: goal,
            subtitle: subtitle,
            completedSteps: completedSteps,
            totalSteps: totalSteps,
            isPausedByOS: false
        )
        currentLiveActivity = projection
        return projection
    }

    public func appDidEnterBackground(supportsContinuedProcessing: Bool = true) -> Set<IOSBackgroundPrimitive> {
        guard phase == .foregroundRunning else { return activePrimitives }
        phase = .backgroundGracePeriod
        activePrimitives.insert(.uiBackgroundTask)
        if supportsContinuedProcessing {
            activePrimitives.insert(.bgContinuedProcessingTask)
        }
        currentLiveActivity = LiveActivityProjection(
            runId: runId,
            title: goal,
            subtitle: "Continuing in background (\(completedSteps)/\(totalSteps))",
            completedSteps: completedSteps,
            totalSteps: totalSteps,
            isPausedByOS: false
        )
        return activePrimitives
    }

    public func handleOSBackgroundExpiration(
        bgTaskIdentifier: String = "com.mobileagents.continuation"
    ) -> FrozenAgentCursor {
        phase = .suspendedCheckpointed
        activePrimitives.remove(.uiBackgroundTask)
        activePrimitives.remove(.bgContinuedProcessingTask)
        activePrimitives.insert(.bgProcessingTask)
        scheduledBGTaskIdentifiers.append(bgTaskIdentifier)

        let cursor = FrozenAgentCursor(
            runId: runId,
            goal: goal,
            nextStepIndex: completedSteps,
            totalSteps: totalSteps,
            partialOutputs: outputs,
            continuationIdentifier: bgTaskIdentifier
        )
        frozenCursor = cursor

        currentLiveActivity = LiveActivityProjection(
            runId: runId,
            title: goal,
            subtitle: "Paused by iOS at step \(completedSteps)/\(totalSteps) — awaiting background wake",
            completedSteps: completedSteps,
            totalSteps: totalSteps,
            isPausedByOS: true
        )
        return cursor
    }

    public func handleSilentPushOrBGTaskWake(payload: WakePushPayload) -> LiveActivityProjection? {
        guard payload.runId == runId else { return currentLiveActivity }
        phase = .resumedViaPushOrBGTask
        activePrimitives.insert(.silentPushWake)
        activePrimitives.insert(.liveActivityPush)
        frozenCursor = nil

        if let output = payload.stepOutput {
            _ = recordStepCompletion(stepOutput: output)
        }
        if payload.isTerminal && phase != .completed {
            completedSteps = totalSteps
            phase = .completed
            currentLiveActivity = LiveActivityProjection(
                runId: runId,
                title: goal,
                subtitle: "Completed via cloud push handoff",
                completedSteps: totalSteps,
                totalSteps: totalSteps,
                isPausedByOS: false
            )
        }
        return currentLiveActivity
    }
}
