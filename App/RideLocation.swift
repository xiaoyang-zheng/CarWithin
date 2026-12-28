import CoreLocation
import Foundation
import Combine
import UIKit

/// 骑行定位服务：统一提供实时速度、轨迹录制（手动 + 按速度自动启停）。
@MainActor
final class RideLocationManager: NSObject, ObservableObject {
    static let shared = RideLocationManager()

    enum AuthorizationState {
        case notDetermined, denied, whenInUse, always, restricted
        var title: String {
            switch self {
            case .notDetermined: return "未授权"
            case .denied: return "已拒绝"
            case .whenInUse: return "仅使用期间"
            case .always: return "始终允许"
            case .restricted: return "受限制"
            }
        }
    }

    @Published var authorization: AuthorizationState = .notDetermined
    @Published var currentLocation: CLLocation?
    @Published var speedMps: Double = -1
    @Published var headingDegrees: Double = -1
    @Published var altitude: Double = 0
    @Published var accuracy: Double = -1
    @Published var tracking: Bool = false
    @Published var autoRecord: Bool {
        didSet { defaults.set(autoRecord, forKey: Self.autoKey) }
    }

    @Published var elapsed: TimeInterval = 0
    @Published var liveDistance: Double = 0
    @Published var liveMaxSpeed: Double = 0
    @Published var liveGain: Double = 0
    @Published var pointsCount: Int = 0
    @Published var liveCoordinates: [CLLocationCoordinate2D] = []
    @Published var sessionStartedAt: Date?
    @Published var statusMessage: String?

    private let manager = CLLocationManager()
    private let store = RideStore.shared
    private let defaults = UserDefaults.standard
    private static let autoKey = "rideAutoRecordEnabled"

    /// 仅为实时速度展示而开启定位（未录制）时为 true。
    private var displayActive = false

    private var points: [RidePoint] = []
    private var lastPoint: RidePoint?
    private var startedAt: Date?
    private var ticker: Timer?
    private var stationarySeconds = 0
    private var movingSeconds = 0
    private var isAutoSession = false

    private override init() {
        autoRecord = defaults.bool(forKey: Self.autoKey)
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        manager.distanceFilter = 3
        manager.activityType = .automotiveNavigation
        manager.showsBackgroundLocationIndicator = true
        refreshAuthorization()
    }

    /// App 启动时调用：恢复自动录制开关与后台配置。
    func bootstrap() {
        refreshAuthorization()
        if autoRecord { configureBackgroundUpdates() }
    }

    /// 页面进入时请求位置更新（仅展示速度/位置，不录制）。
    func startDisplay() {
        displayActive = true
        guard authorization != .denied, authorization != .restricted else {
            statusMessage = "定位权限被拒绝，请在系统设置中允许定位"
            return
        }
        manager.startUpdatingLocation()
    }

    /// 页面离开时调用；录制中不停止。
    func stopDisplay() {
        displayActive = false
        if !tracking { manager.stopUpdatingLocation() }
    }

    // MARK: 权限

    func requestWhenInUse() {
        manager.requestWhenInUseAuthorization()
    }

    func requestAlways() {
        manager.requestAlwaysAuthorization()
    }

