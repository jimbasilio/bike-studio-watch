import Foundation
import HealthKit
import WatchKit

struct RideSummary: Identifiable {
    let id = UUID()
    let durationSeconds: TimeInterval
    let avgWatts: Int?
    let maxWatts: Int?
    let avgHeartRate: Int?
    /// `nil` when the bike never reported speed (shown as `—`, not `0.00`).
    let distanceMeters: Double?
    let activeCalories: Int
    /// Auto-estimated effort, or `nil` when neither HR nor watts were recorded.
    var estimatedEffort: Int? = nil
    /// Effort can be written to HealthKit (watchOS 11+ and a saved workout).
    var supportsEffort: Bool = false
    var endReason: RideEndReason = .manual
    /// Some mid-ride `builder.add` calls failed.
    var measurementsIncomplete: Bool = false
}

struct AutoEndBannerState: Equatable {
    enum Kind: Equatable {
        case inactivityNudge
        case bikeFinished(source: BikeFinishSource, isDiscardedOnBike: Bool)
    }

    let kind: Kind
    let deadline: Date
}

/// Visible state while a finished ride is being written to HealthKit.
enum RideFinishPhase: Equatable {
    case saving
    case failed(message: String)
}

enum EffortSaveState: Equatable {
    case idle
    case saving
    case failed
}

private enum RideSaveError: LocalizedError {
    case noWorkoutReturned
    case builderUnavailable

    var errorDescription: String? {
        switch self {
        case .noWorkoutReturned: return "Apple Health didn't return the saved workout."
        case .builderUnavailable: return "The workout recorder is no longer available."
        }
    }
}

@MainActor
final class WorkoutManager: NSObject, ObservableObject {
    static let shared = WorkoutManager(bleBridge: BikeBleBridge.shared)

    static let healthSettingsPath = "Settings → Health → Apps → Bike Studio Watch"

    @Published var isRunning: Bool = false
    @Published var isStarting: Bool = false
    @Published var isPaused: Bool = false
    @Published var isAutoPaused: Bool = false
    @Published var isEnding: Bool = false
    @Published var heartRateBpm: Int = 0
    @Published var isHeartRateFresh: Bool = false
    @Published var activeCalories: Double = 0
    @Published var distanceMeters: Double = 0
    /// The bike reported speed at least once this ride (otherwise distance shows `—`).
    @Published var hasDistanceData: Bool = false
    @Published var elapsedSeconds: TimeInterval = 0
    @Published var lastSummary: RideSummary? = nil
    @Published var errorMessage: String? = nil
    /// Visible mid-ride problem (session error / unexpected end).
    @Published var liveIssue: String? = nil
    /// Sustained mid-ride bike-link loss ("Bike disconnected · still recording").
    @Published var isBikeLinkLost: Bool = false
    @Published var finishPhase: RideFinishPhase? = nil
    @Published var effortSaveState: EffortSaveState = .idle
    @Published var autoEndBanner: AutoEndBannerState? = nil
    @Published var autoSettings: RideAutoSettings

    let bleBridge: BikeBleBridge

    private let healthStore = HKHealthStore()
    private let autoEngine: RideAutoStateEngine
    private var session: HKWorkoutSession?
    private var builder: HKLiveWorkoutBuilder?
    private var elapsedTimer: Timer?
    private var lastHeartRateAt: Date?
    private var lastSampleWriteAt: Date?
    private var pendingZeroSamples: [PendingTelemetryBatch] = []
    private var stopContinuation: CheckedContinuation<Void, Never>?
    private var wattsSum: Double = 0
    private var wattsCount: Int = 0
    private var maxWattsSeen: Double = 0
    private var hrSum: Int = 0
    private var hrCount: Int = 0
    private var maxHrSeen: Int = 0
    private var measurementWriteFailures: Int = 0
    private var linkMonitor = RideLinkMonitor()
    private var pendingFinish: PendingFinish?
    private var lastSavedWorkout: HKWorkout?
    private var lastEffortSample: HKQuantitySample?

