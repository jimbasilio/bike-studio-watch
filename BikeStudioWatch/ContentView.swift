import SwiftUI
import WatchKit

private enum RidePage: Hashable {
    case controls
    case metrics
    case nowPlaying
}

private let amber = Color(red: 0.98, green: 0.80, blue: 0.24)
private let noData = "—"

struct ContentView: View {
    @Environment(\.isLuminanceReduced) private var dimmed
    @ObservedObject var workout: WorkoutManager
    @ObservedObject var ble: BikeBleBridge
    @State private var ridePage: RidePage = .metrics
    @State private var confirmEnd: Bool = false
    @State private var confirmDiscard: Bool = false

    /// Wrist-down returns to Metrics unless the rider is mid-decision or something needs attention.
    private var shouldAutoReturnToMetrics: Bool {
        ridePage != .metrics
            && !workout.isPaused
            && !confirmEnd
            && !confirmDiscard
            && workout.liveIssue == nil
            && workout.errorMessage == nil
    }

    private var endSummaryLine: String {
        var parts = [formatRideDuration(workout.elapsedSeconds), RideFormatting.calories(workout.activeCalories)]
        if workout.hasDistanceData {
            parts.append(RideFormatting.distance(meters: workout.distanceMeters))
        }
        return parts.joined(separator: " · ")
    }

    private func clearEndDialogs() {
        confirmEnd = false
        confirmDiscard = false
    }

    var body: some View {
        Group {
            if let phase = workout.finishPhase {
                RideFinishingView(
                    phase: phase,
                    durationSeconds: workout.elapsedSeconds,
                    onRetry: { Task { await workout.retrySave() } },
                    onDiscard: { workout.discardAfterFailedSave() }
                )
            } else if workout.isRunning {
                if let banner = workout.autoEndBanner {
                    AutoEndOverlayView(
                        banner: banner,
                        dimmed: dimmed,
                        onSaveNow: {
                            Task { await workout.saveNowFromBanner() }
                        },
                        onSecondary: {
                            switch banner.kind {
                            case .inactivityNudge:
                                workout.keepPausedFromBanner()
                            case .bikeFinished:
                                workout.cancelBikeFinishFromBanner()
                            }
                        }
                    )
                } else {
                    TabView(selection: $ridePage) {
                        ControlsPage(
                            workout: workout,
                            ble: ble,
                            onRequestEnd: { confirmEnd = true },
                            onShowMetrics: { withAnimation(.snappy) { ridePage = .metrics } }
                        )
                        .tag(RidePage.controls)

                        MetricsPage(workout: workout, ble: ble)
                            .tag(RidePage.metrics)

                        NowPlayingView()
                            .tag(RidePage.nowPlaying)
                    }
                    .tabViewStyle(.page(indexDisplayMode: .automatic))
                    .onAppear {
                        clearEndDialogs()
                        #if DEBUG
                        switch BikeStudioWatchApp.requestedDemoScreen {
                        case "controls":
                            ridePage = .controls
                            return
                        case "end":
                            ridePage = .controls
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { confirmEnd = true }
                            return
                        default:
                            break
                        }
                        #endif
                        ridePage = .metrics
                    }
                    .onChange(of: dimmed) { _, isDimmed in
                        if isDimmed && shouldAutoReturnToMetrics {
                            ridePage = .metrics
                        }
                    }
                    .confirmationDialog("End this ride?", isPresented: $confirmEnd, titleVisibility: .visible) {
                        Button("Save Ride") {
                            confirmEnd = false
                            Task { await workout.endRide(save: true) }
                        }
                        Button("Discard Ride…", role: .destructive) {
                            confirmEnd = false
                            // Present the second, explicit confirmation once this dialog has dismissed.
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                                guard workout.isRunning, workout.finishPhase == nil, workout.autoEndBanner == nil else {
                                    return
                                }
                                confirmDiscard = true
                            }
                        }
                        Button("Keep Riding", role: .cancel) {}
                    } message: {
                        Text(endSummaryLine)
                    }
                    .confirmationDialog(
                        "Discard \(formatRideDuration(workout.elapsedSeconds)) ride? This can't be undone.",
                        isPresented: $confirmDiscard,
                        titleVisibility: .visible
                    ) {
                        Button("Discard Ride", role: .destructive) {
                            confirmDiscard = false
                            Task { await workout.endRide(save: false) }
                        }
                        Button("Keep Ride", role: .cancel) {}
                    }
                }
            } else if workout.lastSummary != nil {
                RideSummaryView(workout: workout)
            } else if ble.isPickingBike || !ble.hasSavedBike {
                BikePickerView(ble: ble)
            } else {
                IdleView(workout: workout, ble: ble)
            }
        }
        .onChange(of: workout.isRunning) { _, _ in
            clearEndDialogs()
        }
        .onChange(of: workout.finishPhase) { _, phase in
            if phase != nil { clearEndDialogs() }
        }
        .onChange(of: workout.autoEndBanner) { _, banner in
            if banner != nil { clearEndDialogs() }
        }
    }
}

// MARK: - 1. Bike Picker

private struct BikePickerView: View {
    @ObservedObject var ble: BikeBleBridge
    @State private var confirmForget: Bool = false

    private var state: BikeConnectionState { ble.connectionState }
    private var canForget: Bool { ble.isPickingBike && ble.hasSavedBike }

