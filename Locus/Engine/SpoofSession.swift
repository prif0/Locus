import CoreLocation
import Foundation
import MapKit
import UIKit
import UserNotifications

enum TravelMode: String, CaseIterable, Identifiable {
    case walk, run, cycle, drive

    var id: String { rawValue }

    var title: String {
        switch self {
        case .walk: return "Walk"
        case .run: return "Run"
        case .cycle: return "Cycle"
        case .drive: return "Drive"
        }
    }

    var icon: String {
        switch self {
        case .walk: return "figure.walk"
        case .run: return "figure.run"
        case .cycle: return "bicycle"
        case .drive: return "car.fill"
        }
    }

    /// Base meters per second before natural variation.
    var baseSpeed: CLLocationSpeed {
        switch self {
        case .walk: return 1.4
        case .run: return 3.3
        case .cycle: return 6.5
        case .drive: return 13.4
        }
    }

    var mkTransportType: MKDirectionsTransportType {
        switch self {
        case .walk, .run: return .walking
        case .cycle, .drive: return .automobile
        }
    }
}

enum SpoofStatus: Equatable {
    case idle
    case connecting
    case active
    case reconnecting
    case dropped(String)

    var label: String {
        switch self {
        case .idle: return "Not Spoofing"
        case .connecting: return "Starting…"
        case .active: return "Spoofing"
        case .reconnecting: return "Reconnecting…"
        case .dropped: return "Interrupted"
        }
    }

    var isDropped: Bool {
        if case .dropped = self { return true }
        return false
    }
}

@MainActor
final class SpoofSession: ObservableObject {
    @Published var status: SpoofStatus = .idle
    @Published var pin: CLLocationCoordinate2D?
    @Published var simulated: CLLocationCoordinate2D?
    @Published var travelMode: TravelMode = .walk
    @Published var mapStyleIndex: Int = 0
    @Published var lastError: String?
    @Published var isBusy = false
    @Published private var routeSchedule: RouteSchedule?
    var routeArrival: Date? { routeSchedule?.arrival }
    @Published private(set) var confirmedProgress = 0.0
    @Published private(set) var pendingDeparture: Date?

    @Published var favorites: [SavedPlace] = []
    @Published var recents: [SavedPlace] = []

    private var resendTimer: Timer?
    weak var countdown: SpoofTimerController?
    private var retryDelay: TimeInterval = 2
    private var generation = 0
    private var canSend: Bool { countdown?.hasExpired != true && countdown?.isClearing != true }
    private var routeTask: Task<Void, Never>?
    private var backgroundTask = UIBackgroundTaskIdentifier.invalid
    private let locationKeeper = BackgroundKeepAlive()

    private let favoritesKey = "locus.favorites"
    private let recentsKey = "locus.recents"

    init() {
        favorites = SavedPlace.load(key: favoritesKey)
        recents = SavedPlace.load(key: recentsKey)
    }

    var isSpoofing: Bool {
        if case .active = status { return true }
        if case .reconnecting = status { return true }
        return false
    }

    func teleport(to coordinate: CLLocationCoordinate2D, pairing: PairingStore) {
        guard pairing.hasPairingFile else {
            lastError = "Import an RPPairing file in Settings first."
            return
        }
        cancelRoute()
        pin = coordinate
        apply(coordinate, pairing: pairing, markRecent: true)
    }

    func endSimulation() {
        generation += 1
        cancelRoute()
        resendTimer?.invalidate()
        resendTimer = nil
        simulated = nil
        status = .idle
        endBackground()
        locationKeeper.setBackgroundEnabled(false)
    }

    func stop(pairing: PairingStore) {
        endSimulation()
        if case .failure(let error) = LocationEngine.clear(pairingPath: pairing.pairingPath, deviceIP: TunnelConfig.targetIP) {
            lastError = error.localizedDescription
            status = .dropped(error.localizedDescription)
        }
    }

    var realCoordinate: CLLocationCoordinate2D? {
        locationKeeper.lastKnownCoordinate
    }

    /// Start lightweight GPS updates for the map puck / locate button.
    func startLocationUpdates() {
        locationKeeper.start()
    }

    func cancelRoute() {
        routeTask?.cancel()
        routeTask = nil
        pendingDeparture = nil
        routeSchedule = nil
        confirmedProgress = 0
    }

    private func arrivalError(_ arrival: Date, now: Date) -> String? {
        guard arrival > now else { return "Choose an arrival time in the future." }
        if case .running(let deadline, _) = countdown?.state, deadline <= arrival {
            return "Choose a time before the spoofing timer ends, or extend or pause the timer."
        }
        return nil
    }