    private struct PendingTelemetryBatch {
        let samples: [HKSample]
        let watts: Double?
        let deltaMeters: Double
    }

    /// Everything needed to retry saving after a failure, without recomputing from live state.
    private struct PendingFinish {
        let summary: RideSummary
        let endDate: Date
        var collectionEnded: Bool
    }

    init(bleBridge: BikeBleBridge) {
        let loaded = RideAutoSettings.load()
        self.bleBridge = bleBridge
        self.autoSettings = loaded
        self.autoEngine = RideAutoStateEngine(settings: loaded)
        super.init()

        bleBridge.onTelemetry = { [weak self] telemetry in
            Task { @MainActor in
                self?.handleIncomingTelemetry(telemetry)
            }
        }
        bleBridge.onMachineStatus = { [weak self] status in
            Task { @MainActor in
                self?.handleMachineStatus(status)
            }
        }
        bleBridge.onRideLifecycle = { [weak self] event, isInitial in
            Task { @MainActor in
                self?.handleRideLifecycle(event, isInitialRead: isInitial)
            }
        }
        bleBridge.onLinkDown = { [weak self] in
            Task { @MainActor in
                // Break the sample interval so distance isn't smeared across the gap.
                self?.lastSampleWriteAt = nil
            }
        }
    }

    func updateAutoSettings(_ newSettings: RideAutoSettings) {
        autoSettings = newSettings
        newSettings.save()
        autoEngine.updateSettings(newSettings, now: Date())
        syncAutoUiState()
    }

    // MARK: - HealthKit Authorization