    private var accent: Color {
        switch state {
        case .timedOut, .bluetoothOff, .unauthorized: return BSTheme.coral
        default: return BSTheme.cyan
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if ble.discoveredBikes.isEmpty {
                    emptyState
                } else {
                    bikeList
                }
            }
            .navigationTitle("Bikes")
            .toolbar {
                if state == .scanning && !ble.discoveredBikes.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        ScanRing(
                            remaining: ble.scanSecondsRemaining,
                            total: ble.scanDuration,
                            size: 28
                        )
                        .accessibilityLabel("Searching, \(ble.scanSecondsRemaining) seconds left")
                    }
                }
                if canForget {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel", systemImage: "xmark") {
                            ble.cancelBikeSwitch()
                        }
                    }
                }
            }
            .confirmationDialog(
                "Forget \(ble.savedBikeDisplayName ?? "this bike")?",
                isPresented: $confirmForget,
                titleVisibility: .visible
            ) {
                Button("Forget Bike", role: .destructive) { ble.forgetSavedBike() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("It won't reconnect automatically until you pick it again.")
            }
            .containerBackground(
                LinearGradient(
                    colors: [accent.opacity(0.24), BSTheme.obsidian],
                    startPoint: .top,
                    endPoint: .bottom
                ),
                for: .navigation
            )
        }
    }

    // MARK: Empty / status

    private var emptyState: some View {
        ScrollView {
            VStack(spacing: 6) {
                statusGlyph
                    .padding(.top, 2)

                Text(emptyTitle)
                    .font(.headline.monospacedDigit())
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)

                Text(emptyDetail)
                    .font(.footnote)
                    .foregroundStyle(BSTheme.mist)
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                    .minimumScaleFactor(0.85)

                if state == .timedOut || state == .idlePaused {
                    Button {
                        ble.retryScan()
                    } label: {
                        Label("Scan Again", systemImage: "arrow.clockwise")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(BSTheme.cyan)
                    .foregroundStyle(BSTheme.obsidian)
                    .padding(.top, 2)
                }

                if canForget {
                    forgetButton
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 6)
        }
    }

    @ViewBuilder
    private var statusGlyph: some View {
        if state.isSearching {
            BikeSearchRing(size: 50)
        } else {
            Image(systemName: Self.symbol(for: state))
                .font(.system(size: 28, weight: .medium))
                .foregroundStyle(accent)
                .frame(width: 50, height: 50)
                .accessibilityHidden(true)
        }
    }

    static func symbol(for state: BikeConnectionState) -> String {
        switch state {
        case .bluetoothOff: return "antenna.radiowaves.left.and.right.slash"
        case .unauthorized: return "hand.raised.fill"
        case .idlePaused: return "moon.zzz.fill"
        case .timedOut: return "bicycle"
        case .scanning, .connecting, .connected: return "bicycle"
        }
    }

    private var emptyTitle: String {
        switch state {
        case .scanning:
            return ble.scanSecondsRemaining > 0
                ? String(format: "Searching · %02ds", ble.scanSecondsRemaining)
                : "Searching"
        case .connecting: return "Connecting…"
        case .timedOut: return "No Bikes Found"
        case .idlePaused: return "Search Paused"
        case .bluetoothOff: return "Bluetooth Is Off"
        case .unauthorized: return "Bluetooth Not Allowed"
        case .connected: return "Connected"
        }
    }

    private var emptyDetail: String {
        switch state {
        case .scanning, .connecting: return "Pedal to wake your bike"
        case .timedOut: return "Pedal to wake your bike, then scan again."
        case .idlePaused: return "Paused to save battery."
        case .bluetoothOff: return "Turn on Bluetooth in Settings or Control Center."
        case .unauthorized: return "Allow in Settings → Privacy & Security → Bluetooth."
        case .connected: return ""
        }
    }

    // MARK: List

    private var bikeList: some View {
        List {
            Section {
                ForEach(ble.discoveredBikes) { bike in
                    Button {
                        ble.selectBike(bike)
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "bicycle")
                                .foregroundStyle(BSTheme.cyan)
                                .frame(width: 20)
                            BikeRowTitle(bike: bike)
                            Spacer(minLength: 2)
                            Image(systemName: "cellularbars", variableValue: Double(bike.signalBars) / 3.0)
                                .font(.caption2)
                                .foregroundStyle(BSTheme.mist)
                                .frame(width: 18)
                        }
                    }
                    .accessibilityLabel(bike.displayName)
                    .accessibilityValue("Signal \(bike.signalBars) of 3")
                    .listRowBackground(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(BSTheme.cyan.opacity(0.14))
                    )
                }
            }

            if state != .scanning {
                Section {
                    if state == .bluetoothOff || state == .unauthorized {
                        Text(emptyDetail)
                            .font(.footnote)
                            .foregroundStyle(BSTheme.coral)
                            .listRowBackground(Color.clear)
                    } else if state != .connecting {
                        Button {
                            ble.retryScan()
                        } label: {
                            Label("Scan Again", systemImage: "arrow.clockwise")
                        }
                        .foregroundStyle(BSTheme.cyan)
                    }
                }
            }

            if canForget {
                Section {
                    forgetButton
                        .listRowBackground(Color.clear)
                }
            }
        }
    }

    private var forgetButton: some View {
        Button(role: .destructive) {
            confirmForget = true
        } label: {
            Label("Forget Bike", systemImage: "trash")
                .font(.footnote.weight(.semibold))
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
        .tint(BSTheme.coral)
    }
}

/// `Grupetto · 4F2A`: scales as one label so the serial suffix fits on 41mm; if a long name
/// still overflows, it truncates in the middle so the suffix stays visible.
private struct BikeRowTitle: View {
    let bike: DiscoveredBike

    var body: some View {
        Text(bike.displayName)
            .font(.headline)
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .truncationMode(.middle)
    }
}

// MARK: - 2. Idle / Ready

