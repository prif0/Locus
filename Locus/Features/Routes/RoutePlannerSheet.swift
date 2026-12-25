import CoreLocation
import SwiftUI

struct RoutePlannerSheet: View {
    @Binding var start: CLLocationCoordinate2D?
    @Binding var end: CLLocationCoordinate2D?
    @Binding var isRouting: Bool
    @Binding var scheduled: Bool
    @Binding var arrival: Date
    var onEditEndpoints: () -> Void
    let hasRoute: Bool
    let hasDrawing: Bool
    var onBuild: () -> Void
    var onPlay: (Date?) -> Void
    var onImportGPX: () -> Void
    var onExportGPX: () -> Void
    var onUseDrawn: () -> Void

    @EnvironmentObject private var session: SpoofSession
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("Trip timing") {
                    Picker("Pace", selection: $scheduled) {
                        Text(session.travelMode.title).tag(false)
                        Text("Arrive at").tag(true)
                    }
                    .pickerStyle(.segmented)
                    if scheduled {
                        DatePicker("Arrival", selection: $arrival, in: Date.now...,
                                   displayedComponents: [.date, .hourAndMinute])
                        Text("Movement is spread over the route until this time. You’ll stay at the destination until spoofing stops.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    Button {
                        onPlay(scheduled ? arrival : nil)
                    } label: {
                        Label("Follow route", systemImage: "play.fill")
                    }
                    .disabled(!hasRoute || isRouting)
                    if !hasRoute {
                        Text("Build a route below, draw a path on the map or import a GPX file.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }

                Section("Road route") {
                    Button("Start at current location") {
                        onEditEndpoints()
                        start = session.simulated ?? session.realCoordinate
                    }
                    .disabled(session.simulated == nil && session.realCoordinate == nil)
                    Button("Use current pin as start") {
                        onEditEndpoints()
                        start = session.pin
                    }
                    Button("Use current pin as end") {
                        onEditEndpoints()
                        end = session.pin
                    }
                    LabeledContent("Start") {
                        Text(coordText(start)).font(.caption.monospaced())
                    }
                    LabeledContent("End") {
                        Text(coordText(end)).font(.caption.monospaced())
                    }
                    Button {
                        onBuild()
                    } label: {
                        if isRouting {
                            ProgressView()
                        } else {
                            Label("Build walk/drive route on roads", systemImage: "road.lanes")
                        }
                    }
                    .disabled(isRouting || start == nil || end == nil)
                }

                .disabled(isRouting)

                Section("Draw / GPX") {
                    Button {
                        onUseDrawn()
                    } label: {
                        Label("Use drawn path from map", systemImage: "pencil.tip")
                    }
                    .disabled(!hasDrawing || isRouting)
                    Button(action: onImportGPX) {
                        Label("Import GPX", systemImage: "square.and.arrow.down")
                    }
                    Button(action: onExportGPX) {
                        Label("Export GPX", systemImage: "square.and.arrow.up")
                    }
                }

                Section {
                    Text("Your travel mode selects roads or footpaths. Choosing an arrival time overrides the usual speed. iOS suspension or a lost tunnel can delay updates.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Routes")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func coordText(_ c: CLLocationCoordinate2D?) -> String {
        guard let c else { return "—" }
        return String(format: "%.5f, %.5f", c.latitude, c.longitude)
    }
}
