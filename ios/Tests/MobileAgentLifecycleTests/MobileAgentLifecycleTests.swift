import Testing
@testable import MobileAgentLifecycle

@Suite("MobileAgentLifecycle Tests")
struct MobileAgentLifecycleTests {

    @Test("Transitions cleanly from foreground to background grace period, freezes on OS expiration, and resumes via silent push")
    func fullMobileLifecycleTransitionFlow() async {
        let coordinator = AgentLifecycleCoordinator()

        let initial = await coordinator.startForegroundRun(
            runId: "run-42",
            goal: "Prepare quarterly deck summary",
            totalSteps: 3
        )
        #expect(initial.progressFraction == 0.0)
        #expect(await coordinator.phase == .foregroundRunning)

        // Complete step 1 in foreground
        let afterStep1 = await coordinator.recordStepCompletion(stepOutput: "Fetched slides")
        #expect(afterStep1?.completedSteps == 1)

        // User backgrounds the app
        let primitives = await coordinator.appDidEnterBackground(supportsContinuedProcessing: true)
        #expect(await coordinator.phase == .backgroundGracePeriod)
        #expect(primitives.contains(.uiBackgroundTask))
        #expect(primitives.contains(.bgContinuedProcessingTask))

        // iOS fires expiration handler (~30s limit reached)
        let cursor = await coordinator.handleOSBackgroundExpiration(
            bgTaskIdentifier: "com.mobileagents.deck.resume"
        )
        #expect(await coordinator.phase == .suspendedCheckpointed)
        #expect(cursor.nextStepIndex == 1)
        #expect(cursor.partialOutputs == ["Fetched slides"])
        #expect(await coordinator.currentLiveActivity?.isPausedByOS == true)

        // APNs silent push wakes app with step 2 output
        let afterWake = await coordinator.handleSilentPushOrBGTaskWake(
            payload: WakePushPayload(runId: "run-42", stepOutput: "Summarized speaker notes")
        )
        #expect(await coordinator.phase == .resumedViaPushOrBGTask)
        #expect(afterWake?.completedSteps == 2)
        #expect(afterWake?.isPausedByOS == false)

        // Complete final step 3
        let finalProjection = await coordinator.recordStepCompletion(stepOutput: "Exported executive brief")
        #expect(await coordinator.phase == .completed)
        #expect(finalProjection?.progressFraction == 1.0)
    }

    @Test("Governs background standby quotas, coalesces rapid push updates, and renders live background screen banners")
    func governsQuotasCoalescesPushesAndRendersBanners() async {
        let governor = OSBackgroundQuotaGovernor()
        let rareQuota = governor.evaluateQuota(bucket: .rare, isCharging: false)
        let chargingQuota = governor.evaluateQuota(bucket: .rare, isCharging: true)
        #expect(rareQuota.remainingBackgroundSeconds == 15)
        #expect(chargingQuota.remainingBackgroundSeconds == 600)

        let limiter = PushCoalescingRateLimiter(minIntervalSeconds: 5)
        let p1 = LiveActivityProjection(runId: "r1", title: "Sync", subtitle: "Step 1", completedSteps: 1, totalSteps: 4)
        let p2 = LiveActivityProjection(runId: "r1", title: "Sync", subtitle: "Step 2", completedSteps: 2, totalSteps: 4)
        let p4 = LiveActivityProjection(runId: "r1", title: "Sync", subtitle: "Step 4", completedSteps: 4, totalSteps: 4)

        let sent1 = await limiter.submit(projection: p1, timestampSeconds: 10)
        let sent2 = await limiter.submit(projection: p2, timestampSeconds: 12) // Coalesced (<5s)
        let sent4 = await limiter.submit(projection: p4, timestampSeconds: 13) // Terminal 100% flushes immediately
        #expect(sent1 == true)
        #expect(sent2 == false)
        #expect(sent4 == true)
        #expect(await limiter.deliveredSnapshots.count == 2)

        let banner = LiveBackgroundScreenBannerRenderer.renderBanner(p2)
        #expect(banner.contains("[BACKGROUND LIVE]"))
        #expect(banner.contains("50% (2/4)"))
    }
}