private struct IdleView: View {
    @ObservedObject var workout: WorkoutManager
    @ObservedObject var ble: BikeBleBridge
    @State private var showSettings: Bool = false
    @State private var showHealthPrimer: Bool = false
    @State private var isPreparingStart: Bool = false
    @ScaledMetric(relativeTo: .caption) private var statusSize: CGFloat = 12
    @ScaledMetric(relativeTo: .caption2) private var unitSize: CGFloat = 11

    private var state: BikeConnectionState { ble.connectionState }

    private var connectionTint: Color {
        switch state {
        case .connected: return BSTheme.cyan
        case .scanning, .connecting: return BSTheme.radar
        case .timedOut, .bluetoothOff, .unauthorized: return BSTheme.coral
        case .idlePaused: return BSTheme.mist
        }
    }

    private var statusCopy: String {
        switch state {
        case .connected:
            if ble.isSendingHeartRate { return "Sharing HR" }
            return ble.hrInputReady ? "HR sharing ready" : "Connected"
        case .scanning:
            return ble.scanSecondsRemaining > 0
                ? String(format: "Searching · %02ds", ble.scanSecondsRemaining)
                : "Searching…"
        case .connecting: return "Connecting…"
        case .timedOut: return "Bike not found"
        case .idlePaused: return "Paused to save battery"
        case .bluetoothOff: return "Bluetooth is off"
        case .unauthorized: return "Bluetooth not allowed"
        }
    }

    private var statusColor: Color {
        switch state {
        case .timedOut, .bluetoothOff, .unauthorized: return BSTheme.coral
        case .scanning, .connecting: return BSTheme.cyan.opacity(0.92)
        case .connected: return BSTheme.cyan
        case .idlePaused: return BSTheme.mist
        }
    }

    private var showLivePreview: Bool {
        state == .connected && (ble.telemetry.cadenceRpm != nil || ble.telemetry.watts != nil)
    }

    private var isBusyStarting: Bool { workout.isStarting || isPreparingStart }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // Canonical hero layout locked across Searching, Connected, and Pedaling states
                VStack(spacing: 0) {
                    ZStack {
                        if state.isSearching {
                            BikeSearchRing(size: 52)
                        } else {
                            Circle()
                                .stroke(connectionTint.opacity(state == .connected ? 1 : 0.45), lineWidth: 3.5)
                            Image(systemName: state == .connected ? "bicycle" : heroSymbol)
                                .font(.system(size: 21, weight: .semibold))
                                .foregroundStyle(connectionTint)
                        }
                    }
                    .frame(width: 52, height: 52)
                    .accessibilityHidden(true)

                    Text(ble.savedBikeDisplayName ?? DiscoveredBike.genericName)
                        .font(.headline)
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .padding(.top, 5)

                    Text(statusCopy)
                        .font(.system(size: statusSize, weight: .medium).monospacedDigit())
                        .foregroundStyle(statusColor)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .padding(.top, 2)

                    // Fixed-height live telemetry slot (OpenRide order: RPM · W) so identity group never jumps
                    HStack(spacing: 12) {
                        previewMetric(ble.telemetry.cadenceRpm.map { "\(Int($0.rounded()))" } ?? noData, unit: "RPM")
                        previewMetric(ble.telemetry.watts.map { "\(Int($0.rounded()))" } ?? noData, unit: "W")
                    }
                    .foregroundStyle(BSTheme.cyan)
                    .frame(height: 18)
                    .padding(.top, 4)
                    .opacity(showLivePreview ? 1 : 0)
                    .accessibilityHidden(!showLivePreview)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityElement(children: .combine)
                .animation(.easeInOut(duration: 0.2), value: showLivePreview)

                if let err = workout.errorMessage {
                    Text(err)
                        .font(.caption2)
                        .foregroundStyle(BSTheme.coral)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .minimumScaleFactor(0.75)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.bottom, 4)
                }

