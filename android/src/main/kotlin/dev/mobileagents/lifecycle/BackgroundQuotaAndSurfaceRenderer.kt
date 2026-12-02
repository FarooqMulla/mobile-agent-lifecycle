package dev.mobileagents.lifecycle

import kotlin.math.roundToInt

enum class MobileStandbyBucket(val wireName: String) {
    ACTIVE("active"),
    WORKING_SET("working_set"),
    FREQUENT("frequent"),
    RARE("rare")
}

data class BackgroundQuotaBudget(
    val remainingBackgroundSeconds: Int,
    val maxPushUpdatesPerHour: Int,
    val recommendedCheckpointIntervalSteps: Int
)

class OSBackgroundQuotaGovernor {
    fun evaluateQuota(bucket: MobileStandbyBucket, isCharging: Boolean): BackgroundQuotaBudget {
        if (isCharging) {
            return BackgroundQuotaBudget(600, 120, 3)
        }
        return when (bucket) {
            MobileStandbyBucket.ACTIVE -> BackgroundQuotaBudget(180, 60, 2)
            MobileStandbyBucket.WORKING_SET -> BackgroundQuotaBudget(90, 30, 1)
            MobileStandbyBucket.FREQUENT -> BackgroundQuotaBudget(45, 15, 1)
            MobileStandbyBucket.RARE -> BackgroundQuotaBudget(15, 5, 1)
        }
    }
}

class PushCoalescingRateLimiter(private val minIntervalSeconds: Int = 5) {
    private var lastDeliveredTimestampSeconds: Int? = null
    var coalescedBuffer: LiveUpdateProjection? = null
        private set
    val deliveredSnapshots = mutableListOf<LiveUpdateProjection>()

    @Synchronized
    fun submit(
        projection: LiveUpdateProjection,
        timestampSeconds: Int,
        forceTerminalFlush: Boolean = false
    ): Boolean {
        if (forceTerminalFlush || projection.progressFraction >= 1.0 || projection.isPausedByOS) {
            deliveredSnapshots.add(projection)
            lastDeliveredTimestampSeconds = timestampSeconds
            coalescedBuffer = null
            return true
        }
        val last = lastDeliveredTimestampSeconds
        if (last != null && (timestampSeconds - last) < minIntervalSeconds) {
            coalescedBuffer = projection
            return false
        }
        deliveredSnapshots.add(projection)
        lastDeliveredTimestampSeconds = timestampSeconds
        coalescedBuffer = null
        return true
    }
}

object LiveBackgroundScreenBannerRenderer {
    fun renderBanner(projection: LiveUpdateProjection): String {
        val pct = (projection.progressFraction * 100.0).roundToInt()
        val filled = (projection.progressFraction * 16.0).roundToInt()
        val bar = "█".repeat(filled) + "░".repeat((16 - filled).coerceAtLeast(0))
        val stateLabel = if (projection.isPausedByOS) "PAUSED BY OS" else "BACKGROUND LIVE"
        return "[$stateLabel] ${projection.title} | [$bar] $pct% (${projection.completedSteps}/${projection.totalSteps}) — ${projection.subtitle}"
    }
}
