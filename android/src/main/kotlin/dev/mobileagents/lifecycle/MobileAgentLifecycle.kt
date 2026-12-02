package dev.mobileagents.lifecycle

enum class AgentLifecyclePhase(val wireName: String) {
    IDLE("idle"),
    FOREGROUND_RUNNING("foreground_running"),
    BACKGROUND_GRACE_PERIOD("background_grace_period"),
    SUSPENDED_CHECKPOINTED("suspended_checkpointed"),
    RESUMED_VIA_PUSH_OR_WORKER("resumed_via_push_or_worker"),
    COMPLETED("completed")
}

enum class AndroidBackgroundPrimitive(val apiName: String) {
    FOREGROUND_SERVICE_SHORT("ForegroundService.shortService"),
    EXPEDITED_COROUTINE_WORKER("WorkManager.setExpedited"),
    DEFERRED_COROUTINE_WORKER("WorkManager.PeriodicOrOneTime"),
    FCM_HIGH_PRIORITY_PUSH("FirebaseMessaging.highPriorityData"),
    LIVE_UPDATE_NOTIFICATION("Notification.ProgressStyle.LiveUpdates")
}

data class LiveUpdateProjection(
    val runId: String,
    val title: String,
    val subtitle: String,
    val completedSteps: Int,
    val totalSteps: Int,
    val isPausedByOS: Boolean = false,
    val requiresUserAction: Boolean = false
) {
    val progressFraction: Double
        get() = if (totalSteps <= 0) 0.0 else (completedSteps.toDouble() / totalSteps.toDouble()).coerceIn(0.0, 1.0)
}

data class FrozenAgentCursor(
    val runId: String,
    val goal: String,
    val nextStepIndex: Int,
    val totalSteps: Int,
    val partialOutputs: List<String>,
    val workRequestUniqueName: String
)

data class WakePushPayload(
    val runId: String,
    val stepOutput: String? = null,
    val isTerminal: Boolean = false
)

class AgentLifecycleCoordinator {
    var phase: AgentLifecyclePhase = AgentLifecyclePhase.IDLE
        private set
    val activePrimitives = linkedSetOf<AndroidBackgroundPrimitive>()
    var currentLiveUpdate: LiveUpdateProjection? = null
        private set
    var frozenCursor: FrozenAgentCursor? = null
        private set
    val enqueuedWorkUniqueNames = mutableListOf<String>()

    private var runId: String = ""
    private var goal: String = ""
    private var completedSteps: Int = 0
    private var totalSteps: Int = 0
    private val outputs = mutableListOf<String>()

    @Synchronized
    fun startForegroundRun(
        runId: String,
        goal: String,
        totalSteps: Int
    ): LiveUpdateProjection {
        this.runId = runId
        this.goal = goal
        this.completedSteps = 0
        this.totalSteps = totalSteps
        this.outputs.clear()
        this.frozenCursor = null
        this.phase = AgentLifecyclePhase.FOREGROUND_RUNNING

        val projection = LiveUpdateProjection(
            runId = runId,
            title = goal,
            subtitle = "Starting step 1 of $totalSteps",
            completedSteps = 0,
            totalSteps = totalSteps
        )
        this.currentLiveUpdate = projection
        return projection
    }

    @Synchronized
    fun recordStepCompletion(stepOutput: String): LiveUpdateProjection? {
        if (phase != AgentLifecyclePhase.FOREGROUND_RUNNING &&
            phase != AgentLifecyclePhase.BACKGROUND_GRACE_PERIOD &&
            phase != AgentLifecyclePhase.RESUMED_VIA_PUSH_OR_WORKER
        ) {
            return currentLiveUpdate
        }
        outputs.add(stepOutput)
        completedSteps += 1

        if (completedSteps >= totalSteps) {
            phase = AgentLifecyclePhase.COMPLETED
            activePrimitives.clear()
        }

        val subtitle = if (completedSteps >= totalSteps) {
            "Completed all $totalSteps steps"
        } else {
            "Completed step $completedSteps of $totalSteps"
        }

        val projection = LiveUpdateProjection(
            runId = runId,
            title = goal,
            subtitle = subtitle,
            completedSteps = completedSteps,
            totalSteps = totalSteps,
            isPausedByOS = false
        )
        currentLiveUpdate = projection
        return projection
    }