                primaryAction
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, 6)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        showSettings = true
                    } label: {
                        Image(systemName: "gearshape")
                    }
                    .accessibilityLabel("Auto-Stop Settings")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        ble.beginBikeSwitch()
                    } label: {
                        Image(systemName: "list.bullet")
                    }
                    .accessibilityLabel("Switch Bike")
                }
            }
            .sheet(isPresented: $showSettings) {
                AutoStopSettingsView(workout: workout)
            }
            .alert("Save Rides to Health", isPresented: $showHealthPrimer) {
                Button("Continue") {
                    Task { await workout.startRide() }
                }
                Button("Not Now", role: .cancel) {}
            } message: {
                Text("Health saves rides and uses your HR and age to estimate Effort.")
            }
            .containerBackground(
                LinearGradient(
                    colors: [connectionTint.opacity(0.28), BSTheme.obsidian],
                    startPoint: .top,
                    endPoint: .bottom
                ),
                for: .navigation
            )
        }
    }

    private var heroSymbol: String {
        switch state {
        case .timedOut: return "exclamationmark"
        case .bluetoothOff: return "antenna.radiowaves.left.and.right.slash"
        case .unauthorized: return "hand.raised.fill"
        case .idlePaused: return "moon.zzz.fill"
        case .scanning, .connecting, .connected: return "bicycle"
        }
    }

    /// One adaptive bottom-slot control: Connect Bike / Connecting… / Reconnect / Settings help / Start Ride.
    @ViewBuilder
    private var primaryAction: some View {
        if !ble.hasSavedBike {
            Button {
                ble.beginBikeSwitch()
            } label: {
                Label("Connect Bike", systemImage: "bicycle")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(BSTheme.cyan)
            .foregroundStyle(BSTheme.obsidian)
        } else {
            switch state {
            case .connected:
                Button {
                    beginStart()
                } label: {
                    HStack(spacing: 6) {
                        if isBusyStarting {
                            ProgressView()
                                .tint(BSTheme.obsidian)
                                .frame(width: 18, height: 18)
                        } else {
                            Image(systemName: "play.fill")
                        }
                        Text("Start Ride")
                    }
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(BSTheme.cyan)
                .foregroundStyle(BSTheme.obsidian)
                .disabled(isBusyStarting || workout.isEnding)

            case .scanning, .connecting:
                Button {} label: {
                    HStack(spacing: 6) {
                        ProgressView()
                            .frame(width: 18, height: 18)
                        Text("Connecting…")
                    }
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(true)
                .accessibilityLabel("Connecting to bike")

            case .timedOut, .idlePaused:
                Button {
                    ble.retryScan()
                } label: {
                    Label("Reconnect", systemImage: "arrow.clockwise")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(state == .timedOut ? BSTheme.coral : BSTheme.cyan)

            case .bluetoothOff, .unauthorized:
                Label {
                    Text(state == .bluetoothOff
                         ? "Turn on Bluetooth in Settings"
                         : "Allow in Settings → Privacy & Security → Bluetooth")
                } icon: {
                    Image(systemName: "gearshape.fill")
                }
                .font(.footnote.weight(.semibold))
                .foregroundStyle(BSTheme.coral)
                .multilineTextAlignment(.leading)
                .lineLimit(2)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(BSTheme.coral.opacity(0.14))
                )
            }
        }
    }

    private func beginStart() {
        guard !isBusyStarting else { return }
        isPreparingStart = true
        Task {
            defer { isPreparingStart = false }
            if await workout.healthAuthorizationNeedsPrompt() {
                showHealthPrimer = true
            } else {
                await workout.startRide()
            }
        }
    }

    private func previewMetric(_ value: String, unit: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 2) {
            Text(value)
                .font(BSTheme.numeral(15, .semibold))
            Text(unit)
                .font(.system(size: unitSize, weight: .semibold))
                .foregroundStyle(BSTheme.mist)
        }
    }
}

// MARK: - 3. Active Ride Metrics

private struct MetricsPage: View {
    @Environment(\.isLuminanceReduced) private var dimmed
    @ObservedObject var workout: WorkoutManager
    @ObservedObject var ble: BikeBleBridge
    @ScaledMetric(relativeTo: .caption2) private var stripUnitSize: CGFloat = 11
    @ScaledMetric(relativeTo: .caption2) private var calUnitSize: CGFloat = 10
    @ScaledMetric(relativeTo: .caption) private var badgeSize: CGFloat = 13

    private var watts: Int? {
        guard ble.isConnected, let p = ble.telemetry.watts else { return nil }
        return Int(p.rounded())
    }

    private var heartRate: Int? {
        workout.isHeartRateFresh && workout.heartRateBpm > 0 ? workout.heartRateBpm : nil
    }

    private var cadence: Int? {
        guard ble.isConnected, let rpm = ble.telemetry.cadenceRpm else { return nil }
        return Int(rpm.rounded())
    }

    private var resistance: Int? {
        ble.isConnected ? ble.telemetry.resistance : nil
    }

    private var calories: Int { Int(workout.activeCalories.rounded()) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Top bar: Elapsed anchor + status badge / connection indicator
            HStack(alignment: .center) {
                Text(formatRideDuration(workout.elapsedSeconds))
                    .font(BSTheme.numeral(24, .semibold))
                    .foregroundStyle(workout.isPaused ? BSTheme.mist : (dimmed ? BSTheme.cyan.opacity(0.7) : BSTheme.cyan))
                    .layoutPriority(1)
                    .accessibilityLabel("Elapsed time")
                    .accessibilityValue(RideFormatting.spokenDuration(workout.elapsedSeconds))

                Spacer(minLength: 4)

                statusIndicator
            }

            Spacer(minLength: 2)

            // Hero: Heart Rate (animated coral heart + big numeral + HR) + live HealthKit active calories
            VStack(spacing: 2) {
                HStack(alignment: .center, spacing: 5) {
                    BeatingHeartIcon(
                        bpm: heartRate,
                        isFresh: workout.isHeartRateFresh,
                        isPaused: workout.isPaused,
                        isDemoMode: ble.isDemoPreview,
                        size: dimmed ? 18 : 20
                    )

                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(heartRate.map(String.init) ?? noData)
                            .font(BSTheme.numeral(dimmed ? 44 : 50, .bold))
                            .foregroundStyle(heartRate == nil ? BSTheme.mist.opacity(0.55) : (dimmed ? Color.white.opacity(0.8) : .white))

                        Text("HR")
                            .font(.system(size: 18, weight: .semibold, design: .rounded))
                            .foregroundStyle(BSTheme.coral.opacity(dimmed ? 0.65 : 0.95))
                    }
                }
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Heart rate")
                .accessibilityValue(heartRate.map { "\($0) beats per minute" } ?? "no data")

                heroSubline
            }
            .frame(maxWidth: .infinity, alignment: .center)

            Spacer(minLength: 4)

            metricStrip
                .padding(.bottom, 6)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .padding(.horizontal, 8)
        .padding(.top, 2)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .containerBackground(
            dimmed
                ? AnyShapeStyle(Color.black)
                : AnyShapeStyle(
                    LinearGradient(
                        colors: [BSTheme.cyan.opacity(0.18), BSTheme.obsidian],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                ),
            for: .tabView
        )
        .transaction {
            if dimmed { $0.disablesAnimations = true }
        }
    }

    @ViewBuilder
    private var statusIndicator: some View {
        if workout.isAutoPaused {
            StatusPill(text: "AUTO-PAUSED", fill: amber, size: badgeSize - 1)
        } else if workout.isPaused {
            StatusPill(text: "PAUSED", fill: BSTheme.coral, size: badgeSize)
        } else if !ble.isConnected {
            Label("No Bike", systemImage: "exclamationmark.triangle.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(BSTheme.coral)
                .lineLimit(1)
        } else {
            Image(systemName: ble.isSendingHeartRate ? "dot.radiowaves.left.and.right" : "bicycle")
                .font(.caption2)
                .foregroundStyle(BSTheme.cyan.opacity(dimmed ? 0.5 : 0.75))
                .accessibilityLabel(ble.isSendingHeartRate ? "Bike connected, sharing heart rate" : "Bike connected")
        }
    }

    /// One slot under the hero: problems first, then auto-pause hint, otherwise calories.
    @ViewBuilder
    private var heroSubline: some View {
        if let issue = workout.liveIssue {
            Button {
                workout.dismissLiveIssue()
            } label: {
                CoralBanner(text: issue, symbol: "exclamationmark.octagon.fill", dimmed: dimmed)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Double tap to dismiss")
        } else if workout.isBikeLinkLost {
            CoralBanner(text: "Bike disconnected · still recording", symbol: "exclamationmark.triangle.fill", dimmed: dimmed)
        } else if workout.isAutoPaused && workout.autoEndBanner == nil {
            Text("Pedal to resume")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(amber.opacity(dimmed ? 0.7 : 0.95))
                .lineLimit(1)
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Image(systemName: "flame.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.orange.opacity(dimmed ? 0.65 : 0.95))
                Text("\(calories)")
                    .font(BSTheme.numeral(15, .semibold))
                    .foregroundStyle(dimmed ? Color.white.opacity(0.7) : .white.opacity(0.92))
                Text(RideFormatting.calorieLabel())
                    .font(.system(size: calUnitSize, weight: .semibold))
                    .foregroundStyle(BSTheme.mist)
            }
            .lineLimit(1)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Active energy")
            .accessibilityValue(RideFormatting.calories(workout.activeCalories))
        }
    }

    /// Settled once per connection in OpenRide order: RPM · W · RES, RPM · W, W, or RPM (· RES).
    @ViewBuilder
    private var metricStrip: some View {
        let rpm = cadence.map(String.init) ?? noData
        let pwr = watts.map(String.init) ?? noData
        let res = resistance.map(String.init) ?? noData
        HStack(alignment: .top, spacing: 0) {
            switch ble.stripLayout ?? .full {
            case .full:
                metricColumn(value: rpm, unit: "RPM", tint: BSTheme.cyan, spoken: "Cadence", spokenUnit: "RPM")
                metricColumn(value: pwr, unit: "W", tint: .white, spoken: "Output", spokenUnit: "watts")
                metricColumn(value: res, unit: "RES", tint: BSTheme.mist, spoken: "Resistance", spokenUnit: "")
            case .noResistance:
                metricColumn(value: rpm, unit: "RPM", tint: BSTheme.cyan, spoken: "Cadence", spokenUnit: "RPM")
                metricColumn(value: pwr, unit: "W", tint: .white, spoken: "Output", spokenUnit: "watts")
            case .powerOnly:
                metricColumn(value: pwr, unit: "W", tint: .white, spoken: "Output", spokenUnit: "watts")
            case .cadenceOnly(let hasRes):
                metricColumn(value: rpm, unit: "RPM", tint: BSTheme.cyan, spoken: "Cadence", spokenUnit: "RPM")
                if hasRes {
                    metricColumn(value: res, unit: "RES", tint: BSTheme.mist, spoken: "Resistance", spokenUnit: "")
                }
            }
        }
    }

    private func metricColumn(
        value: String,
        unit: String,
        tint: Color,
        spoken: String,
        spokenUnit: String
    ) -> some View {
        VStack(spacing: 2) {
            Text(value)
                .font(BSTheme.numeral(22, .bold))
                .foregroundStyle(value == noData ? BSTheme.mist.opacity(0.55) : (dimmed ? tint.opacity(0.7) : tint))
                .lineLimit(1)
                .minimumScaleFactor(0.7)

            Text(unit)
                .font(.system(size: stripUnitSize, weight: .semibold))
                .foregroundStyle(BSTheme.mist)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
        .accessibilityValue(value == noData ? "no data" : [value, spokenUnit].filter { !$0.isEmpty }.joined(separator: " "))
    }
}

private struct StatusPill: View {
    let text: String
    let fill: Color
    let size: CGFloat

    var body: some View {
        Text(text)
            .font(.system(size: max(12, size), weight: .bold))
            .foregroundStyle(BSTheme.obsidian)
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Capsule().fill(fill))
            .accessibilityLabel(text == "PAUSED" ? "Paused" : "Auto-paused")
    }
}

private struct CoralBanner: View {
    let text: String
    let symbol: String
    let dimmed: Bool

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .bold))
            Text(text)
                .font(.system(size: 12, weight: .bold))
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .minimumScaleFactor(0.8)
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(dimmed ? BSTheme.coral : .white)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(dimmed ? Color.clear : BSTheme.coral.opacity(0.85))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(BSTheme.coral, lineWidth: dimmed ? 1 : 0)
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
    }
}

