import CoreLocation
import SwiftUI

struct SpoofTimerView: View {
    @EnvironmentObject private var timerController: SpoofTimerController
    @EnvironmentObject private var session: SpoofSession
    @EnvironmentObject private var pairing: PairingStore
    @StateObject private var reverseGeocoder = ReverseGeocoder()

    @State private var unlimited = false
    @State private var showCustomPicker = false
    @State private var showCoordinateSheet = false
    @State private var pendingPointChange: CLLocationCoordinate2D?
    @State private var showMoveConfirmation = false
    @State private var actionError: String?

    private let presets: [(label: String, seconds: TimeInterval)] = [
        ("30 sec", 30),
        ("1 min", 60),
        ("5 min", 300),
        ("15 min", 900),
        ("30 min", 1800),
        ("1 hr", 3600)
    ]

    var body: some View {
        VStack(spacing: 16) {
            headerRow

            if !isTimerActive {
                Picker("Duration", selection: $unlimited) {
                    Text("Countdown").tag(false)
                    Text("Unlimited").tag(true)
                }
                .pickerStyle(.segmented)
            }
            if unlimited {
                Label("No time limit", systemImage: "infinity")
                    .font(.title2.bold())
                Text("Locus will keep trying to stay connected until you tap Stop. iOS may suspend it while locked or in the background.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                countdownDisplay
                if isTimerActive { progressBar }
            }

            targetLocationInfo

            if !unlimited && !isTimerActive { presetChipsSection }

            if unlimited && session.isSpoofing {
                Button("Stop Spoofing", role: .destructive) {
                    session.stop(pairing: pairing)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
            } else {
                actionButtonsSection
                    .disabled(timerController.isClearing)
            }

            if !session.isSpoofing, let errorMsg = timerError {
                errorBanner(errorMsg)
            }

            if !session.isSpoofing, let finishMsg = timerController.finishedMessage {
                finishedBanner(finishMsg)
            }
        }
        .padding(18)
        .locusGlass(.regular, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
        .onAppear {
            unlimited = session.isSpoofing && !isTimerActive
            updateGeocoding()
        }
        .onChange(of: session.pin?.latitude) { _, _ in
            handlePinChanged()
        }
        .onChange(of: session.pin?.longitude) { _, _ in
            handlePinChanged()
        }
        .sheet(isPresented: $showCustomPicker) {
            CustomDurationPickerSheet(initialDuration: timerController.userSelectedDuration) { newDuration in
                timerController.setDuration(newDuration)
            }
            .presentationDetents([.large])
        }
        .sheet(isPresented: $showCoordinateSheet) {
            ManualCoordinateSheet(initialCoordinate: session.pin) { newCoord in
                session.pin = newCoord
                handlePinChanged()
            }
        }
        .alert("Move simulated location?", isPresented: $showMoveConfirmation) {
            Button("Move Now", role: .none) {
                if let target = pendingPointChange {
                    Task {
                        do {
                            try await timerController.updateSimulatedCoordinate(
                                to: target,
                                pairingPath: pairing.pairingPath,
                                deviceIP: TunnelConfig.targetIP
                            )
                            session.cancelRoute()
                            session.track(target, pairing: pairing)
                        } catch {
                            actionError = error.localizedDescription
                        }
                    }
                }
                pendingPointChange = nil
            }
            Button("Cancel", role: .cancel) {
                if let active = timerController.activeCoordinate {
                    session.pin = active
                }
                pendingPointChange = nil
            }
        } message: {
            Text("The countdown will continue at the new location.")
        }
        .alert("Error", isPresented: Binding(
            get: { actionError != nil },
            set: { if !$0 { actionError = nil } }
        )) {
            Button("OK", role: .cancel) { actionError = nil }
        } message: {
            Text(actionError ?? "")
        }
    }

    // MARK: - Subviews

    private var headerRow: some View {
        HStack {
            Text("Spoofing Timer")
                .font(.headline.weight(.semibold))
                .foregroundStyle(.primary)

            Spacer()

            statusBadge
        }
    }

    private var statusBadge: some View {
        let (color, text) = statusBadgeInfo
        return HStack(spacing: 6) {
            Circle()
                .fill(color)
                .frame(width: 8, height: 8)
            Text(text)
                .font(.caption.weight(.semibold))
                .foregroundStyle(color)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Capsule().fill(color.opacity(0.12)))
        .accessibilityLabel("Timer status: \(text)")
    }

    private var statusBadgeInfo: (Color, String) {
        if session.status == .reconnecting { return (LocusTheme.statusWarn, "Reconnecting…") }
        if unlimited { return session.isSpoofing ? (LocusTheme.statusGood, "Active") : (.secondary, "Ready") }
        switch timerController.state {
        case .idle:
            return (.secondary, "Idle")
        case .running:
            return (LocusTheme.statusGood, "Running")
        case .paused:
            return (LocusTheme.statusWarn, "Paused")
        case .finished:
            return (LocusTheme.accent, "Finished")
        case .failed:
            return (LocusTheme.danger, "Error")
        }
    }

    private var countdownDisplay: some View {
        Text(formattedRemainingTime)
            .font(.system(size: 44, weight: .bold, design: .monospaced))
            .foregroundStyle(.primary)
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .accessibilityLabel("Time remaining: \(formattedRemainingTime)")
    }

    private var progressBar: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(0.08))
                    .frame(height: 8)

                Capsule()
                    .fill(progressColor)
                    .frame(width: max(0, min(proxy.size.width, proxy.size.width * CGFloat(timerController.progress))), height: 8)
                    .animation(.easeInOut(duration: 0.25), value: timerController.progress)
            }
        }
        .frame(height: 8)
    }

    private var progressColor: Color {
        switch timerController.state {
        case .running: return LocusTheme.statusGood
        case .paused: return LocusTheme.statusWarn
        case .failed: return LocusTheme.danger
        default: return LocusTheme.accent
        }
    }

    private var targetLocationInfo: some View {
        VStack(spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: "mappin.and.ellipse")
                    .font(.caption)
                    .foregroundStyle(LocusTheme.accent)

                if let coord = targetCoordinate {
                    Text(String(format: "%.5f, %.5f", coord.latitude, coord.longitude))
                        .font(.caption.monospaced())
                        .foregroundStyle(.primary)

                    Button {
                        showCoordinateSheet = true
                    } label: {
                        Image(systemName: "pencil.circle")
                            .font(.caption)
                            .foregroundStyle(LocusTheme.accent)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Edit coordinates manually")
                } else {
                    Text("Choose a point on the map")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()
            }

            if let placeName = reverseGeocoder.placeName {
                Text(placeName)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 4)
    }

    private var presetChipsSection: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(presets, id: \.seconds) { preset in
                    let isSelected = abs(timerController.userSelectedDuration - preset.seconds) < 0.5
                    Button {
                        timerController.setDuration(preset.seconds)
                    } label: {
                        Text(preset.label)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(isSelected ? .black : .primary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(
                                Capsule().fill(isSelected ? LocusTheme.accent : Color.primary.opacity(0.08))
                            )
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(isTimerActive)
                    .accessibilityLabel("Set duration to \(preset.label)")
                }

                Button {
                    showCustomPicker = true
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "slider.horizontal.3")
                        Text("Custom")
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Capsule().fill(Color.primary.opacity(0.08)))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(isTimerActive)
                .accessibilityLabel("Set a custom duration")
            }
        }
    }

    private var actionButtonsSection: some View {
        VStack(spacing: 10) {
            // Adjust buttons row: -1 min, +1 min
            if isTimerActive {
                HStack(spacing: 12) {
                    Button {
                        timerController.adjustRemaining(by: -60)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "minus.circle")
                            Text("-1 min")
                        }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(canDecreaseTime ? .primary : .secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(Capsule().fill(Color.primary.opacity(0.08)))
                    }
                    .buttonStyle(.plain)
                    .disabled(!canDecreaseTime)
                    .accessibilityLabel("Subtract one minute")

                    Button {
                        timerController.adjustRemaining(by: 60)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "plus.circle")
                            Text("+1 min")
                        }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(Capsule().fill(Color.primary.opacity(0.08)))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Add one minute")
                }
            }

            // Main controls: Start, Pause/Resume, Stop
            HStack(spacing: 10) {
                switch timerController.state {
                case .idle, .finished, .failed:
                    Button {
                        startTimer()
                    } label: {
                        HStack {
                            Image(systemName: "play.fill")
                            Text(unlimited ? "Start Spoofing" : "Start Timer")
                        }
                        .font(.headline.weight(.bold))
                        .foregroundStyle(.black)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(Capsule().fill(LocusTheme.accent))
                    }
                    .buttonStyle(.plain)
                    .disabled(targetCoordinate == nil || !pairing.hasPairingFile)
                    .accessibilityLabel(unlimited ? "Start unlimited spoofing" : "Start spoofing timer")

                case .running:
                    Button {
                        timerController.pause()
                    } label: {
                        HStack {
                            Image(systemName: "pause.fill")
                            Text("Pause")
                        }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(Capsule().fill(Color.primary.opacity(0.12)))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Pause timer")

                    Button {
                        Task { await timerController.stop() }
                    } label: {
                        HStack {
                            Image(systemName: "stop.fill")
                            Text("Stop")
                        }
                        .font(.headline.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(Capsule().fill(LocusTheme.danger))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Stop the timer and restore real location")

                case .paused:
                    Button {
                        timerController.resume(
                            pairingPath: pairing.pairingPath,
                            deviceIP: TunnelConfig.targetIP
                        )
                    } label: {
                        HStack {
                            Image(systemName: "play.fill")
                            Text("Resume")
                        }
                        .font(.headline.weight(.bold))
                        .foregroundStyle(.black)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(Capsule().fill(LocusTheme.accent))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Resume timer")

                    Button {
                        Task { await timerController.stop() }
                    } label: {
                        HStack {
                            Image(systemName: "stop.fill")
                            Text("Stop")
                        }
                        .font(.headline.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(Capsule().fill(LocusTheme.danger))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Stop the timer and restore real location")
                }
            }
        }
    }

    private func errorBanner(_ message: String) -> some View {
        HStack {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(LocusTheme.danger)

            VStack(alignment: .leading, spacing: 2) {
                Text("Could not restore location")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.primary)
                Text(message)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button {
                Task {
                    await timerController.retryClearManual()
                }
            } label: {
                Text(timerController.isClearing ? "Restoring…" : "Retry")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(LocusTheme.danger))
            }
            .buttonStyle(.plain)
            .disabled(timerController.isClearing)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12).fill(LocusTheme.danger.opacity(0.15)))
    }

    private func finishedBanner(_ message: String) -> some View {
        HStack {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(LocusTheme.statusGood)
            Text(message)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
            Spacer()
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12).fill(LocusTheme.statusGood.opacity(0.15)))
    }

    // MARK: - Helpers

    private var targetCoordinate: CLLocationCoordinate2D? {
        isTimerActive ? (session.simulated ?? timerController.activeCoordinate) : (session.pin ?? session.simulated)
    }

    private var isTimerActive: Bool {
        switch timerController.state {
        case .running, .paused: return true
        default: return false
        }
    }

    private var canDecreaseTime: Bool {
        timerController.remainingSeconds > 10
    }

    private var timerError: String? {
        if case .failed(let err) = timerController.state {
            return err
        }
        return nil
    }

    private var formattedRemainingTime: String {
        let total = Int(ceil(isTimerActive ? timerController.remainingSeconds : timerController.userSelectedDuration))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let seconds = total % 60

        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        } else {
            return String(format: "%02d:%02d", minutes, seconds)
        }
    }

    private func startTimer() {
        guard let coord = targetCoordinate else {
            actionError = "Choose a point on the map first."
            return
        }

        guard pairing.hasPairingFile else {
            actionError = "Import an RPPairing file in Settings."
            return
        }

        if unlimited {
            session.teleport(to: coord, pairing: pairing)
            if let message = session.lastError { actionError = message }
            return
        }

        Task {
            do {
                try await timerController.start(
                    duration: timerController.userSelectedDuration,
                    coordinate: coord,
                    pairingPath: pairing.pairingPath,
                    deviceIP: TunnelConfig.targetIP
                )
                session.track(coord, pairing: pairing)
            } catch {
                actionError = error.localizedDescription
            }
        }
    }

    private func handlePinChanged() {
        guard isTimerActive, let newPin = session.pin else {
            updateGeocoding()
            return
        }

        if let active = timerController.activeCoordinate {
            let latDiff = abs(active.latitude - newPin.latitude)
            let lonDiff = abs(active.longitude - newPin.longitude)
            if latDiff > 0.0001 || lonDiff > 0.0001 {
                pendingPointChange = newPin
                showMoveConfirmation = true
            }
        }
        updateGeocoding()
    }

    private func updateGeocoding() {
        reverseGeocoder.reverseGeocode(targetCoordinate)
    }
}