    func changeArrival(to arrival: Date) -> String? {
        let now = Date()
        guard let current = routeSchedule else { return "This route has ended." }
        let anchor = max(now, pendingDeparture ?? now)
        if let error = arrivalError(arrival, now: anchor) { return error }
        // Anchor to the last successful update, even if the tunnel is reconnecting.
        routeSchedule = RouteSchedule(start: anchor, arrival: arrival, startFraction: confirmedProgress, traffic: current.traffic)
        return nil
    }

    func followRoute(_ path: RoutePath, arrival: Date?, departure: Date? = nil, traffic: Bool = false, pairing: PairingStore) {
        guard pairing.hasPairingFile else {
            lastError = "Import an RPPairing file in Settings first."
            return
        }
        let now = Date()
        let start = max(now, departure ?? now)
        let end = arrival ?? start.addingTimeInterval(path.length / travelMode.baseSpeed * (traffic ? 1.25 : 1))
        if let error = arrivalError(end, now: start) {
            lastError = error
            return
        }
        cancelRoute()
        if start > now { pendingDeparture = start }
        routeSchedule = RouteSchedule(start: start, arrival: end, traffic: traffic)
        routeTask = Task { [weak self] in
            while start > Date() {
                do { try await Task.sleep(for: .seconds(min(15, max(0, start.timeIntervalSinceNow)))) }
                catch { return }
            }
            guard !Task.isCancelled, let schedule = self?.routeSchedule else { return }
            guard self?.canSend == true, pairing.hasPairingFile else {
                self?.cancelRoute()
                return
            }
            self?.pendingDeparture = nil
            let initial = schedule.fraction(at: Date())
            self?.apply(path.position(at: initial), pairing: pairing, markRecent: true)
            guard self?.isSpoofing == true else { self?.cancelRoute(); return }
            if self?.status == .active { self?.confirmedProgress = initial }
            while !Task.isCancelled, let deadline = self?.routeArrival {
                let delay = deadline.timeIntervalSinceNow
                do { try await Task.sleep(for: .seconds(delay > 0 ? min(1, delay) : 1)) } catch { return }
                guard let self, !Task.isCancelled, self.canSend, let schedule = self.routeSchedule else { return }
                if self.status == .reconnecting { continue }
                let progress = max(self.confirmedProgress, schedule.fraction(at: Date()))
                self.apply(path.position(at: progress), pairing: pairing, markRecent: false)
                guard self.status == .active else { continue }
                self.confirmedProgress = progress
                if progress >= 1 {
                    self.cancelRoute()
                    return
                }
            }
        }
    }