// MARK: - 4. Sweaty-Finger Controls Grid

private struct ControlsPage: View {
    @ObservedObject var workout: WorkoutManager
    @ObservedObject var ble: BikeBleBridge
    var onRequestEnd: () -> Void
    var onShowMetrics: () -> Void

    var body: some View {
        Grid(horizontalSpacing: 8, verticalSpacing: 8) {
            GridRow {
                controlTile(
                    title: "End",
                    symbol: "xmark",
                    symbolSize: 19,
                    symbolWeight: .bold,
                    tint: BSTheme.coral
                ) {
                    onRequestEnd()
                }

                controlTile(
                    title: workout.isPaused ? "Resume" : "Pause",
                    symbol: workout.isPaused ? "play.fill" : "pause.fill",
                    symbolSize: 18,
                    symbolWeight: .semibold,
                    tint: workout.isPaused ? BSTheme.cyan : .white,
                    prominent: workout.isPaused
                ) {
                    if workout.isPaused {
                        workout.resume()
                        onShowMetrics()
                    } else {
                        // Stay here so the prominent Resume is right under the finger.
                        workout.pause()
                    }
                }
            }
            GridRow {
                controlTile(
                    title: "Lock",
                    symbol: "drop.fill",
                    symbolSize: 19,
                    symbolWeight: .semibold,
                    tint: BSTheme.cyan
                ) {
                    // Show Metrics first: Water Lock blocks touch, so swiping there afterwards is impossible.
                    onShowMetrics()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                        WKInterfaceDevice.current().enableWaterLock()
                    }
                }

                if ble.isConnected {
                    bikeStatus
                } else {
                    controlTile(
                        title: "Reconnect",
                        symbol: "arrow.clockwise",
                        symbolSize: 18,
                        symbolWeight: .semibold,
                        tint: BSTheme.coral
                    ) {
                        ble.retryScan()
                    }
                }
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .containerBackground(BSTheme.obsidian, for: .tabView)
        .disabled(workout.isEnding)
    }

    /// Plain, non-interactive status (no button chrome) while the bike is connected.
    private var bikeStatus: some View {
        VStack(spacing: 3) {
            Image(systemName: "bicycle")
                .font(.system(size: 17, weight: .medium))
                .frame(width: 26, height: 22)
                .foregroundStyle(BSTheme.cyan.opacity(0.85))
            Text("\(ble.bikeName ?? ble.savedBikeName ?? "Bike") ✓")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white.opacity(0.9))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            if ble.isSendingHeartRate {
                Label("HR", systemImage: "heart.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(BSTheme.coral)
                    .lineLimit(1)
            } else if !ble.hasFreshTelemetry {
                Text("Waiting for data")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(BSTheme.mist)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            "\(ble.bikeName ?? ble.savedBikeName ?? "Bike") connected"
                + (ble.isSendingHeartRate ? ", sharing heart rate" : (!ble.hasFreshTelemetry ? ", waiting for data" : ""))
        )
    }

    private func controlTile(
        title: String,
        symbol: String,
        symbolSize: CGFloat,
        symbolWeight: Font.Weight,
        tint: Color,
        prominent: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.system(size: symbolSize, weight: symbolWeight))
                    .frame(width: 26, height: 24)
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .foregroundStyle(prominent ? BSTheme.obsidian : tint)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.roundedRectangle(radius: 18))
        .tint(tint)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(prominent ? tint : Color.clear)
        )
    }
}

