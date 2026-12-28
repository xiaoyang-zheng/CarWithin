import CoreLocation
import Foundation

// MARK: - 数据模型

/// 轨迹采样点（与 CLLocation 解耦，便于持久化）。
struct RidePoint: Codable, Identifiable, Equatable {
    var id: UUID
    var lat: Double
    var lon: Double
    var altitude: Double
    /// 米/秒；负值表示设备未提供速度。
    var speed: Double
    var course: Double
    var horizontalAccuracy: Double
    var timestamp: Date

    init(location: CLLocation) {
        self.id = UUID()
        self.lat = location.coordinate.latitude
        self.lon = location.coordinate.longitude
        self.altitude = location.altitude
        self.speed = location.speed
        self.course = location.course
        self.horizontalAccuracy = location.horizontalAccuracy
        self.timestamp = location.timestamp
    }

    init(id: UUID = UUID(), lat: Double, lon: Double, altitude: Double, speed: Double,
         course: Double, horizontalAccuracy: Double, timestamp: Date) {
        self.id = id
        self.lat = lat; self.lon = lon; self.altitude = altitude
        self.speed = speed; self.course = course
        self.horizontalAccuracy = horizontalAccuracy; self.timestamp = timestamp
    }

    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: lat, longitude: lon) }
}

/// 一次骑行记录。
struct RideTrack: Codable, Identifiable, Equatable {
    var id: UUID
    var startedAt: Date
    var endedAt: Date
    var points: [RidePoint]
    var distance: Double
    var maxSpeed: Double
    var elevationGain: Double
    var note: String?
    var name: String?

    var duration: TimeInterval { max(0, endedAt.timeIntervalSince(startedAt)) }
    var avgSpeed: Double { duration > 0 ? distance / duration : 0 }
    var displayName: String {
        if let name, !name.isEmpty { return name }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_Hans_CN")
        formatter.dateFormat = "MM-dd HH:mm"
        return formatter.string(from: startedAt)
    }
}

/// 停车位置。
struct ParkingPin: Codable, Identifiable, Equatable {
    var id: UUID
    var date: Date
    var lat: Double
    var lon: Double
    var note: String?

    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: lat, longitude: lon) }
}

/// 加油记录（里程为车辆表显公里数）。
struct FuelEntry: Codable, Identifiable, Equatable {
    var id: UUID
    var date: Date
    var liters: Double
    var odometerKm: Double
    var cost: Double
    var note: String?
}

// MARK: - 统计计算

enum RideMath {
    /// Haversine 距离（米）。
    static func distance(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
        let earth = 6_371_000.0
        let dLat = (b.latitude - a.latitude) * .pi / 180
        let dLon = (b.longitude - a.longitude) * .pi / 180
        let lat1 = a.latitude * .pi / 180
        let lat2 = b.latitude * .pi / 180
        let h = sin(dLat / 2) * sin(dLat / 2) + cos(lat1) * cos(lat2) * sin(dLon / 2) * sin(dLon / 2)
        return 2 * earth * asin(sqrt(max(0, min(1, h))))
    }

    /// 从采样点计算里程、最高速、累计爬升；过滤明显漂移点。
    static func stats(from points: [RidePoint]) -> (distance: Double, maxSpeed: Double, gain: Double) {
        guard points.count >= 2 else {
            let maxSpeed = points.compactMap { $0.speed >= 0 ? $0.speed : nil }.max() ?? 0
            return (0, maxSpeed, 0)
        }
        var totalDistance: Double = 0
        var gain: Double = 0
        var maxSpeed: Double = 0
        var previous: RidePoint?

        for point in points {
            if point.speed >= 0 { maxSpeed = max(maxSpeed, point.speed) }
            guard let prev = previous else { previous = point; continue }
            // 精度太差或相邻点瞬时距离异常（>200km/h 等效）视为漂移，不累计里程。
            let segment = RideMath.distance(prev.coordinate, point.coordinate)
            let dt = max(0.001, point.timestamp.timeIntervalSince(prev.timestamp))
            let impliedSpeed = segment / dt
            if point.horizontalAccuracy <= 50 && impliedSpeed <= 55 {
                totalDistance += segment
                if point.altitude.isFinite, prev.altitude.isFinite, point.altitude > prev.altitude {
                    gain += point.altitude - prev.altitude
                }
            }
            previous = point
        }
        return (totalDistance, maxSpeed, gain)
    }

    static func kmh(_ mps: Double) -> Double { mps * 3.6 }

