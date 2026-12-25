import CoreLocation
import SwiftUI

struct RoutePlannerSheet: View {
    @Binding var start: CLLocationCoordinate2D?
    @Binding var end: CLLocationCoordinate2D?
    @Binding var isRouting: Bool
    @Binding var scheduled: Bool
    @Binding var arrival: Date
    @Binding var stops: [CLLocationCoordinate2D]
    @Binding var traffic: Bool
    @Binding var leaveLater: Bool
    @Binding var departure: Date
    let path: [CLLocationCoordinate2D]
    var onLoad: ([CLLocationCoordinate2D]) -> Void
    @State private var trips: [SavedTrip] = []
    @State private var tripName = ""
    @State private var naming = false
    @State private var fileError: String?
    @State private var libraryReady = false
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
                    Toggle("Depart later", isOn: $leaveLater)
                    if leaveLater {
                        DatePicker("Departure", selection: $departure, in: Date.now...)
                        Text("Keep Locus running. If iOS suspends it, departure waits until Locus resumes.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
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
                    Toggle("Simulate traffic", isOn: $traffic)
                    if traffic {
                        Text("Alternates slow and fast sections. Adds 25% to travel time unless you set an arrival.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    if scheduled && leaveLater && arrival <= departure {
                        Text("Choose an arrival after departure.").foregroundStyle(.orange)
                    }
                    Button {
                        if leaveLater && departure <= Date() {
                            fileError = "Choose a future departure or turn off Depart later."
                            return
                        }
                        onPlay(scheduled ? arrival : nil)
                    } label: {
                        Label(leaveLater ? "Schedule trip" : "Follow route", systemImage: "play.fill")
                    }
                    .disabled(!hasRoute || isRouting || (leaveLater && scheduled && arrival <= departure))
                    if !hasRoute {
                        Text("Build a route below, draw a path on the map or import a GPX file.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }

                library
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
                    if !stops.isEmpty { EditButton() }
                    Button("Add current pin as a stop") {
                        guard let pin = session.pin else { return }
                        onEditEndpoints()
                        stops.append(pin)
                    }.disabled(session.pin == nil)
                    ForEach(stops.indices, id: \.self) { index in
                        LabeledContent("Stop \(index + 1)", value: coordText(stops[index]))
                            .font(.caption.monospaced())
                    }
                    .onDelete { offsets in
                        onEditEndpoints()
                        stops.remove(atOffsets: offsets)
                    }
                    .onMove { offsets, index in
                        onEditEndpoints()
                        stops.move(fromOffsets: offsets, toOffset: index)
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
            .navigationTitle("Locus Pro")
            .onAppear {
                do { trips = try SavedTrip.load(); libraryReady = true }
                catch { fileError = error.localizedDescription }
            }
            .alert("Save Trip", isPresented: $naming) {
                TextField("Trip name", text: $tripName)
                Button("Cancel", role: .cancel) {}
                Button("Save") {
                    let name = tripName.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !name.isEmpty, RoutePath(path) != nil else {
                        fileError = "Enter a name and choose a valid route."
                        return
                    }
                    let trip = SavedTrip(name: name, mode: session.travelMode, traffic: traffic, path: path)
                    store([trip] + trips)
                }
            }
            .alert("Trip planner", isPresented: Binding(get: { fileError != nil }, set: { if !$0 { fileError = nil } })) {
                Button("OK") { fileError = nil }
            } message: { Text(fileError ?? "") }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private var library: some View {
        Section("Saved trips") {
            Button {
                tripName = ""
                naming = true
            } label: { Label("Save current route", systemImage: "bookmark") }
            .disabled(!libraryReady || !hasRoute || isRouting)
            ForEach(trips) { trip in
                Button {
                    session.travelMode = TravelMode(rawValue: trip.mode) ?? .walk
                    traffic = trip.traffic
                    scheduled = false
                    leaveLater = false
                    onLoad(trip.coordinates)
                } label: {
                    HStack {
                        Label(trip.name, systemImage: "map")
                        Spacer()
                        Text("Load").font(.caption.bold())
                    }
                }
                .disabled(isRouting)
            }
            .onDelete { offsets in
                var remaining = trips
                remaining.remove(atOffsets: offsets)
                store(remaining)
            }
        }
    }

    private func store(_ updated: [SavedTrip]) {
        do {
            try JSONEncoder().encode(updated).write(to: SavedTrip.url, options: [.atomic, .completeFileProtection])
            trips = updated
        } catch { fileError = error.localizedDescription }
    }

    private func coordText(_ c: CLLocationCoordinate2D?) -> String {
        guard let c else { return "—" }
        return String(format: "%.5f, %.5f", c.latitude, c.longitude)
    }
}