// MARK: - 5. Saving / Save Failure

private struct RideFinishingView: View {
    let phase: RideFinishPhase
    let durationSeconds: TimeInterval
    let onRetry: () -> Void
    let onDiscard: () -> Void

    private var failureMessage: String? {
        if case .failed(let message) = phase { return message }
        return nil
    }

    var body: some View {
        VStack(spacing: 8) {
            if failureMessage == nil {
                ProgressView()
                    .tint(BSTheme.cyan)
                Text("Saving…")
                    .font(.headline)
                    .foregroundStyle(.white)
                Text(formatRideDuration(durationSeconds))
                    .font(BSTheme.numeral(18, .semibold))
                    .foregroundStyle(BSTheme.cyan)
            } else {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(BSTheme.coral)
                Text("Ride Not Saved Yet")
                    .font(.headline)
                    .foregroundStyle(.white)
                Button("Try Again", action: onRetry)
                    .buttonStyle(.borderedProminent)
                    .tint(BSTheme.cyan)
                    .foregroundStyle(BSTheme.obsidian)
                Button("Discard", role: .destructive, action: onDiscard)
                    .buttonStyle(.bordered)
                    .tint(BSTheme.coral)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 8)
        .containerBackground(BSTheme.obsidian, for: .navigation)
        .alert(
            "Couldn't Save Ride",
            isPresented: Binding(get: { failureMessage != nil }, set: { _ in })
        ) {
            Button("Try Again", action: onRetry)
            Button("Discard", role: .destructive, action: onDiscard)
        } message: {
            Text("\(failureMessage ?? "") Discarding deletes this \(formatRideDuration(durationSeconds)) ride.")
        }
    }
}

// MARK: - 6. Post-Ride Summary

private struct RideSummaryView: View {
    @ObservedObject var workout: WorkoutManager
    @State private var effort: Int?
    @State private var effortTouched: Bool = false
    @State private var confirmDelete: Bool = false
    @ScaledMetric(relativeTo: .caption2) private var statLabelSize: CGFloat = 10
    @ScaledMetric(relativeTo: .caption2) private var statUnitSize: CGFloat = 11

    init(workout: WorkoutManager) {
        self.workout = workout
        _effort = State(initialValue: workout.lastSummary?.estimatedEffort)
    }

    private var summary: RideSummary? { workout.lastSummary }