    /// 油耗：按表显里程排序，相邻两次记录之间的加油量 / 里程差（假设每次加满）。
    static func fuelConsumption(_ entries: [FuelEntry]) -> [(entry: FuelEntry, litersPer100Km: Double?)] {
        let sorted = entries.sorted { $0.odometerKm < $1.odometerKm }
        var result: [(FuelEntry, Double?)] = []
        for (index, entry) in sorted.enumerated() {
            guard index > 0 else { result.append((entry, nil)); continue }
            let prev = sorted[index - 1]
            let delta = entry.odometerKm - prev.odometerKm
            guard delta > 0, entry.liters > 0 else { result.append((entry, nil)); continue }
            result.append((entry, entry.liters / delta * 100))
        }
        return result
    }

    static func formatDuration(_ interval: TimeInterval) -> String {
        let total = Int(interval.rounded())
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 { return String(format: "%d:%02d:%02d", h, m, s) }
        return String(format: "%02d:%02d", m, s)
    }
}

// MARK: - GPX 导出

enum GpxBuilder {
    static func string(for track: RideTrack) -> String {
        let iso = ISO8601DateFormatter()
        var body = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1" creator="CarWithin" xmlns="http://www.topografix.com/GPX/1/1">
          <metadata><name>\(escape(track.displayName))</name><time>\(iso.string(from: track.startedAt))</time></metadata>
          <trk>
            <name>\(escape(track.displayName))</name>
            <trkseg>
        """
        for p in track.points {
            body += "      <trkpt lat=\"\(fmt(p.lat))\" lon=\"\(fmt(p.lon))\">"
            body += "<ele>\(fmt(p.altitude))</ele>"
            body += "<time>\(iso.string(from: p.timestamp))</time>"
            if p.speed >= 0 { body += "<speed>\(fmt(p.speed))</speed>" }
            body += "</trkpt>\n"
        }
        body += """
            </trkseg>
          </trk>
        </gpx>
        """
        return body
    }

    static func data(for track: RideTrack) -> Data { Data(string(for: track).utf8) }

    private static func fmt(_ value: Double) -> String {
        String(format: "%.6f", value)
    }

    private static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}

// MARK: - 本地持久化

final class RideStore: ObservableObject {
    static let shared = RideStore()

    @Published var tracks: [RideTrack] = []
    @Published var pins: [ParkingPin] = []
    @Published var fuelEntries: [FuelEntry] = []

    private var directory: URL

    private init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        directory = docs.appendingPathComponent("RideKit", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if var values = try? directory.resourceValues(forKeys: [.isExcludedFromBackupKey]) {
            values.isExcludedFromBackup = true
            try? directory.setResourceValues(values)
        }
        tracks = load("tracks.json", as: [RideTrack].self) ?? []
        pins = load("pins.json", as: [ParkingPin].self) ?? []
        fuelEntries = load("fuel.json", as: [FuelEntry].self) ?? []
    }

    // MARK: Tracks

    func saveTrack(_ track: RideTrack) {
        if let index = tracks.firstIndex(where: { $0.id == track.id }) {
            tracks[index] = track
        } else {
            tracks.insert(track, at: 0)
        }
        tracks.sort { $0.startedAt > $1.startedAt }
        persist("tracks.json", tracks)
    }

    func deleteTrack(_ id: UUID) {
        tracks.removeAll { $0.id == id }
        persist("tracks.json", tracks)
    }

    // MARK: Parking

    func addPin(_ pin: ParkingPin) {
        pins.insert(pin, at: 0)
        persist("pins.json", pins)
    }

    func deletePin(_ id: UUID) {
        pins.removeAll { $0.id == id }
        persist("pins.json", pins)
    }

    // MARK: Fuel

    func addFuel(_ entry: FuelEntry) {
        fuelEntries.append(entry)
        fuelEntries.sort { $0.odometerKm < $1.odometerKm }
        persist("fuel.json", fuelEntries)
    }

    func deleteFuel(_ id: UUID) {
        fuelEntries.removeAll { $0.id == id }
        persist("fuel.json", fuelEntries)
    }

    // MARK: File IO

    private func fileURL(_ name: String) -> URL { directory.appendingPathComponent(name) }

    private func load<T: Decodable>(_ name: String, as type: T.Type) -> T? {
        guard let data = try? Data(contentsOf: fileURL(name)) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(T.self, from: data)
    }

    private func persist<T: Encodable>(_ name: String, _ value: T) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted]
        guard let data = try? encoder.encode(value) else { return }
        try? data.write(to: fileURL(name), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}
