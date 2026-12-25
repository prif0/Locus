import CoreLocation
import Foundation
import MapKit

enum RouteBuilder {
    static func roadRoute(
        from start: CLLocationCoordinate2D,
        to end: CLLocationCoordinate2D,
        mode: TravelMode
    ) async throws -> [CLLocationCoordinate2D] {
        let request = MKDirections.Request()
        request.source = MKMapItem(placemark: MKPlacemark(coordinate: start))
        request.destination = MKMapItem(placemark: MKPlacemark(coordinate: end))
        request.transportType = mode.mkTransportType
        request.requestsAlternateRoutes = false

        let directions = MKDirections(request: request)
        let response = try await directions.calculate()
        guard let route = response.routes.first else {
            throw NSError(domain: "Locus", code: 1, userInfo: [NSLocalizedDescriptionKey: "No route found"])
        }
        let polyline = route.polyline
        var coords = [CLLocationCoordinate2D](repeating: .init(), count: polyline.pointCount)
        polyline.getCoordinates(&coords, range: NSRange(location: 0, length: polyline.pointCount))
        return coords
    }
}

struct SavedTrip: Codable, Identifiable {
    let id: UUID
    let name: String
    let mode: String
    let traffic: Bool
    let points: [[Double]]

    init(name: String, mode: TravelMode, traffic: Bool, path: [CLLocationCoordinate2D]) {
        self.id = UUID()
        self.name = name
        self.mode = mode.rawValue
        self.traffic = traffic
        self.points = path.map { [$0.latitude, $0.longitude] }
    }

    var coordinates: [CLLocationCoordinate2D] {
        points.compactMap { $0.count == 2 ? CLLocationCoordinate2D(latitude: $0[0], longitude: $0[1]) : nil }
    }

    static let url = URL.documentsDirectory.appending(path: "LocusTrips.json")
    static func load() throws -> [SavedTrip] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        return try JSONDecoder().decode([SavedTrip].self, from: Data(contentsOf: url))
    }
}

struct RouteSchedule {
    let start: Date
    let arrival: Date
    var startFraction: Double = 0
    var traffic = false

    func fraction(at time: Date) -> Double {
        if time >= arrival { return 1 }
        if time <= start { return startFraction }
        let elapsed = time.timeIntervalSince(start) / arrival.timeIntervalSince(start)
        // Oscillating speed stays positive and integrates to the full distance.
        let phase = 8 * Double.pi
        let paced = traffic ? elapsed - 0.85 * sin(phase * elapsed) / phase : elapsed
        return startFraction + (1 - startFraction) * paced
    }
}

/// Index the actual path once so GPX point density cannot change the pace.
struct RoutePath {
    private let points: [CLLocationCoordinate2D]
    private let distances: [Double]
    let length: Double

    init?(_ coordinates: [CLLocationCoordinate2D]) {
        guard let first = coordinates.first, coordinates.allSatisfy({ CLLocationCoordinate2DIsValid($0) }) else { return nil }
        var path = [first]
        var offsets = [0.0]
        var previous = CLLocation(latitude: first.latitude, longitude: first.longitude)
        var total = 0.0
        for point in coordinates.dropFirst() {
            let next = CLLocation(latitude: point.latitude, longitude: point.longitude)
            let distance = previous.distance(from: next)
            guard distance > 0 else { continue }
            total += distance
            offsets.append(total)
            path.append(point)
            previous = next
        }
        guard total > 0 else { return nil }
        points = path
        distances = offsets
        length = total
    }

    func position(at progress: Double) -> CLLocationCoordinate2D {
        if progress >= 1 { return points[points.count - 1] }
        if progress <= 0 { return points[0] }
        let target = length * progress
        var low = 0
        var high = points.count - 1
        while high - low > 1 {
            let mid = (low + high) / 2
            if distances[mid] <= target { low = mid } else { high = mid }
        }
        let fraction = (target - distances[low]) / (distances[high] - distances[low])
        let a = points[low], b = points[high]
        var delta = b.longitude - a.longitude
        if delta > 180 { delta -= 360 }
        if delta < -180 { delta += 360 }
        var longitude = a.longitude + fraction * delta
        if longitude > 180 { longitude -= 360 }
        if longitude < -180 { longitude += 360 }
        return CLLocationCoordinate2D(latitude: a.latitude + fraction * (b.latitude - a.latitude),
                                      longitude: longitude)
    }
}

enum GPXCodec {
    static func parse(_ url: URL) throws -> [CLLocationCoordinate2D] {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: url)
        let text = String(decoding: data, as: UTF8.self)
        var coords: [CLLocationCoordinate2D] = []
        let pattern = #"lat="([^"]+)"[^>]*lon="([^"]+)""#
        let regex = try NSRegularExpression(pattern: pattern)
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        regex.enumerateMatches(in: text, range: range) { match, _, _ in
            guard let match,
                  let latR = Range(match.range(at: 1), in: text),
                  let lonR = Range(match.range(at: 2), in: text),
                  let lat = Double(text[latR]),
                  let lon = Double(text[lonR]) else { return }
            coords.append(CLLocationCoordinate2D(latitude: lat, longitude: lon))
        }
        // Also support lon before lat
        if coords.isEmpty {
            let alt = #"lon="([^"]+)"[^>]*lat="([^"]+)""#
            let altRegex = try NSRegularExpression(pattern: alt)
            altRegex.enumerateMatches(in: text, range: range) { match, _, _ in
                guard let match,
                      let lonR = Range(match.range(at: 1), in: text),
                      let latR = Range(match.range(at: 2), in: text),
                      let lon = Double(text[lonR]),
                      let lat = Double(text[latR]) else { return }
                coords.append(CLLocationCoordinate2D(latitude: lat, longitude: lon))
            }
        }
        guard !coords.isEmpty else {
            throw NSError(domain: "Locus", code: 2, userInfo: [NSLocalizedDescriptionKey: "No track points found in GPX"])
        }
        return coords
    }

    static func export(_ coordinates: [CLLocationCoordinate2D], name: String = "Locus Route") -> String {
        var body = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1" creator="Locus" xmlns="http://www.topografix.com/GPX/1/1">
          <trk>
            <name>\(name)</name>
            <trkseg>

        """
        for c in coordinates {
            body += String(format: "      <trkpt lat=\"%.6f\" lon=\"%.6f\"></trkpt>\n", c.latitude, c.longitude)
        }
        body += """
            </trkseg>
          </trk>
        </gpx>
        """
        return body
    }
}