    func addFavorite(name: String, coordinate: CLLocationCoordinate2D) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let place = SavedPlace(
            name: trimmed.isEmpty ? Self.coordinateLabel(coordinate) : trimmed,
            latitude: coordinate.latitude,
            longitude: coordinate.longitude
        )
        // Don't let a generic star overwrite a named favorite for the same spot.
        if let existing = favorites.first(where: { $0.id == place.id }),
           Self.isGenericFavoriteName(place.name),
           !Self.isGenericFavoriteName(existing.name) {
            return
        }
        favorites.removeAll { $0.id == place.id }
        favorites.insert(place, at: 0)
        SavedPlace.save(favorites, key: favoritesKey)
    }

    func renameFavorite(_ place: SavedPlace, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let index = favorites.firstIndex(where: { $0.id == place.id }) else { return }
        favorites[index].name = trimmed
        SavedPlace.save(favorites, key: favoritesKey)
    }

    func removeFavorite(_ place: SavedPlace) {
        favorites.removeAll { $0.id == place.id }
        SavedPlace.save(favorites, key: favoritesKey)
    }

    func removeRecent(_ place: SavedPlace) {
        recents.removeAll { $0.id == place.id }
        SavedPlace.save(recents, key: recentsKey)
    }

    /// Best display name for starring the current pin (search title, matching recent, etc.).
    func suggestedFavoriteName(for coordinate: CLLocationCoordinate2D, fallback: String? = nil) -> String {
        if let fallback, !fallback.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return fallback.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let favorite = favorites.first(where: { $0.id == SavedPlace(name: "", latitude: coordinate.latitude, longitude: coordinate.longitude).id }),
           !Self.isGenericFavoriteName(favorite.name) {
            return favorite.name
        }
        if let recent = recents.first(where: {
            abs($0.latitude - coordinate.latitude) < 0.00015 && abs($0.longitude - coordinate.longitude) < 0.00015
        }), !Self.isGenericFavoriteName(recent.name) {
            return recent.name
        }
        return Self.coordinateLabel(coordinate)
    }

    private static func coordinateLabel(_ coordinate: CLLocationCoordinate2D) -> String {
        String(format: "%.5f, %.5f", coordinate.latitude, coordinate.longitude)
    }

    private static func isGenericFavoriteName(_ name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "Favorite" { return true }
        // Coordinate-looking labels from older teleports.
        let parts = trimmed.split(separator: ",")
        if parts.count == 2,
           Double(parts[0].trimmingCharacters(in: .whitespaces)) != nil,
           Double(parts[1].trimmingCharacters(in: .whitespaces)) != nil {
            return true
        }
        return false
    }

    private func apply(_ coordinate: CLLocationCoordinate2D, pairing: PairingStore, markRecent: Bool) {
        guard canSend, markRecent || status != .reconnecting else { return }
        if status == .idle || status.isDropped {
            status = .connecting
        }
        isBusy = true
        let result = LocationEngine.set(
            latitude: coordinate.latitude,
            longitude: coordinate.longitude,
            pairingPath: pairing.pairingPath,
            deviceIP: TunnelConfig.targetIP
        )
        isBusy = false
        switch result {
        case .success:
            track(coordinate, pairing: pairing)
            if markRecent {
                pushRecent(coordinate)
            }
        case .failure(let error):
            if simulated != nil {
                interrupted(error, pairing: pairing)
            } else {
                lastError = error.localizedDescription
                status = .idle
            }
        }
    }

    func track(_ coordinate: CLLocationCoordinate2D, pairing: PairingStore) {
        let starting = simulated == nil
        simulated = coordinate
        pin = coordinate
        status = .active
        lastError = nil
        retryDelay = 2
        if starting {
            beginBackground()
            locationKeeper.setBackgroundEnabled(true)
            locationKeeper.start()
        }
        scheduleRefresh(after: 8, pairing: pairing)
    }

    private func interrupted(_ error: LocationEngineError, pairing: PairingStore) {
        if status != .reconnecting { postDropNotification(error.localizedDescription) }
        status = .reconnecting
        scheduleRefresh(after: retryDelay, pairing: pairing)
        retryDelay = min(30, retryDelay * 2)
    }

    private func scheduleRefresh(after delay: TimeInterval, pairing: PairingStore) {
        resendTimer?.invalidate()
        generation += 1
        let token = generation
        resendTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.generation == token else { return }
                self.refresh(pairing: pairing)
            }
        }
    }

    func refresh(pairing: PairingStore) {
        guard canSend, let coordinate = simulated else { return }
        guard pairing.hasPairingFile else {
            endSimulation()
            lastError = LocationEngineError.pairingRead.localizedDescription
            return
        }
        resendTimer?.invalidate()
        generation += 1
        let token = generation
        LocationEngine.refresh(latitude: coordinate.latitude, longitude: coordinate.longitude,
                               pairingPath: pairing.pairingPath, deviceIP: TunnelConfig.targetIP) { [weak self] result in
            guard let self, self.generation == token, self.canSend else { return }
            switch result {
            case .success:
                self.status = .active
                self.retryDelay = 2
                self.scheduleRefresh(after: 8, pairing: pairing)
            case .failure(let error):
                self.interrupted(error, pairing: pairing)
            }
        }
    }

    private func pushRecent(_ coordinate: CLLocationCoordinate2D) {
        pushNamedRecent(
            name: Self.coordinateLabel(coordinate),
            coordinate: coordinate
        )
    }

    func pushNamedRecent(name: String, coordinate: CLLocationCoordinate2D) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let place = SavedPlace(
            name: trimmed.isEmpty ? Self.coordinateLabel(coordinate) : trimmed,
            latitude: coordinate.latitude,
            longitude: coordinate.longitude
        )
        recents.removeAll {
            abs($0.latitude - place.latitude) < 0.00015 && abs($0.longitude - place.longitude) < 0.00015
        }
        recents.insert(place, at: 0)
        if recents.count > 20 { recents = Array(recents.prefix(20)) }
        SavedPlace.save(recents, key: recentsKey)
    }

    private func beginBackground() {
        guard backgroundTask == .invalid else { return }
        backgroundTask = UIApplication.shared.beginBackgroundTask { [weak self] in
            self?.endBackground()
        }
    }

    private func endBackground() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    private func postDropNotification(_ message: String) {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        let content = UNMutableNotificationContent()
        content.title = "Locus spoof dropped"
        content.body = message
        content.sound = .default
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }
}