    var body: some View {
        NavigationStack {
            ScrollView {
                if let summary {
                    content(summary)
                }
            }
            .navigationTitle("Ride Saved")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    if workout.effortSaveState == .saving {
                        ProgressView()
                    } else {
                        Button {
                            Task { await workout.completeSummary(effort: effort) }
                        } label: {
                            Image(systemName: "checkmark")
                                .font(.system(size: 15, weight: .bold))
                        }
                        .tint(BSTheme.cyan)
                        .accessibilityLabel("Done")
                    }
                }
            }
            .alert(
                "Ride saved. Effort wasn't saved.",
                isPresented: Binding(get: { workout.effortSaveState == .failed }, set: { _ in })
            ) {
                Button("Try Again") {
                    Task { await workout.completeSummary(effort: effort) }
                }
                Button("Done", role: .cancel) {
                    workout.dismissSummaryWithoutEffort()
                }
            }
            .confirmationDialog("Delete this auto-saved ride?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete from Apple Health", role: .destructive) {
                    Task { await workout.deleteLastSavedWorkout() }
                }
                Button("Keep Ride", role: .cancel) {}
            }
            .containerBackground(
                LinearGradient(
                    colors: [BSTheme.cyan.opacity(0.24), BSTheme.obsidian],
                    startPoint: .top,
                    endPoint: .bottom
                ),
                for: .navigation
            )
        }
    }

    private func content(_ summary: RideSummary) -> some View {
        let distance = summary.distanceMeters.map { RideFormatting.distanceParts(meters: $0) }
        return VStack(alignment: .leading, spacing: 4) {
            Text(formatRideDuration(summary.durationSeconds))
                .font(BSTheme.numeral(20, .bold))
                .foregroundStyle(BSTheme.cyan)
                .accessibilityLabel("Duration")
                .accessibilityValue(RideFormatting.spokenDuration(summary.durationSeconds))

            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 3) {
                GridRow {
                    summaryStat(summary.avgWatts.map(String.init) ?? noData,
                                unit: summary.avgWatts != nil ? "W" : nil,
                                label: "AVG PWR", tint: .white,
                                spoken: "Average power", spokenUnit: "watts")
                    summaryStat(summary.avgHeartRate.map(String.init) ?? noData,
                                unit: nil, label: "AVG HR", tint: BSTheme.coral,
                                spoken: "Average heart rate", spokenUnit: "beats per minute")
                }
                GridRow {
                    summaryStat(distance?.value ?? noData, unit: distance?.unit,
                                label: "DIST", tint: BSTheme.cyan,
                                spoken: "Distance", spokenUnit: distance?.unit ?? "")
                    summaryStat("\(summary.activeCalories)", unit: nil,
                                label: RideFormatting.calorieLabel(), tint: .white,
                                spoken: "Active energy", spokenUnit: RideFormatting.calorieUnit())
                }
            }

            if summary.supportsEffort {
                EffortControl(
                    score: Binding(
                        get: { effort },
                        set: { newValue in
                            effort = newValue
                            effortTouched = true
                        }
                    ),
                    isEstimated: !effortTouched && effort != nil
                )
            }

            if summary.measurementsIncomplete {
                Label("Some measurements weren't saved", systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(amber)
                    .lineLimit(2)
                    .padding(.top, 2)
            }

            if summary.endReason.isAutomatic {
                Text(summary.endReason.summaryBannerTitle)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(BSTheme.mist)
                    .lineLimit(2)
                    .padding(.top, 4)

                Button("Delete Ride", role: .destructive) {
                    confirmDelete = true
                }
                .font(.footnote.weight(.semibold))
                .frame(maxWidth: .infinity)
                .buttonStyle(.bordered)
                .tint(BSTheme.coral)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 6)
        .padding(.bottom, 4)
    }

    private func summaryStat(
        _ value: String,
        unit: String?,
        label: String,
        tint: Color,
        spoken: String,
        spokenUnit: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value)
                    .font(BSTheme.numeral(17, .bold))
                    .foregroundStyle(tint)
                if let unit {
                    Text(unit)
                        .font(.system(size: statUnitSize, weight: .semibold, design: .rounded))
                        .foregroundStyle(BSTheme.mist)
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.8)

            Text(label)
                .font(.system(size: statLabelSize, weight: .semibold))
                .foregroundStyle(BSTheme.mist)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
        .accessibilityValue(value == noData ? "no data" : [value, spokenUnit].filter { !$0.isEmpty }.joined(separator: " "))
    }
}

/// Effort 1–10: 44 pt −/+ targets, tap the score to focus and turn the Digital Crown,
/// VoiceOver adjustable. `nil` means "Rate Effort" (nothing is written unless the rider sets it).
private struct EffortControl: View {
    @Binding var score: Int?
    let isEstimated: Bool
    @FocusState private var isFocused: Bool
    @State private var crownValue: Double = 5
    @ScaledMetric(relativeTo: .caption2) private var captionSize: CGFloat = 11

    private func tint(for score: Int) -> Color {
        switch score {
        case ...3: return BSTheme.cyan
        case 4...6: return amber
        case 7...8: return Color.orange
        default: return BSTheme.coral
        }
    }

    private var caption: String {
        guard let score else { return "Rate Effort" }
        let label = EffortEstimator.label(for: score)
        return isEstimated ? "Est. · \(label)" : "Effort · \(label)"
    }

