# Mobile Agent Lifecycle Primitives (`mobile-agent-lifecycle`)

[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE) ![Swift 6](https://img.shields.io/badge/Swift-6-orange.svg) ![Kotlin 2.0](https://img.shields.io/badge/Kotlin-2.0-purple.svg) ![Platforms](https://img.shields.io/badge/platforms-iOS%20%7C%20Android-lightgrey.svg)

> **OS-Native Background Survival & Live Progress Lifecycle SDK for iOS (Swift 6) & Android (Kotlin):**  
> Maps multi-step AI agent loops onto **iOS (`UIApplication.beginBackgroundTask`, `BGContinuedProcessingTask`, `BGProcessingTask`, `ActivityKit` Live Activities, APNs Silent Push)** and **Android (`ForegroundService`, `WorkManager` Expedited Workers, Android 16 `LiveUpdates`, FCM High-Priority Push)** with standby-bucket quota governance and push coalescing.

> **Status: reference implementation (v0.1.0).** The core logic is plain Swift (Foundation) and plain Kotlin (JVM) with unit tests. Platform integrations such as BGTaskScheduler, ActivityKit Live Activities, APNs, ForegroundService, WorkManager, FCM and Android 16 LiveUpdates are modeled as types and simulated in the tests; your app connects them to the real system APIs.
>
> **Free and open source:** released under the [MIT License](LICENSE), so you can use it in personal and commercial apps.

---

## Why Mobile OS Lifecycle Management Is Critical for AI Agents

Desktop and server agents assume an immortal process. On iOS and Android, the moment a user switches apps to check a message or locks their phone, the OS starts a strict countdown (~30 seconds on iOS `beginBackgroundTask`; ~3 minutes on Android `shortService` ForegroundService). Without explicit lifecycle choreography, in-flight agent tool calls are abruptly killed (`0x8badf00d` / background termination).

`mobile-agent-lifecycle` coordinates all five lifecycle phases across both platforms:

1. **`foreground_running`:** Starts an `ActivityKit` Live Activity (iOS Dynamic Island / Lock Screen) or Android 16 `Notification.ProgressStyle` Live Update (`LiveActivityProjection` / `LiveUpdateProjection`).
2. **`background_grace_period`:** On `sceneDidEnterBackground` / `onStop`, acquires `UIApplication.beginBackgroundTask` + `BGContinuedProcessingTask` (iOS) or promotes to an expedited `CoroutineWorker` / `ForegroundService` (Android).
3. **`suspended_checkpointed`:** When the OS signals imminent background expiration (`BGTask.expirationHandler` / `Service.onTimeout`), freezes a deterministic `FrozenAgentCursor` (`nextStepIndex`, `partialOutputs`, continuation task ID) and updates the Lock Screen banner to `isPausedByOS = true`.
4. **`resumed_via_push_or_bgtask`:** Resumes execution seamlessly when woken by an APNs `content-available: 1` / `liveactivity` push, FCM high-priority data message, or scheduled `BGProcessingTask` / `WorkManager` job.
5. **`completed`:** Finalizes the Lock Screen Live Activity / Live Update at `100%` progress and releases all background primitives.

---

## How & Why This Is Useful for Mobile (iOS & Android)

| Mobile Constraint / Challenge | What Happens Without Lifecycle Primitives | How `mobile-agent-lifecycle` Solves It on iOS & Android |
| :--- | :--- | :--- |
| **User Switches Apps Mid-Run** (`sceneDidEnterBackground` / `onStop`) | OS suspends the app thread within seconds or terminates the process (`0x8badf00d` watchdog), corrupting in-flight agent state. | Immediately transitions to `backgroundGracePeriod`, acquiring `beginBackgroundTask` + `BGContinuedProcessingTask` (iOS) or `ForegroundService` + Expedited `WorkManager` (Android). |
| **Strict OS Background Timeouts** (~30s on iOS, ~3m on Android `shortService`) | Agent loop is killed mid-step when the background timer expires. | `handleOSBackgroundExpiration()` atomically freezes a `FrozenAgentCursor` (`nextStepIndex`, `partialOutputs`, continuation task ID) and updates the Lock Screen banner to `PAUSED`. |
| **App Standby Buckets & Battery Quotas** | Scheduling heavy background steps when the app is in `RARE` / `RESTRICTED` bucket gets throttled by the OS. | `OSBackgroundQuotaGovernor` inspects the standby bucket (`active`, `working_set`, `frequent`, `rare`, `restricted`) and charging state to cap background step slices safely. |
| **APNs / FCM Push Rate-Limiting** | Emitting a Lock Screen Live Activity / Live Update push on every token or sub-second step causes APNs/FCM to throttle the app. | `PushCoalescingRateLimiter` coalesces rapid intermediate progress updates while letting `100%` terminal completions flush immediately. |

### Real-World Mobile Use Cases
- **Multi-Minute Document / Deck Generator:** User asks the agent to research and assemble a 5-slide brief, then locks their phone or switches to Slack. The agent continues in the background, shows live progress on the Lock Screen, checkpoints cleanly if the OS reclaims time, and finishes via silent push wake.
- **Overnight Sync & Digest Agent:** Uses `OSBackgroundQuotaGovernor` to run full 600-second batches when plugged into a charger (`isCharging = true`) and minimal 15-second slices on battery.

---

## 1. End-to-End Flow Diagram

```mermaid
%%{init: {'flowchart': {'curve': 'basis', 'nodeSpacing': 38, 'rankSpacing': 46}, 'theme': 'base', 'themeVariables': {'fontFamily': 'system-ui, -apple-system, sans-serif', 'lineColor': '#64748b'}}}%%
flowchart TD
    classDef entry fill:#0f172a,stroke:#38bdf8,stroke-width:2.5px,color:#f8fafc,rx:20,ry:20;
    classDef process fill:#1e293b,stroke:#818cf8,stroke-width:2px,color:#f8fafc,rx:14,ry:14;
    classDef bg fill:#2e1065,stroke:#c084fc,stroke-width:2px,color:#f3e8ff,rx:14,ry:14;
    classDef guard fill:#1e1b4b,stroke:#f59e0b,stroke-width:2px,color:#fef3c7,rx:14,ry:14;
    classDef success fill:#064e3b,stroke:#10b981,stroke-width:2.5px,color:#ecfdf5,rx:20,ry:20;

    Start(["📱 User Starts Multi-Step Agent Run"]):::entry ==> FG("🟢 Phase 1: foregroundRunning<br/>Start iOS Live Activity / Android 16 LiveUpdate"):::process
    FG ==> StepDone{"Step Completed?"}:::guard

    StepDone ==>|"Yes (In Foreground)"| Coalesce("⏱️ PushCoalescingRateLimiter<br/>Coalesce Intermediate Updates (&lt;5s)<br/>Flush 100% Terminal Immediately"):::process
    Coalesce ==> Banner("📲 LiveBackgroundScreenBannerRenderer<br/>Render Lock Screen / Notification Progress Bar"):::process

    FG ==>|"User Switches App / Locks Phone"| Quota("🔋 OSBackgroundQuotaGovernor<br/>Evaluate Standby Bucket & Charging State"):::guard
    Quota ==> BG("🌙 Phase 2: backgroundGracePeriod<br/>iOS: beginBackgroundTask + BGContinuedProcessingTask<br/>Android: ForegroundService + Expedited Worker"):::bg

    BG ==> Expire{"⏰ OS Signals Expiration?<br/>(expirationHandler / onTimeout)"}:::guard
    Expire ==>|"No (Finishes in Grace Window)"| Complete(["✅ Phase 5: completed (100% Banner Flushed)"]):::success
    Expire -.->|"Yes (30s Timer Expiring)"| Freeze("❄️ Phase 3: suspendedCheckpointed<br/>Freeze FrozenAgentCursor (nextStepIndex + outputs)<br/>Schedule BGProcessingTask / WorkManager Continuation"):::guard

    Freeze ==> Wake("📡 Phase 4: resumedViaPushOrBGTask<br/>Woken by APNs Silent Push / FCM High-Priority / BGTask"):::bg
    Wake ==> ResumeStep("🔄 Restore FrozenAgentCursor & Advance Step"):::process
    ResumeStep -.->|"More Steps Remaining"| Wake
    ResumeStep ==>|"All Steps Done"| Complete
```

---

## 2. Chronological Sequence Diagram

```mermaid
sequenceDiagram
    autonumber
    actor User as Mobile User
    participant OS as iOS / Android OS Lifecycle
    participant Coord as AgentLifecycleCoordinator
    participant Gov as QuotaGovernor + PushLimiter
    participant Surface as Dynamic Island / Lock Screen / LiveUpdate

    User->>Coord: startForegroundRun(runId="run-42", goal="Prepare Q4 brief", totalSteps=3)
    Coord->>Surface: Start Live Activity / LiveUpdate [Step 0/3 • 0%]
    Coord->>Coord: recordStepCompletion("Fetched revenue metrics") -> Step 1/3 (33%)

    User->>OS: Swipes Home / Locks Phone
    OS->>Coord: appDidEnterBackground()
    Coord->>Gov: evaluateQuota(bucket=.workingSet, isCharging=false)
    Gov-->>Coord: Allowed 120s Background Window
    Coord->>OS: Acquire beginBackgroundTask (iOS) / ForegroundService (Android)
    Coord->>Surface: Update Banner: "[BACKGROUND LIVE] Prepare Q4 brief [33%]"

    OS->>Coord: handleOSBackgroundExpiration() (30s Grace Window Expiring!)
    Coord->>Coord: Freeze FrozenAgentCursor(nextStepIndex=2, outputs=["Fetched revenue metrics"])
    Coord->>OS: Register BGProcessingTask / WorkManager ("com.mobileagents.resume")
    Coord->>Surface: Update Banner: "[PAUSED BY OS] Checkpoint saved at Step 1/3"

    OS->>Coord: APNs Silent Push / FCM High-Priority Wake (stepOutput="Drafted slides")
    Coord->>Gov: submit(projection=2/3) via PushCoalescingRateLimiter
    Coord->>Surface: Update Banner: "[BACKGROUND LIVE] Prepare Q4 brief [66%]"
    Coord->>Coord: recordStepCompletion("Exported PDF") -> Step 3/3 (100%)
    Coord->>Surface: Flush Terminal 100% Banner & Release OS Primitives
```

---

## 3. Video Walkthrough & Visualization Explanation

![Mobile Agent Lifecycle Animated Walkthrough](assets/walkthrough.gif)

> 🎬 **Full HD Video Format:** [▶️ Watch / Download `assets/walkthrough.mp4` (1280×720 H.264 Video)](assets/walkthrough.mp4)

### Stage-by-Stage Video Walkthrough
1. **Stage 1 — Foreground Live Start (`foregroundRunning`):** Starts the multi-step run in foreground and binds a real-time iOS `ActivityKit` Live Activity / Android 16 `LiveUpdate` projection at `33%`.
2. **Stage 2 — Background Grace Window (`backgroundGracePeriod` + `OSBackgroundQuotaGovernor`):** When the user switches apps or locks the phone, acquires `beginBackgroundTask` + `BGContinuedProcessingTask` (iOS) or `ForegroundService` + Expedited `WorkManager` (Android) and evaluates the app's standby bucket quota.
3. **Stage 3 — OS Expiration Freeze (`suspendedCheckpointed`):** When the OS signals imminent background expiration, atomically serializes `FrozenAgentCursor(nextStepIndex: 2)` and switches the Lock Screen banner to `[PAUSED BY OS]`.
4. **Stage 4 — Silent Push / BGTask Wake (`resumedViaPushOrBGTask` + `PushCoalescingRateLimiter`):** Woken by APNs silent push or FCM high-priority data message, resumes directly at Step 2 while coalescing rapid intermediate push updates.
5. **Stage 5 — Terminal 100% Banner (`completed`):** Completes the final step, immediately flushes the `100%` Lock Screen banner, and releases all background task assertions.

---

## Repository Structure

```text
mobile-agent-lifecycle/
├── README.md
├── Package.swift                                    # Swift Package Manager manifest (sources live in ios/)
├── .gitignore
├── validate.sh                                         # Runs both iOS & Android test suites
├── ios/
│   ├── Package.swift                                   # Swift 6.0 Package (iOS 17+ / macOS 14+)
│   ├── Sources/MobileAgentLifecycle/
│   │   ├── MobileAgentLifecycle.swift                  # 5-phase OS Lifecycle Coordinator & FrozenAgentCursor
│   │   └── BackgroundQuotaAndSurfaceRenderer.swift     # OS Standby Quota Governor, Push Coalescer, Live Banner Renderer
│   └── Tests/MobileAgentLifecycleTests/
│       └── MobileAgentLifecycleTests.swift             # Swift Testing (@Test) suite
└── android/
    ├── settings.gradle.kts
    ├── build.gradle.kts                                # Kotlin 2.0.21 + JUnit 5
    ├── gradlew
    ├── src/main/kotlin/dev/mobileagents/lifecycle/
    │   ├── MobileAgentLifecycle.kt                     # 5-phase OS Lifecycle Coordinator & FrozenAgentCursor
    │   └── BackgroundQuotaAndSurfaceRenderer.kt        # OS Standby Quota Governor, Push Coalescer, Live Banner Renderer
    └── src/test/kotlin/dev/mobileagents/lifecycle/
        └── MobileAgentLifecycleTest.kt                 # Kotlin unit test suite
```

---

## Installation

### iOS (Swift Package Manager)

In Xcode, choose **File > Add Package Dependencies** and enter `https://github.com/FarooqMulla/mobile-agent-lifecycle.git`, or add it to `Package.swift`:

```swift
dependencies: [
    .package(url: "https://github.com/FarooqMulla/mobile-agent-lifecycle.git", branch: "main")
],
targets: [
    .target(name: "YourApp", dependencies: [
        .product(name: "MobileAgentLifecycle", package: "mobile-agent-lifecycle")
    ])
]
```

### Android (Gradle)

The Kotlin module is a plain JVM library, so any Android or Kotlin project can use it. Until it is published to a Maven repository, clone this repo next to your project and include it as a composite build:

```kotlin
// settings.gradle.kts
includeBuild("../mobile-agent-lifecycle/android")

// app/build.gradle.kts
dependencies {
    implementation("dev.mobileagents:mobile-agent-lifecycle:0.1.0")
}
```

---

## Quick Start

### iOS (Swift)

```swift
import MobileAgentLifecycle

let coordinator = AgentLifecycleCoordinator()
_ = await coordinator.startForegroundRun(runId: "run-42", goal: "Prepare quarterly deck", totalSteps: 3)
_ = await coordinator.recordStepCompletion(stepOutput: "Fetched slides")

// User switches apps -> acquire iOS background primitives
_ = await coordinator.appDidEnterBackground(supportsContinuedProcessing: true)

// OS expiration handler fires -> freeze cursor & schedule BGProcessingTask
let frozen = await coordinator.handleOSBackgroundExpiration(bgTaskIdentifier: "com.mobileagents.deck.resume")

// APNs silent push wakes app with next step result
_ = await coordinator.handleSilentPushOrBGTaskWake(
    payload: WakePushPayload(runId: frozen.runId, stepOutput: "Summarized speaker notes")
)
```

### Android (Kotlin)

```kotlin
import dev.mobileagents.lifecycle.*

val coordinator = AgentLifecycleCoordinator()
coordinator.startForegroundRun(runId = "run-42", goal = "Prepare quarterly deck", totalSteps = 3)
coordinator.recordStepCompletion("Fetched slides")

// User leaves Activity -> acquire ForegroundService + Expedited WorkManager
coordinator.appDidEnterBackground(promoteToExpeditedWork = true)

// Service.onTimeout fires -> freeze cursor & enqueue continuation Worker
val frozen = coordinator.handleOSBackgroundExpiration("dev.mobileagents.deck.resume")

// FCM high-priority push wakes app
coordinator.handleFCMOrWorkerWake(
    WakePushPayload(runId = frozen.runId, stepOutput = "Summarized speaker notes")
)
```

---

## Validation

Run the unified validation script from the repository root:

```bash
./validate.sh
```

- **iOS:** `cd ios && xcrun swift test`
- **Android:** `cd android && ./gradlew test`

---

## License

This project is free and open source under the [MIT License](LICENSE). You may use, copy, modify, merge, publish, distribute, sublicense and sell copies of the software, including in commercial apps, as long as the copyright notice and license text are kept. The software is provided "as is", without warranty of any kind.

## Contributing

Issues and pull requests are welcome. Please run `./validate.sh` before opening a pull request so both the Swift and Kotlin test suites pass.
