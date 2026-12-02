package dev.mobileagents.lifecycle

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class MobileAgentLifecycleTest {

    @Test
    fun fullMobileLifecycleTransitionFlow() {
        val coordinator = AgentLifecycleCoordinator()

        val initial = coordinator.startForegroundRun(
            runId = "run-42",
            goal = "Prepare quarterly deck summary",
            totalSteps = 3
        )
        assertEquals(0.0, initial.progressFraction)
        assertEquals(AgentLifecyclePhase.FOREGROUND_RUNNING, coordinator.phase)

        // Complete step 1 in foreground
        val afterStep1 = coordinator.recordStepCompletion("Fetched slides")
        assertEquals(1, afterStep1?.completedSteps)

        // User backgrounds the app
        val primitives = coordinator.appDidEnterBackground(promoteToExpeditedWork = true)
        assertEquals(AgentLifecyclePhase.BACKGROUND_GRACE_PERIOD, coordinator.phase)
        assertTrue(primitives.contains(AndroidBackgroundPrimitive.FOREGROUND_SERVICE_SHORT))
        assertTrue(primitives.contains(AndroidBackgroundPrimitive.EXPEDITED_COROUTINE_WORKER))

        // Android Service.onTimeout / Worker.onStopped fires
        val cursor = coordinator.handleOSBackgroundExpiration("dev.mobileagents.deck.resume")
        assertEquals(AgentLifecyclePhase.SUSPENDED_CHECKPOINTED, coordinator.phase)
        assertEquals(1, cursor.nextStepIndex)
        assertEquals(listOf("Fetched slides"), cursor.partialOutputs)
        assertTrue(coordinator.currentLiveUpdate?.isPausedByOS == true)

        // FCM high-priority push or WorkManager wakes app with step 2 output
        val afterWake = coordinator.handleFCMOrWorkerWake(
            WakePushPayload(runId = "run-42", stepOutput = "Summarized speaker notes")
        )
        assertEquals(AgentLifecyclePhase.RESUMED_VIA_PUSH_OR_WORKER, coordinator.phase)
        assertEquals(2, afterWake?.completedSteps)
        assertFalse(afterWake?.isPausedByOS ?: true)

        // Complete final step 3
        val finalProjection = coordinator.recordStepCompletion("Exported executive brief")
        assertEquals(AgentLifecyclePhase.COMPLETED, coordinator.phase)
        assertEquals(1.0, finalProjection?.progressFraction)
    }

    @Test
    fun governsQuotasCoalescesPushesAndRendersBanners() {
        val governor = OSBackgroundQuotaGovernor()
        val rareQuota = governor.evaluateQuota(MobileStandbyBucket.RARE, isCharging = false)
        val chargingQuota = governor.evaluateQuota(MobileStandbyBucket.RARE, isCharging = true)
        assertEquals(15, rareQuota.remainingBackgroundSeconds)
        assertEquals(600, chargingQuota.remainingBackgroundSeconds)

        val limiter = PushCoalescingRateLimiter(minIntervalSeconds = 5)
        val p1 = LiveUpdateProjection("r1", "Sync", "Step 1", 1, 4)
        val p2 = LiveUpdateProjection("r1", "Sync", "Step 2", 2, 4)
        val p4 = LiveUpdateProjection("r1", "Sync", "Step 4", 4, 4)

        assertTrue(limiter.submit(p1, timestampSeconds = 10))
        assertFalse(limiter.submit(p2, timestampSeconds = 12))
        assertTrue(limiter.submit(p4, timestampSeconds = 13))
        assertEquals(2, limiter.deliveredSnapshots.size)

        val banner = LiveBackgroundScreenBannerRenderer.renderBanner(p2)
        assertTrue(banner.contains("[BACKGROUND LIVE]"))
        assertTrue(banner.contains("50% (2/4)"))
    }
}