    var body: some View {
        HStack(spacing: 0) {
            stepButton(symbol: "minus", enabled: (score ?? 2) > 1) { adjust(by: -1) }

            VStack(spacing: 0) {
                if let score {
                    HStack(alignment: .firstTextBaseline, spacing: 2) {
                        Text("\(score)")
                            .font(BSTheme.numeral(19, .bold))
                            .foregroundStyle(tint(for: score))
                        Text("/10")
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                            .foregroundStyle(BSTheme.mist)
                    }
                } else {
                    Text(noData)
                        .font(BSTheme.numeral(19, .bold))
                        .foregroundStyle(BSTheme.mist)
                }
                Text(caption)
                    .font(.system(size: max(11, captionSize), weight: .semibold))
                    .foregroundStyle(isFocused ? BSTheme.cyan : BSTheme.mist)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
            .onTapGesture { isFocused = true }

            stepButton(symbol: "plus", enabled: (score ?? 0) < 10) { adjust(by: 1) }
        }
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.white.opacity(0.08))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(BSTheme.cyan.opacity(isFocused ? 0.9 : 0), lineWidth: 1.5)
        )
        .focusable(true)
        .focused($isFocused)
        .digitalCrownRotation(
            $crownValue,
            from: 1,
            through: 10,
            by: 1,
            sensitivity: .low,
            isContinuous: false,
            isHapticFeedbackEnabled: true
        )
        .onAppear { crownValue = Double(score ?? 5) }
        .onChange(of: crownValue) { _, newValue in
            guard isFocused else { return }
            let next = EffortEstimator.clamp(Int(newValue.rounded()))
            if next != score { score = next }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Effort")
        .accessibilityValue(accessibilityValue)
        .accessibilityHint("Swipe up or down to adjust")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: adjust(by: 1)
            case .decrement: adjust(by: -1)
            @unknown default: break
            }
        }
    }

    private var accessibilityValue: String {
        guard let score else { return "Not rated" }
        let label = EffortEstimator.label(for: score)
        return "\(score) of 10, \(label)" + (isEstimated ? ", estimated" : "")
    }

    private func adjust(by delta: Int) {
        let next = score.map { EffortEstimator.clamp($0 + delta) } ?? 5
        guard next != score else { return }
        WKInterfaceDevice.current().play(.click)
        score = next
        crownValue = Double(next)
    }

    private func stepButton(symbol: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .bold))
                .frame(width: 30, height: 30)
                .background(Circle().fill(Color.white.opacity(enabled ? 0.16 : 0.05)))
                .foregroundStyle(enabled ? .white : BSTheme.mist.opacity(0.4))
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityHidden(true)
    }
}

// MARK: - 7. Auto-End Overlay & Settings

private struct AutoEndOverlayView: View {
    let banner: AutoEndBannerState
    let dimmed: Bool
    let onSaveNow: () -> Void
    let onSecondary: () -> Void

    private var titleText: String {
        switch banner.kind {
        case .inactivityNudge:
            return "Still riding?"
        case .bikeFinished(let source, let isDiscarded):
            return isDiscarded ? "Bike ride ended" : source.label
        }
    }

    private var secondaryLabel: String {
        switch banner.kind {
        case .inactivityNudge:
            return "Keep Paused"
        case .bikeFinished:
            return "Keep Riding"
        }
    }

    private var accentColor: Color {
        switch banner.kind {
        case .inactivityNudge:
            return amber
        case .bikeFinished:
            return BSTheme.cyan
        }
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1.0)) { context in
            let remaining = max(0, Int(ceil(banner.deadline.timeIntervalSince(context.date))))
            let countdown = formatCountdown(remaining)
            let isUnreliableCadence = dimmed || context.cadence > .seconds

            VStack(spacing: 4) {
                Text(titleText)
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.white.opacity(dimmed ? 0.8 : 1.0))
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)

                if isUnreliableCadence {
                    Text("Saving soon")
                        .font(.system(size: 22, weight: .bold, design: .rounded))
                        .foregroundStyle(accentColor.opacity(0.75))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                } else {
                    Text("Saving in \(countdown)")
                        .font(BSTheme.numeral(22, .bold))
                        .foregroundStyle(accentColor)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }

                if !dimmed {
                    if case .inactivityNudge = banner.kind {
                        Text("Pedal to keep riding")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(BSTheme.mist)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }

                    Spacer(minLength: 4)

                    VStack(spacing: 8) {
                        Button(action: onSaveNow) {
                            Text("Save Now")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(BSTheme.obsidian)
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(accentColor)

                        Button(action: onSecondary) {
                            Text(secondaryLabel)
                                .font(.system(size: 14, weight: .semibold))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .tint(.white)
                    }
                }
            }
            .padding(.horizontal, 6)
            .padding(.bottom, 2)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                (dimmed ? Color.black : BSTheme.obsidian)
                    .overlay(alignment: .top) {
                        if !dimmed {
                            LinearGradient(
                                colors: [accentColor.opacity(0.22), .clear],
                                startPoint: .top,
                                endPoint: .center
                            )
                        }
                    }
                    .ignoresSafeArea()
            }
            .dynamicTypeSize(...DynamicTypeSize.xLarge)
            .accessibilityAddTraits(.isModal)
        }
    }

    private func formatCountdown(_ seconds: Int) -> String {
        let mins = seconds / 60
        let secs = seconds % 60
        return String(format: "%d:%02d", mins, secs)
    }
}

private struct AutoStopSettingsView: View {
    @ObservedObject var workout: WorkoutManager
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Toggle("Auto-Pause", isOn: Binding(
                    get: { workout.autoSettings.autoPauseEnabled },
                    set: { value in
                        var updated = workout.autoSettings
                        updated.autoPauseEnabled = value
                        workout.updateAutoSettings(updated)
                    }
                ))

                Picker("Auto-Save After", selection: Binding(
                    get: { workout.autoSettings.autoEndMinutes },
                    set: { value in
                        var updated = workout.autoSettings
                        updated.autoEndMinutes = value
                        workout.updateAutoSettings(updated)
                    }
                )) {
                    Text("Off").tag(0)
                    Text("5 min").tag(5)
                    Text("10 min").tag(10)
                    Text("15 min").tag(15)
                }

                Toggle("Follow Bike Finish", isOn: Binding(
                    get: { workout.autoSettings.followBikeFinish },
                    set: { value in
                        var updated = workout.autoSettings
                        updated.followBikeFinish = value
                        workout.updateAutoSettings(updated)
                    }
                ))
            }
            .navigationTitle("Auto-Stop")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