    private var shareTypes: Set<HKSampleType> {
        var types: Set<HKSampleType> = [
            HKObjectType.workoutType(),
            HKQuantityType(.heartRate),
            HKQuantityType(.activeEnergyBurned),
            HKQuantityType(.cyclingPower),
            HKQuantityType(.cyclingCadence),
            HKQuantityType(.cyclingSpeed),
            HKQuantityType(.distanceCycling),
        ]
        if #available(watchOS 11.0, *) {
            types.insert(HKQuantityType(.workoutEffortScore))
        }
        return types
    }

    private var readTypes: Set<HKObjectType> {
        var types: Set<HKObjectType> = [
            HKQuantityType(.heartRate),
            HKQuantityType(.activeEnergyBurned),
            HKQuantityType(.cyclingPower),
            HKQuantityType(.cyclingCadence),
            HKQuantityType(.cyclingSpeed),
            HKQuantityType(.distanceCycling),
            // Age for Tanaka max-HR effort estimation.
            HKCharacteristicType(.dateOfBirth),
        ]
        if #available(watchOS 11.0, *) {
            types.insert(HKQuantityType(.workoutEffortScore))
        }
        return types
    }

    /// True only when HealthKit has never been asked (`.shouldRequest`), so returning riders start
    /// immediately and first-time riders see a one-line explanation before the system sheet.
    func healthAuthorizationNeedsPrompt() async -> Bool {
        guard HKHealthStore.isHealthDataAvailable() else { return false }
        do {
            return try await healthStore.statusForAuthorizationRequest(toShare: shareTypes, read: readTypes) == .shouldRequest
        } catch {
            return false
        }
    }

    func requestAuthorization() async -> Bool {
        guard HKHealthStore.isHealthDataAvailable() else {
            errorMessage = "Apple Health isn't available on this watch."
            return false
        }
        do {
            try await healthStore.requestAuthorization(toShare: shareTypes, read: readTypes)
            guard healthStore.authorizationStatus(for: HKObjectType.workoutType()) == .sharingAuthorized else {
                errorMessage = "Allow Workouts in \(Self.healthSettingsPath)"
                return false
            }
            return true
        } catch {
            errorMessage = "Health access failed. Check \(Self.healthSettingsPath)"
            return false
        }
    }

    // MARK: - Ride Lifecycle

    /// Starts a ride. Requires a connected bike; guarded against rapid double taps and simultaneous
    /// Action Button presses. Returns `true` only when the workout is actually running.
    @discardableResult
    func startRide() async -> Bool {
        guard !isRunning, !isEnding, !isStarting, finishPhase == nil else { return isRunning }
        guard bleBridge.isConnected else { return false }
        isStarting = true
        defer { isStarting = false }
        errorMessage = nil

        let authorized = await requestAuthorization()
        guard authorized else { return false }
        guard bleBridge.isConnected else {
            errorMessage = "Bike disconnected. Reconnect to start."
            return false
        }

        let config = HKWorkoutConfiguration()
        config.activityType = .cycling
        config.locationType = .indoor

        do {
            let newSession = try HKWorkoutSession(healthStore: healthStore, configuration: config)
            let newBuilder = newSession.associatedWorkoutBuilder()
            newBuilder.dataSource = HKLiveWorkoutDataSource(healthStore: healthStore, workoutConfiguration: config)
            newSession.delegate = self
            newBuilder.delegate = self

            session = newSession
            builder = newBuilder
            heartRateBpm = 0
            isHeartRateFresh = false
            lastHeartRateAt = nil
            activeCalories = 0
            distanceMeters = 0
            elapsedSeconds = 0
            lastSampleWriteAt = nil
            pendingZeroSamples.removeAll()
            wattsSum = 0
            wattsCount = 0
            maxWattsSeen = 0
            hrSum = 0
            hrCount = 0
            maxHrSeen = 0
            hasDistanceData = false
            measurementWriteFailures = 0
            linkMonitor.reset()
            isBikeLinkLost = false
            liveIssue = nil
            lastSummary = nil
            lastSavedWorkout = nil
            lastEffortSample = nil
            effortSaveState = .idle

            let start = Date()
            newSession.startActivity(with: start)
            try await newBuilder.beginCollection(at: start)

            isRunning = true
            isPaused = false
            isAutoPaused = false
            autoEndBanner = nil
            autoEngine.startWorkout(at: start, initialLifecycle: bleBridge.latestLifecycleEvent)
            bleBridge.isWorkoutActive = true
            WKInterfaceDevice.current().play(.start)
            bleBridge.startKeepalive()
            startElapsedTimer()
            return true
        } catch {
            session?.end()
            session = nil
            builder = nil
            errorMessage = "Couldn't start: \(error.localizedDescription)"
            return false
        }
    }

    /// Action Button / Start Workout intent. With no saved bike, opens bike selection instead of
    /// starting an unconnected ride; with a saved bike, waits briefly for it to connect.
    func startRideFromIntent() async -> Bool {
        if isRunning { return true }
        guard finishPhase == nil else { return false }
        guard bleBridge.hasSavedBike else {
            if !bleBridge.isPickingBike {
                bleBridge.beginBikeSwitch()
            }
            return false
        }
        if !bleBridge.isConnected {
            if bleBridge.connectionState.needsUserAction {
                bleBridge.retryScan()
            }
            let deadline = Date().addingTimeInterval(12)
            while !bleBridge.isConnected, Date() < deadline {
                let state = bleBridge.connectionState
                if state == .bluetoothOff || state == .unauthorized || state == .timedOut { break }
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
        }
        guard bleBridge.isConnected else { return false }
        return await startRide()
    }

    func pause() {
        guard isRunning, !isEnding, let session, !isPaused else { return }
        flushPendingZeroSamples()
        autoEngine.userDidPause()
        session.pause()
        setPaused(true)
        syncAutoUiState()
        WKInterfaceDevice.current().play(.click)
    }

    func resume() {
        guard isRunning, !isEnding, let session, isPaused else { return }
        autoEngine.userDidResume()
        session.resume()
        setPaused(false)
        syncAutoUiState()
        WKInterfaceDevice.current().play(.start)
    }

    func togglePause() {
        if isPaused {
            resume()
        } else {
            pause()
        }
    }

    /// Single place pause state changes, so HR sharing and sample intervals stay consistent.
    private func setPaused(_ paused: Bool) {
        guard isPaused != paused else { return }
        isPaused = paused
        lastSampleWriteAt = nil
        if paused {
            // Never transmit a stale BPM to the bike while paused.
            bleBridge.stopKeepalive()
        } else if isRunning, !isEnding {
            bleBridge.startKeepalive()
        }
    }

    func keepPausedFromBanner() {
        guard isRunning else { return }
        autoEngine.keepPaused()
        syncAutoUiState()
        WKInterfaceDevice.current().play(.click)
    }

    func cancelBikeFinishFromBanner() {
        guard isRunning else { return }
        let actions = autoEngine.cancelBikeFinish(now: Date())
        applyAutoActions(actions)
    }

    func saveNowFromBanner() async {
        guard isRunning else { return }
        let reason: RideEndReason
        switch autoEngine.state {
        case .bikeFinishCountdown:
            reason = .bikeFinished
        default:
            reason = .manual
        }
        await endRide(save: true, reason: reason)
    }

    func dismissLiveIssue() {
        liveIssue = nil
    }

    func endRide(save: Bool, reason: RideEndReason = .manual) async {
        guard isRunning, !isEnding, finishPhase == nil else { return }
        isEnding = true
        defer { isEnding = false }

        elapsedTimer?.invalidate()
        elapsedTimer = nil
        autoEngine.stopWorkout()
        pendingZeroSamples.removeAll()
        isAutoPaused = false
        autoEndBanner = nil
        bleBridge.isWorkoutActive = false
        bleBridge.stopKeepalive()
        linkMonitor.reset()
        isBikeLinkLost = false

        let finalDuration = builder?.elapsedTime ?? elapsedSeconds
        let finalAvgW = wattsCount > 0 ? Int((wattsSum / Double(wattsCount)).rounded()) : nil
        let finalMaxW = wattsCount > 0 ? Int(maxWattsSeen.rounded()) : nil
        let finalAvgHr = hrCount > 0 ? Int((Double(hrSum) / Double(hrCount)).rounded()) : nil
        let draft = RideSummary(
            durationSeconds: finalDuration,
            avgWatts: finalAvgW,
            maxWatts: finalMaxW,
            avgHeartRate: finalAvgHr,
            distanceMeters: hasDistanceData ? distanceMeters : nil,
            activeCalories: Int(activeCalories.rounded()),
            endReason: reason
        )

        let endDate = Date()
        if let session {
            await stopSessionAndWaitForStopped(session, at: endDate)
        }

        guard save else {
            discardActiveWorkout()
            WKInterfaceDevice.current().play(.stop)
            return
        }
        pendingFinish = PendingFinish(summary: draft, endDate: endDate, collectionEnded: false)
        await performFinish()
    }

    /// Ends collection and finishes the workout, keeping `session`/`builder` alive until HealthKit
    /// returns a saved workout. On failure the ride stays recoverable behind Try Again / Discard.
    private func performFinish() async {
        guard var pending = pendingFinish else { return }
        finishPhase = .saving
        do {
            guard let builder else { throw RideSaveError.builderUnavailable }
            if !pending.collectionEnded {
                try await builder.endCollection(at: pending.endDate)
                pending.collectionEnded = true
                pendingFinish = pending
            }
            guard let savedWorkout = try await builder.finishWorkout() else {
                throw RideSaveError.noWorkoutReturned
            }

            session?.end()
            session = nil
            self.builder = nil
            lastSavedWorkout = savedWorkout
            lastEffortSample = nil

            var summary = pending.summary
            summary.measurementsIncomplete = measurementWriteFailures > 0
            if #available(watchOS 11.0, *) {
                summary.supportsEffort = true
                summary.estimatedEffort = EffortEstimator.estimate(
                    durationSeconds: summary.durationSeconds,
                    avgHeartRate: summary.avgHeartRate,
                    maxHeartRate: maxHrSeen > 0 ? maxHrSeen : nil,
                    avgWatts: summary.avgWatts,
                    userMaxHeartRate: estimatedUserMaxHeartRate()
                )
            }
            lastSummary = summary
            pendingFinish = nil
            finishPhase = nil
            isRunning = false
            WKInterfaceDevice.current().play(summary.endReason.isAutomatic ? .success : .stop)
        } catch {
            finishPhase = .failed(message: error.localizedDescription)
            WKInterfaceDevice.current().play(.failure)
        }
    }

    func retrySave() async {
        guard case .failed = finishPhase, !isEnding else { return }
        isEnding = true
        defer { isEnding = false }
        await performFinish()
    }

    /// Explicit discard after a failed save (the alert names the consequence).
    func discardAfterFailedSave() {
        guard case .failed = finishPhase else { return }
        discardActiveWorkout()
        WKInterfaceDevice.current().play(.stop)
    }

    private func discardActiveWorkout() {
        builder?.discardWorkout()
        session?.end()
        session = nil
        builder = nil
        pendingFinish = nil
        finishPhase = nil
        isPaused = false
        isRunning = false
        bleBridge.resumeIfNeeded(restartIfTimedOut: true)
    }

    func deleteLastSavedWorkout() async {
        if let effort = lastEffortSample, let workout = lastSavedWorkout {
            if #available(watchOS 11.0, *) {
                _ = try? await healthStore.unrelateWorkoutEffortSample(effort, from: workout, activity: nil)
            }
            try? await healthStore.delete(effort)
        }
        if let workout = lastSavedWorkout {
            try? await healthStore.delete(workout)
        }
        dismissSummary()
        bleBridge.resumeIfNeeded(restartIfTimedOut: true)
        WKInterfaceDevice.current().play(.click)
    }

    func dismissSummary() {
        lastSummary = nil
        lastSavedWorkout = nil
        lastEffortSample = nil
        effortSaveState = .idle
    }

    /// Done on the Summary: writes the effort score once (if any), then dismisses.
    /// Returns `false` (and keeps the Summary) when the effort write failed.
    @discardableResult
    func completeSummary(effort: Int?) async -> Bool {
        guard lastSummary != nil, effortSaveState != .saving else { return false }
        if let effort {
            if #available(watchOS 11.0, *), let workout = lastSavedWorkout {
                effortSaveState = .saving
                let saved = await persistEffortScore(effort, for: workout)
                guard saved else {
                    effortSaveState = .failed
                    WKInterfaceDevice.current().play(.failure)
                    return false
                }
            }
        }
        dismissSummary()
        bleBridge.resumeIfNeeded(restartIfTimedOut: true)
        return true
    }

    /// Leaves the Summary without writing effort (after an effort write failed).
    func dismissSummaryWithoutEffort() {
        dismissSummary()
        bleBridge.resumeIfNeeded(restartIfTimedOut: true)
    }

    // MARK: - Session Stop Synchronization

    private func stopSessionAndWaitForStopped(_ activeSession: HKWorkoutSession, at endDate: Date) async {
        if activeSession.state == .stopped || activeSession.state == .ended {
            return
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            stopContinuation?.resume()
            stopContinuation = continuation
            activeSession.stopActivity(with: endDate)

            // Safety timeout in case watchOS doesn't deliver .stopped promptly.
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                if let pending = self?.stopContinuation {
                    self?.stopContinuation = nil
                    pending.resume()
                }
            }
        }
    }

    // MARK: - Auto-Pause / Auto-End Wiring

    private func handleIncomingTelemetry(_ telemetry: BikeTelemetry) {
        guard isRunning, !isEnding, finishPhase == nil else { return }
        if telemetry.hasAnyField, linkMonitor.didReceiveValidTelemetry() == .recovered {
            isBikeLinkLost = false
            WKInterfaceDevice.current().play(.success)
        }
        let now = telemetry.receivedAt ?? Date()
        let actions = autoEngine.handleTelemetry(telemetry, now: now)
        applyAutoActions(actions)
        recordBikeTelemetry(telemetry)
    }

    private func handleMachineStatus(_ status: FTMSMachineStatusEvent) {
        guard isRunning, !isEnding, finishPhase == nil else { return }
        let actions = autoEngine.handleFTMSMachineStatus(status, now: Date())
        applyAutoActions(actions)
    }

    private func handleRideLifecycle(_ event: BikeRideLifecycleEvent, isInitialRead: Bool) {
        guard isRunning, !isEnding, finishPhase == nil else { return }
        let actions = autoEngine.handleBikeLifecycle(event, isInitialRead: isInitialRead, now: Date())
        applyAutoActions(actions)
    }

    private func applyAutoActions(_ actions: [RideAutoAction]) {
        for action in actions {
            switch action {
            case .pauseSession(let dropPendingZero):
                if dropPendingZero {
                    pendingZeroSamples.removeAll()
                } else {
                    flushPendingZeroSamples()
                }
                if let session, !isPaused {
                    session.pause()
                    setPaused(true)
                    WKInterfaceDevice.current().play(.stop)
                }

            case .resumeSession:
                lastSampleWriteAt = nil
                if let session, isPaused {
                    session.resume()
                    setPaused(false)
                    WKInterfaceDevice.current().play(.start)
                }

            case .flushPendingZeroSamples:
                flushPendingZeroSamples()

            case .clearPendingZeroSamples:
                pendingZeroSamples.removeAll()

            case .playNudgeHaptic:
                WKInterfaceDevice.current().play(.notification)

            case .finishAndSave(let reason):
                Task { @MainActor in
                    await self.endRide(save: true, reason: reason)
                }
            }
        }
        syncAutoUiState()
    }

    private func syncAutoUiState() {
        isAutoPaused = autoEngine.state.isAutoPaused
        switch autoEngine.state {
        case .bikeFinishCountdown(let deadline, let source, let isDiscarded):
            autoEndBanner = AutoEndBannerState(
                kind: .bikeFinished(source: source, isDiscardedOnBike: isDiscarded),
                deadline: deadline
            )
        case .autoPaused(_, let endDeadline, _):
            if autoEngine.isNudgeActive, let endDeadline {
                autoEndBanner = AutoEndBannerState(
                    kind: .inactivityNudge,
                    deadline: endDeadline
                )
            } else {
                autoEndBanner = nil
            }
        default:
            autoEndBanner = nil
        }
    }

    private func flushPendingZeroSamples() {
        guard !pendingZeroSamples.isEmpty else { return }
        let batches = pendingZeroSamples
        pendingZeroSamples.removeAll()
        var allSamples: [HKSample] = []
        for batch in batches {
            if let watts = batch.watts {
                wattsSum += watts
                wattsCount += 1
                if watts > maxWattsSeen { maxWattsSeen = watts }
            }
            distanceMeters += batch.deltaMeters
            allSamples.append(contentsOf: batch.samples)
        }
        addSamples(allSamples)
    }

    /// Adds samples to the live builder and counts failures for the Summary note.
    private func addSamples(_ samples: [HKSample]) {
        guard !samples.isEmpty, let builder else { return }
        builder.add(samples) { [weak self] success, _ in
            guard !success else { return }
            Task { @MainActor in
                self?.measurementWriteFailures += 1
            }
        }
    }

    private func estimatedUserMaxHeartRate() -> Double {
        let dob = (try? healthStore.dateOfBirthComponents()).flatMap { Calendar.current.date(from: $0) }
        return EffortEstimator.maxHeartRate(ageYears: EffortEstimator.ageYears(birthDate: dob))
    }

    /// Writes the effort sample, replacing any previous one only after the new one is saved and
    /// related, so a failed write never leaves the workout with no effort at all.
    @available(watchOS 11.0, *)
    private func persistEffortScore(_ score: Int, for workout: HKWorkout) async -> Bool {
        let clamped = EffortEstimator.clamp(score)
        let newSample = HKQuantitySample(
            type: HKQuantityType(.workoutEffortScore),
            quantity: HKQuantity(unit: .appleEffortScore(), doubleValue: Double(clamped)),
            start: workout.startDate,
            end: workout.endDate
        )
        let previous = lastEffortSample

        do {
            try await healthStore.save(newSample)
        } catch {
            return false
        }
        do {
            try await healthStore.relateWorkoutEffortSample(newSample, with: workout, activity: nil)
        } catch {
            try? await healthStore.delete(newSample)
            return false
        }
        lastEffortSample = newSample
        if let previous {
            _ = try? await healthStore.unrelateWorkoutEffortSample(previous, from: workout, activity: nil)
            try? await healthStore.delete(previous)
        }
        return true
    }

    private func startElapsedTimer() {
        elapsedTimer?.invalidate()
        elapsedTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, let builder = self.builder, self.isRunning, !self.isEnding else { return }
                let now = Date()
                self.elapsedSeconds = builder.elapsedTime
                if let lastHr = self.lastHeartRateAt,
                   now.timeIntervalSince(lastHr) > BikeBleBridge.heartRateStaleSeconds {
                    if self.isHeartRateFresh { self.isHeartRateFresh = false }
                }
                if !self.bleBridge.isConnected {
                    self.lastSampleWriteAt = nil
                }
                if self.linkMonitor.tick(isConnected: self.bleBridge.isConnected, isPaused: self.isPaused, now: now) == .lost {
                    self.isBikeLinkLost = true
                    WKInterfaceDevice.current().play(.retry)
                }
                let actions = self.autoEngine.tick(
                    now: now,
                    isConnected: self.bleBridge.isConnected,
                    lastPacketAt: self.bleBridge.lastTelemetryPacketAt
                )
                if !actions.isEmpty {
                    self.applyAutoActions(actions)
                } else {
                    self.syncAutoUiState()
                }
            }
        }
    }

    /// Writes only fields the bike actually reported (fresh); never fabricates 0 W / 0 RPM.
    private func recordBikeTelemetry(_ t: BikeTelemetry) {
        guard isRunning, !isPaused, builder != nil else { return }
        let now = Date()
        if let last = lastSampleWriteAt, now.timeIntervalSince(last) < 0.9 {
            return
        }
        let dt = lastSampleWriteAt.map { min(3.0, now.timeIntervalSince($0)) } ?? 1.0
        let intervalStart = now.addingTimeInterval(-dt)
        lastSampleWriteAt = now

        var samples: [HKSample] = []
        var sampleWatts: Double? = nil
        if let watts = t.watts {
            sampleWatts = watts
            samples.append(HKQuantitySample(
                type: HKQuantityType(.cyclingPower),
                quantity: HKQuantity(unit: .watt(), doubleValue: watts),
                start: intervalStart,
                end: now
            ))
        }
        if let rpm = t.cadenceRpm {
            let rpmUnit = HKUnit.count().unitDivided(by: .minute())
            samples.append(HKQuantitySample(
                type: HKQuantityType(.cyclingCadence),
                quantity: HKQuantity(unit: rpmUnit, doubleValue: rpm),
                start: intervalStart,
                end: now
            ))
        }
        var deltaMeters: Double = 0
        if let kmh = t.speedKmh {
            hasDistanceData = true
            let speedMps = max(0, kmh / 3.6)
            let mpsUnit = HKUnit.meter().unitDivided(by: .second())
            samples.append(HKQuantitySample(
                type: HKQuantityType(.cyclingSpeed),
                quantity: HKQuantity(unit: mpsUnit, doubleValue: speedMps),
                start: intervalStart,
                end: now
            ))
            if speedMps > 0 {
                deltaMeters = speedMps * dt
                samples.append(HKQuantitySample(
                    type: HKQuantityType(.distanceCycling),
                    quantity: HKQuantity(unit: .meter(), doubleValue: deltaMeters),
                    start: intervalStart,
                    end: now
                ))
            }
        }

        // Lazy-buffer zero-activity samples while approaching auto-pause so confirmed pauses drop the idle tail.
        if autoEngine.isBufferingZeroSamples {
            if !samples.isEmpty {
                pendingZeroSamples.append(
                    PendingTelemetryBatch(samples: samples, watts: sampleWatts, deltaMeters: deltaMeters)
                )
            }
            return
        }

        if let watts = sampleWatts {
            wattsSum += watts
            wattsCount += 1
            if watts > maxWattsSeen { maxWattsSeen = watts }
        }
        distanceMeters += deltaMeters
        addSamples(samples)
    }
}

