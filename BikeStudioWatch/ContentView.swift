import SwiftUI
import WatchKit

private enum RidePage: Hashable {
    case controls
    case metrics
    case nowPlaying
}

struct ContentView: View {
    @ObservedObject var workout: WorkoutManager
    @ObservedObject var ble: BikeBleBridge
    @State private var ridePage: RidePage = .metrics

    var body: some View {
        Group {
            if workout.isRunning {
                TabView(selection: $ridePage) {
                    ControlsPage(workout: workout, ble: ble) {
                        withAnimation(.snappy) { ridePage = .metrics }
                    }
                    .tag(RidePage.controls)

                    MetricsPage(workout: workout, ble: ble)
                        .tag(RidePage.metrics)

                    NowPlayingView()
                        .tag(RidePage.nowPlaying)
                }
                .tabViewStyle(.page(indexDisplayMode: .automatic))
                .onAppear {
                    #if DEBUG
                    if BikeStudioWatchApp.requestedDemoScreen == "controls" {
                        ridePage = .controls
                        return
                    }
                    #endif
                    ridePage = .metrics
                }
            } else if let summary = workout.lastSummary {
                RideSummaryView(
                    summary: summary,
                    onUpdateEffort: { score in
                        workout.updateSavedEffort(to: score)
                    },
                    onDelete: {
                        Task { await workout.deleteLastSavedWorkout() }
                    },
                    onDone: {
                        workout.dismissSummary()
                        ble.resumeIfNeeded()
                    }
                )
            } else if ble.isPickingBike || (ble.savedBikeName == nil && !ble.isConnected) {
                BikePickerView(ble: ble)
            } else {
                IdleView(workout: workout, ble: ble)
            }
        }
    }
}

// MARK: - 1. Bike Picker

private struct BikePickerView: View {
    @ObservedObject var ble: BikeBleBridge

    var body: some View {
        NavigationStack {
            Group {
                if ble.discoveredBikes.isEmpty {
                    ContentUnavailableView {
                        if ble.scanTimedOut {
                            Image(systemName: "bicycle")
                                .font(.system(size: 30, weight: .medium))
                                .foregroundStyle(BSTheme.coral)
                        } else {
                            BikeSearchRing(size: 50)
                        }
                    } description: {
                        VStack(spacing: 4) {
                            Text(ble.scanTimedOut
                                 ? "No Bikes Found"
                                 : (ble.scanSecondsRemaining > 0
                                    ? String(format: "Looking · %02ds", ble.scanSecondsRemaining)
                                    : "Looking for Bikes"))
                                .font(.headline.monospacedDigit())
                                .foregroundStyle(.white)
                            Text(ble.scanTimedOut
                                 ? "Pedal to wake your bike, then try again."
                                 : "Pedal to wake your bike")
                                .font(.footnote)
                                .foregroundStyle(BSTheme.mist)
                        }
                    } actions: {
                        if ble.scanTimedOut {
                            Button {
                                ble.retryScan()
                            } label: {
                                Label("Scan Again", systemImage: "arrow.clockwise")
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(BSTheme.cyan)
                            .foregroundStyle(BSTheme.obsidian)
                        }
                    }
                } else {
                    List(ble.discoveredBikes) { bike in
                        Button {
                            ble.selectBike(bike)
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "bicycle")
                                    .foregroundStyle(BSTheme.cyan)
                                    .frame(width: 20)
                                Text(bike.name)
                                    .font(.headline)
                                    .lineLimit(1)
                                Spacer(minLength: 4)
                                Image(systemName: bike.rssi >= -65 ? "wifi" : "wifi.exclamationmark")
                                    .font(.caption2)
                                    .foregroundStyle(BSTheme.mist)
                                    .frame(width: 18)
                            }
                        }
                        .listRowBackground(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(BSTheme.cyan.opacity(0.14))
                        )
                    }
                }
            }
            .navigationTitle("Bikes")
            .toolbar {
                if ble.isScanning && !ble.discoveredBikes.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        ScanRing(
                            remaining: ble.scanSecondsRemaining,
                            total: ble.scanDuration,
                            size: 28
                        )
                    }
                }
                if ble.isPickingBike && ble.savedBikeName != nil {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel", systemImage: "xmark") {
                            ble.cancelBikeSwitch()
                        }
                    }
                }
            }
            .containerBackground(
                LinearGradient(
                    colors: [(ble.scanTimedOut ? BSTheme.coral : BSTheme.cyan).opacity(0.24), BSTheme.obsidian],
                    startPoint: .top,
                    endPoint: .bottom
                ),
                for: .navigation
            )
        }
    }
}