    func openSystemSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
    }

    private func refreshAuthorization() {
        authorization = Self.map(manager.authorizationStatus)
        if authorization == .always { configureBackgroundUpdates() }
    }

    private static func map(_ status: CLAuthorizationStatus) -> AuthorizationState {
        switch status {
        case .notDetermined: return .notDetermined
        case .denied: return .denied
        case .restricted: return .restricted
        case .authorizedWhenInUse: return .whenInUse
        case .authorizedAlways: return .always
        @unknown default: return .denied
        }
    }

    private func configureBackgroundUpdates() {
        guard authorization == .always else { return }
        manager.allowsBackgroundLocationUpdates = true
        manager.pausesLocationUpdatesAutomatically = false
    }

    // MARK: 录制控制

    func startManual() {
        guard !tracking else { return }
        beginSession(auto: false)
    }

    /// 停止录制并保存。返回保存后的记录（自动短行程可能被丢弃）。
    @discardableResult
    func stop() -> RideTrack? {
        guard tracking else { return nil }
        let wasAuto = isAutoSession
        if !displayActive { manager.stopUpdatingLocation() }
        ticker?.invalidate(); ticker = nil

        let endedAt = Date()
        let started = startedAt ?? endedAt
        let stats = RideMath.stats(from: points)
        let track = RideTrack(
            id: UUID(),
            startedAt: started,
            endedAt: endedAt,
            points: points,
            distance: stats.distance,
            maxSpeed: stats.maxSpeed,
            elevationGain: stats.gain
        )

        resetSessionState()
        statusMessage = nil

        if wasAuto && stats.distance < 100 && points.count < 3 {
            statusMessage = "行程过短，未保存"
            return nil
        }
        store.saveTrack(track)
        statusMessage = "已保存骑行记录（\(String(format: "%.2f", stats.distance / 1000)) km）"
        return track
    }

    func discardSession() {
        guard tracking else { return }
        if !displayActive { manager.stopUpdatingLocation() }
        ticker?.invalidate(); ticker = nil
        resetSessionState()
        statusMessage = "已放弃本次记录"
    }

    private func beginSession(auto: Bool) {
        if authorization == .notDetermined { manager.requestWhenInUseAuthorization() }
        guard authorization != .denied, authorization != .restricted else {
            statusMessage = "定位权限被拒绝，请在系统设置中允许定位"
            return
        }
        isAutoSession = auto
        points.removeAll()
        lastPoint = nil
        movingSeconds = 0
        stationarySeconds = 0
        startedAt = Date()
        sessionStartedAt = startedAt
        elapsed = 0
        liveDistance = 0
        liveMaxSpeed = 0
        liveGain = 0
        pointsCount = 0
        liveCoordinates = []
        tracking = true
        statusMessage = nil
        configureBackgroundUpdates()
        manager.startUpdatingLocation()
        ticker = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    private func resetSessionState() {
        tracking = false
        points.removeAll()
        lastPoint = nil
        startedAt = nil
        sessionStartedAt = nil
        elapsed = 0
        liveDistance = 0
        liveMaxSpeed = 0
        liveGain = 0
        pointsCount = 0
        liveCoordinates = []
        isAutoSession = false
    }

    private func tick() {
        if let startedAt { elapsed = Date().timeIntervalSince(startedAt) }

        if !tracking, autoRecord, authorization != .denied, authorization != .restricted {
            // 自动开始：速度持续高于 12 km/h 约 20 秒。
            if speedMps >= 12 / 3.6 {
                movingSeconds += 1
                if movingSeconds >= 20 { beginSession(auto: true) }
            } else {
                movingSeconds = max(0, movingSeconds - 2)
            }
        } else if tracking, isAutoSession {
            // 自动停止：速度持续低于 5 km/h 约 3 分钟。
            if speedMps >= 0, speedMps < 5 / 3.6 {
                stationarySeconds += 1
                if stationarySeconds >= 180 { stop() }
            } else {
                stationarySeconds = 0
            }
        }
    }

    // MARK: 位置回调

    fileprivate func handle(_ locations: [CLLocation]) {
        guard let location = locations.last else { return }
        currentLocation = location
        altitude = location.altitude
        accuracy = location.horizontalAccuracy
        headingDegrees = location.course

        // 设备速度无效时，用相邻采样点估算。
        var speed = location.speed
        if speed < 0, let prev = lastPoint {
            let segment = RideMath.distance(prev.coordinate, location.coordinate)
            let dt = location.timestamp.timeIntervalSince(prev.timestamp)
            if dt > 0 { speed = segment / dt }
        }
        speedMps = speed

        guard tracking else { return }
        // 精度过差的点只更新速度显示，不进入轨迹。
        guard location.horizontalAccuracy >= 0, location.horizontalAccuracy <= 50 else { return }
        let point = RidePoint(location: location)

        if let prev = lastPoint {
            let segment = RideMath.distance(prev.coordinate, point.coordinate)
            let dt = max(0.001, point.timestamp.timeIntervalSince(prev.timestamp))
            if segment / dt > 55 { return } // 超 200km/h 等效速度视为漂移
            liveDistance += segment
            if point.altitude.isFinite, prev.altitude.isFinite, point.altitude > prev.altitude {
                liveGain += point.altitude - prev.altitude
            }
        }
        if speed >= 0 { liveMaxSpeed = max(liveMaxSpeed, speed) }
        points.append(point)
        lastPoint = point
        pointsCount = points.count
        liveCoordinates.append(point.coordinate)
    }
}

extension RideLocationManager: CLLocationManagerDelegate {
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in
            refreshAuthorization()
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        Task { @MainActor in handle(locations) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in
            if let clError = error as? CLError, clError.code == .denied {
                statusMessage = "定位被拒绝"
            } else {
                statusMessage = "定位失败：\(error.localizedDescription)"
            }
        }
    }
}