extension WorkoutManager: HKWorkoutSessionDelegate {
    nonisolated func workoutSession(
        _ workoutSession: HKWorkoutSession,
        didChangeTo toState: HKWorkoutSessionState,
        from fromState: HKWorkoutSessionState,
        date: Date
    ) {
        Task { @MainActor in
            if toState == .stopped || toState == .ended {
                if let pending = self.stopContinuation {
                    self.stopContinuation = nil
                    pending.resume()
                }
            }
            guard self.session === workoutSession, self.isRunning else { return }
            switch toState {
            case .paused:
                if !self.isEnding { self.setPaused(true) }
            case .running:
                if !self.isEnding { self.setPaused(false) }
            case .ended:
                // watchOS ended the session without us asking: save what was recorded, visibly.
                if !self.isEnding, self.finishPhase == nil {
                    self.liveIssue = "watchOS ended the workout"
                    await self.endRide(save: true, reason: .sessionEnded)
                }
            default:
                break
            }
        }
    }

    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didGenerate event: HKWorkoutEvent) {
        if event.type == .pauseOrResumeRequest {
            Task { @MainActor in
                self.togglePause()
            }
        }
    }

    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didFailWithError error: Error) {
        Task { @MainActor in
            if self.isRunning {
                self.liveIssue = "Workout error: \(error.localizedDescription)"
                WKInterfaceDevice.current().play(.failure)
            } else {
                self.errorMessage = error.localizedDescription
            }
            if let pending = self.stopContinuation {
                self.stopContinuation = nil
                pending.resume()
            }
        }
    }
}