// MARK: - 2. Idle / Ready

private struct IdleView: View {
    @ObservedObject var workout: WorkoutManager
    @ObservedObject var ble: BikeBleBridge
    @State private var showSettings: Bool = false

    private var isActivelySearching: Bool {
        !ble.isConnected && !ble.scanTimedOut && (ble.isScanning || ble.scanSecondsRemaining > 0)
    }

    private var connectionTint: Color {
        if ble.scanTimedOut && !ble.isConnected { return BSTheme.coral }
        if ble.isConnected { return BSTheme.cyan }
        return isActivelySearching ? BSTheme.radar : BSTheme.mist
    }

    private var statusCopy: String {
        if ble.hrInputReady { return "Connected · HR" }
        if ble.isConnected { return "Connected" }
        if ble.scanTimedOut { return "Bike Not Found" }
        if ble.scanSecondsRemaining > 0 {
            return String(format: "Searching · %02ds", ble.scanSecondsRemaining)
        }
        return "Searching…"
    }

    private var statusColor: Color {
        if ble.scanTimedOut && !ble.isConnected { return BSTheme.coral }
        if isActivelySearching { return BSTheme.cyan.opacity(0.92) }
        return BSTheme.mist
    }

    private var showLivePreview: Bool {
        ble.isConnected && (ble.telemetry.watts > 0 || ble.telemetry.cadenceRpm > 0)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // Canonical hero layout locked across Scanning, Connected, and Pedaling states
                VStack(spacing: 0) {
                    ZStack {
                        if isActivelySearching {
                            BikeSearchRing(size: 52)
                        } else {
                            Circle()
                                .stroke(connectionTint.opacity(0.28), lineWidth: 3.5)
                            Circle()
                                .trim(from: 0, to: ble.isConnected ? 1 : 0.35)
                                .stroke(connectionTint, style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                            Image(systemName: ble.scanTimedOut && !ble.isConnected ? "exclamationmark" : "bicycle")
                                .font(.system(size: 21, weight: .semibold))
                                .foregroundStyle(connectionTint)
                        }
                    }
                    .frame(width: 52, height: 52)

                    Text(ble.bikeName ?? ble.savedBikeName ?? "Indoor Bike")
                        .font(.headline)
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .padding(.top, 5)

                    Text(statusCopy)
                        .font(.system(size: 12, weight: .medium).monospacedDigit())
                        .foregroundStyle(statusColor)
                        .lineLimit(1)
                        .padding(.top, 2)

                    // Fixed-height live telemetry slot so identity group never jumps when pedaling starts
                    HStack(spacing: 12) {
                        HStack(alignment: .firstTextBaseline, spacing: 2) {
                            Text("\(Int(ble.powerRolling3s.rounded()))")
                                .font(BSTheme.numeral(15, .semibold))
                            Text("W")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(BSTheme.mist)
                        }
                        HStack(alignment: .firstTextBaseline, spacing: 2) {
                            Text("\(Int(ble.telemetry.cadenceRpm.rounded()))")
                                .font(BSTheme.numeral(15, .semibold))
                            Text("RPM")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(BSTheme.mist)
                        }
                    }
                    .foregroundStyle(BSTheme.cyan)
                    .frame(height: 18)
                    .padding(.top, 4)
                    .opacity(showLivePreview ? 1 : 0)
                    .accessibilityHidden(!showLivePreview)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .animation(.easeInOut(duration: 0.2), value: showLivePreview)

                if let err = workout.errorMessage {
                    Text(err)
                        .font(.caption2)
                        .foregroundStyle(BSTheme.coral)
                        .lineLimit(1)
                        .padding(.bottom, 4)
                }

                Button {
                    Task { await workout.startRide() }
                } label: {
                    Label("Start Ride", systemImage: "play.fill")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(BSTheme.cyan)
                .foregroundStyle(BSTheme.obsidian)
                .disabled(workout.isEnding)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, 6)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if !ble.isConnected && ble.scanTimedOut {
                        Button {
                            ble.retryScan()
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .tint(BSTheme.coral)
                        .accessibilityLabel("Retry Scan")
                    } else {
                        Button {
                            showSettings = true
                        } label: {
                            Image(systemName: "gearshape")
                        }
                        .accessibilityLabel("Auto-Stop Settings")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        ble.beginBikeSwitch()
                    } label: {
                        Image(systemName: "arrow.triangle.2.circlepath")
                    }
                    .accessibilityLabel("Switch Bike")
                }
            }
            .sheet(isPresented: $showSettings) {
                AutoStopSettingsView(workout: workout)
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
}

// MARK: - 3. Active Ride Metrics

private struct MetricsPage: View {
    @Environment(\.isLuminanceReduced) private var dimmed
    @ObservedObject var workout: WorkoutManager
    @ObservedObject var ble: BikeBleBridge

    private var powerText: String {
        ble.isConnected ? "\(Int(ble.powerRolling3s.rounded()))" : "--"
    }

    private var hrText: String {
        workout.heartRateBpm > 0 ? "\(workout.heartRateBpm)" : "--"
    }

    private var rpmText: String {
        ble.isConnected ? "\(Int(ble.telemetry.cadenceRpm.rounded()))" : "--"
    }

    private var resText: String {
        ble.isConnected ? "\(ble.telemetry.resistance)" : "--"
    }

    private var calText: String {
        "\(Int(workout.activeCalories.rounded()))"
    }

    var body: some View {
        ZStack {
            VStack(alignment: .leading, spacing: 0) {
                // Top bar: Elapsed anchor + subtle connection indicator
                HStack(alignment: .firstTextBaseline) {
                    Text(formatRideDuration(workout.elapsedSeconds))
                        .font(BSTheme.numeral(24, .semibold))
                        .foregroundStyle(workout.isPaused ? BSTheme.mist : (dimmed ? BSTheme.cyan.opacity(0.7) : BSTheme.cyan))

                    Spacer(minLength: 4)

                    if workout.isAutoPaused {
                        Text("AUTO-PAUSED")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(Color(red: 0.98, green: 0.80, blue: 0.24))
                    } else if workout.isPaused {
                        Text("PAUSED")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(BSTheme.coral)
                    } else if !ble.isConnected {
                        Label("No Bike", systemImage: "exclamationmark.triangle.fill")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(BSTheme.coral)
                    } else {
                        Image(systemName: ble.hrInputReady ? "dot.radiowaves.left.and.right" : "bicycle")
                            .font(.caption2)
                            .foregroundStyle(BSTheme.cyan.opacity(dimmed ? 0.5 : 0.75))
                    }
                }

                Spacer(minLength: 2)

                // Hero: Power (3-second rolling watts) + live HealthKit active calories
                VStack(spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(powerText)
                            .font(BSTheme.numeral(dimmed ? 44 : 50, .bold))
                            .foregroundStyle(dimmed ? Color.white.opacity(0.8) : .white)

                        Text("W")
                            .font(.system(size: 19, weight: .semibold, design: .rounded))
                            .foregroundStyle(BSTheme.mist)
                    }
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)

                    if workout.isAutoPaused && workout.autoEndBanner == nil {
                        Text("Pedal to resume")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Color(red: 0.98, green: 0.80, blue: 0.24).opacity(dimmed ? 0.7 : 0.95))
                            .lineLimit(1)
                    } else {
                        HStack(alignment: .firstTextBaseline, spacing: 3) {
                            Image(systemName: "flame.fill")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(Color.orange.opacity(dimmed ? 0.65 : 0.95))
                            Text(calText)
                                .font(BSTheme.numeral(15, .semibold))
                                .foregroundStyle(dimmed ? Color.white.opacity(0.7) : .white.opacity(0.92))
                            Text("CAL")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(BSTheme.mist)
                        }
                        .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .center)

                Spacer(minLength: 4)

                // Bottom equal-thirds metric strip: centered BPM · RPM · RES
                HStack(alignment: .top, spacing: 0) {
                    metricColumn(value: hrText, unit: "BPM", tint: BSTheme.coral)
                    metricColumn(value: rpmText, unit: "RPM", tint: BSTheme.cyan)
                    metricColumn(value: resText, unit: "RES", tint: .white)
                }
                .padding(.bottom, 6)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .padding(.horizontal, 8)
            .padding(.top, 2)

            if let banner = workout.autoEndBanner {
                AutoEndOverlayCard(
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
            }
        }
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

    private func metricColumn(
        value: String,
        unit: String,
        tint: Color
    ) -> some View {
        VStack(spacing: 2) {
            Text(value)
                .font(BSTheme.numeral(22, .bold))
                .foregroundStyle(dimmed ? tint.opacity(0.7) : tint)
                .lineLimit(1)

            Text(unit)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(BSTheme.mist)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
    }
}

// MARK: - 4. Sweaty-Finger Controls Grid

private struct ControlsPage: View {
    @ObservedObject var workout: WorkoutManager
    @ObservedObject var ble: BikeBleBridge
    var onResumeAction: () -> Void
    @State private var confirmEnd: Bool = false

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
                    confirmEnd = true
                }

                controlTile(
                    title: workout.isPaused ? "Resume" : "Pause",
                    symbol: workout.isPaused ? "play.fill" : "pause.fill",
                    symbolSize: 18,
                    symbolWeight: .semibold,
                    tint: workout.isPaused ? BSTheme.cyan : .white
                ) {
                    workout.togglePause()
                    onResumeAction()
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
                    WKInterfaceDevice.current().enableWaterLock()
                }

                if ble.isConnected {
                    VStack(spacing: 4) {
                        Image(systemName: "antenna.radiowaves.left.and.right")
                            .font(.system(size: 18, weight: .medium))
                            .frame(width: 26, height: 24)
                            .foregroundStyle(BSTheme.cyan.opacity(0.85))
                        Text("Bike OK")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(BSTheme.mist)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .fill(Color.white.opacity(0.06))
                    )
                } else {
                    controlTile(
                        title: "Retry",
                        symbol: "antenna.radiowaves.left.and.right",
                        symbolSize: 18,
                        symbolWeight: .medium,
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
        .containerBackground(BSTheme.obsidian, for: .tabView)
        .disabled(workout.isEnding)
        .confirmationDialog("End this ride?", isPresented: $confirmEnd, titleVisibility: .visible) {
            Button("Save Ride") {
                Task { await workout.endRide(save: true) }
            }
            Button("Discard Ride", role: .destructive) {
                Task { await workout.endRide(save: false) }
            }
            Button("Keep Riding", role: .cancel) {}
        } message: {
            Text("\(formatRideDuration(workout.elapsedSeconds)) · \(Int(workout.activeCalories)) kcal")
        }
    }

    private func controlTile(
        title: String,
        symbol: String,
        symbolSize: CGFloat,
        symbolWeight: Font.Weight,
        tint: Color,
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
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.roundedRectangle(radius: 18))
        .tint(tint)
    }
}

// MARK: - 5. Post-Ride Summary

private struct RideSummaryView: View {
    let summary: RideSummary
    let onUpdateEffort: (Int) -> Void
    let onDelete: () -> Void
    let onDone: () -> Void
    @State private var confirmDelete: Bool = false

    private func effortLabel(for score: Int) -> String {
        switch score {
        case ...3: return "Easy"
        case 4...6: return "Moderate"
        case 7...8: return "Hard"
        default: return "All Out"
        }
    }

    private func effortTint(for score: Int) -> Color {
        switch score {
        case ...3: return BSTheme.cyan
        case 4...6: return Color(red: 0.98, green: 0.80, blue: 0.24)
        case 7...8: return Color.orange
        default: return BSTheme.coral
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if summary.endReason.isAutomatic {
                        HStack(spacing: 5) {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(BSTheme.cyan)
                            Text(summary.endReason.summaryBannerTitle)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.white)
                                .lineLimit(2)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(BSTheme.cyan.opacity(0.16))
                        )
                    }

                    Text(formatRideDuration(summary.durationSeconds))
                        .font(BSTheme.numeral(24, .bold))
                        .foregroundStyle(BSTheme.cyan)

                    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                        GridRow {
                            summaryStat(summary.avgWatts.map { "\($0)" } ?? "--", unit: summary.avgWatts != nil ? "W" : nil, label: "AVG PWR", tint: .white)
                            summaryStat(summary.avgHeartRate.map { "\($0)" } ?? "--", unit: nil, label: "AVG BPM", tint: BSTheme.coral)
                        }
                        GridRow {
                            summaryStat(String(format: "%.2f", summary.distanceMiles), unit: "mi", label: "DIST", tint: BSTheme.cyan)
                            summaryStat("\(summary.activeCalories)", unit: nil, label: "KCAL", tint: .white)
                        }
                    }

                    if let score = summary.effortScore {
                        HStack(spacing: 6) {
                            Button {
                                guard score > 1 else { return }
                                WKInterfaceDevice.current().play(.click)
                                onUpdateEffort(score - 1)
                            } label: {
                                Image(systemName: "minus")
                                    .font(.system(size: 13, weight: .bold))
                                    .frame(width: 28, height: 28)
                            }
                            .buttonStyle(.plain)
                            .background(Circle().fill(Color.white.opacity(score > 1 ? 0.14 : 0.05)))
                            .foregroundStyle(score > 1 ? .white : BSTheme.mist.opacity(0.4))
                            .disabled(score <= 1)

                            Spacer(minLength: 2)

                            VStack(spacing: 0) {
                                HStack(alignment: .firstTextBaseline, spacing: 2) {
                                    Text("\(score)")
                                        .font(BSTheme.numeral(17, .bold))
                                        .foregroundStyle(effortTint(for: score))
                                    Text("/10")
                                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                                        .foregroundStyle(BSTheme.mist)
                                }
                                Text("EFFORT · \(effortLabel(for: score).uppercased())")
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(BSTheme.mist)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.8)
                            }

                            Spacer(minLength: 2)

                            Button {
                                guard score < 10 else { return }
                                WKInterfaceDevice.current().play(.click)
                                onUpdateEffort(score + 1)
                            } label: {
                                Image(systemName: "plus")
                                    .font(.system(size: 13, weight: .bold))
                                    .frame(width: 28, height: 28)
                            }
                            .buttonStyle(.plain)
                            .background(Circle().fill(Color.white.opacity(score < 10 ? 0.14 : 0.05)))
                            .foregroundStyle(score < 10 ? .white : BSTheme.mist.opacity(0.4))
                            .disabled(score >= 10)
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 5)
                        .background(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(Color.white.opacity(0.08))
                        )
                    }

                    Button("Done", action: onDone)
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .buttonStyle(.borderedProminent)
                        .tint(BSTheme.cyan)
                        .foregroundStyle(BSTheme.obsidian)
                        .padding(.top, 2)

                    if summary.endReason.isAutomatic {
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
            .navigationTitle("Ride Saved")
            .confirmationDialog("Delete this auto-saved ride?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete from Apple Health", role: .destructive, action: onDelete)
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

    private func summaryStat(_ value: String, unit: String?, label: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value)
                    .font(BSTheme.numeral(18, .bold))
                    .foregroundStyle(tint)
                if let unit {
                    Text(unit)
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .foregroundStyle(BSTheme.mist)
                }
            }
            .lineLimit(1)

            Text(label)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(BSTheme.mist)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - 6. Auto-End Overlay & Settings

private struct AutoEndOverlayCard: View {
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
            return Color(red: 0.98, green: 0.80, blue: 0.24)
        case .bikeFinished:
            return BSTheme.cyan
        }
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1.0)) { context in
            let remaining = max(0, Int(ceil(banner.deadline.timeIntervalSince(context.date))))
            let countdown = formatCountdown(remaining)
            VStack(spacing: 6) {
                Text(titleText)
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)

                Text("Saving in \(countdown)")
                    .font(BSTheme.numeral(18, .bold))
                    .foregroundStyle(accentColor)

                Text("Pedal to keep riding")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(BSTheme.mist)
                    .lineLimit(1)

                VStack(spacing: 5) {
                    Button("Save Now", action: onSaveNow)
                        .font(.system(size: 13, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .buttonStyle(.borderedProminent)
                        .tint(BSTheme.cyan)
                        .foregroundStyle(BSTheme.obsidian)

                    Button(secondaryLabel, action: onSecondary)
                        .font(.system(size: 12, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .buttonStyle(.bordered)
                        .tint(.white)
                }
                .padding(.top, 2)
            }
            .padding(10)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(dimmed ? Color.black.opacity(0.95) : BSTheme.obsidian.opacity(0.96))
                    .overlay(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .stroke(accentColor.opacity(0.55), lineWidth: 1.5)
                    )
            )
            .padding(4)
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