    @Synchronized
    fun appDidEnterBackground(promoteToExpeditedWork: Boolean = true): Set<AndroidBackgroundPrimitive> {
        if (phase != AgentLifecyclePhase.FOREGROUND_RUNNING) return activePrimitives.toSet()
        phase = AgentLifecyclePhase.BACKGROUND_GRACE_PERIOD
        activePrimitives.add(AndroidBackgroundPrimitive.FOREGROUND_SERVICE_SHORT)
        activePrimitives.add(AndroidBackgroundPrimitive.LIVE_UPDATE_NOTIFICATION)
        if (promoteToExpeditedWork) {
            activePrimitives.add(AndroidBackgroundPrimitive.EXPEDITED_COROUTINE_WORKER)
        }
        currentLiveUpdate = LiveUpdateProjection(
            runId = runId,
            title = goal,
            subtitle = "Continuing in ForegroundService ($completedSteps/$totalSteps)",
            completedSteps = completedSteps,
            totalSteps = totalSteps,
            isPausedByOS = false
        )
        return activePrimitives.toSet()
    }

    @Synchronized
    fun handleOSBackgroundExpiration(
        workRequestUniqueName: String = "dev.mobileagents.continuation"
    ): FrozenAgentCursor {
        phase = AgentLifecyclePhase.SUSPENDED_CHECKPOINTED
        activePrimitives.remove(AndroidBackgroundPrimitive.FOREGROUND_SERVICE_SHORT)
        activePrimitives.remove(AndroidBackgroundPrimitive.EXPEDITED_COROUTINE_WORKER)
        activePrimitives.add(AndroidBackgroundPrimitive.DEFERRED_COROUTINE_WORKER)
        enqueuedWorkUniqueNames.add(workRequestUniqueName)

        val cursor = FrozenAgentCursor(
            runId = runId,
            goal = goal,
            nextStepIndex = completedSteps,
            totalSteps = totalSteps,
            partialOutputs = outputs.toList(),
            workRequestUniqueName = workRequestUniqueName
        )
        frozenCursor = cursor

        currentLiveUpdate = LiveUpdateProjection(
            runId = runId,
            title = goal,
            subtitle = "Paused by Android at step $completedSteps/$totalSteps — awaiting WorkManager/FCM wake",
            completedSteps = completedSteps,
            totalSteps = totalSteps,
            isPausedByOS = true
        )
        return cursor
    }

    @Synchronized
    fun handleFCMOrWorkerWake(payload: WakePushPayload): LiveUpdateProjection? {
        if (payload.runId != runId) return currentLiveUpdate
        phase = AgentLifecyclePhase.RESUMED_VIA_PUSH_OR_WORKER
        activePrimitives.add(AndroidBackgroundPrimitive.FCM_HIGH_PRIORITY_PUSH)
        activePrimitives.add(AndroidBackgroundPrimitive.LIVE_UPDATE_NOTIFICATION)
        frozenCursor = null

        payload.stepOutput?.let { recordStepCompletion(it) }
        if (payload.isTerminal && phase != AgentLifecyclePhase.COMPLETED) {
            completedSteps = totalSteps
            phase = AgentLifecyclePhase.COMPLETED
            currentLiveUpdate = LiveUpdateProjection(
                runId = runId,
                title = goal,
                subtitle = "Completed via FCM push handoff",
                completedSteps = totalSteps,
                totalSteps = totalSteps,
                isPausedByOS = false
            )
        }
        return currentLiveUpdate
    }
}