extension WorkoutManager: HKLiveWorkoutBuilderDelegate {
    nonisolated func workoutBuilderDidCollectEvent(_ workoutBuilder: HKLiveWorkoutBuilder) {}

    nonisolated func workoutBuilder(
        _ workoutBuilder: HKLiveWorkoutBuilder,
        didCollectDataOf collectedTypes: Set<HKSampleType>
    ) {
        for type in collectedTypes {
            guard let quantityType = type as? HKQuantityType else { continue }
            let stats = workoutBuilder.statistics(for: quantityType)
            Task { @MainActor in
                switch quantityType {
                case HKQuantityType(.heartRate):
                    let bpmUnit = HKUnit.count().unitDivided(by: .minute())
                    if let val = stats?.mostRecentQuantity()?.doubleValue(for: bpmUnit) {
                        let bpm = Int(val.rounded())
                        self.heartRateBpm = bpm
                        if bpm > 0 {
                            self.lastHeartRateAt = Date()
                            self.isHeartRateFresh = true
                        }
                        // Exclude paused HR from averages and never forward it to the bike while paused.
                        if bpm > 0 && self.isRunning && !self.isPaused && !self.isEnding {
                            self.hrSum += bpm
                            self.hrCount += 1
                            if bpm > self.maxHrSeen { self.maxHrSeen = bpm }
                            self.bleBridge.sendHeartRate(bpm)
                        }
                    }
                case HKQuantityType(.activeEnergyBurned):
                    if let val = stats?.sumQuantity()?.doubleValue(for: .kilocalorie()) {
                        self.activeCalories = val
                    }
                default:
                    break
                }
            }
        }
    }
}
