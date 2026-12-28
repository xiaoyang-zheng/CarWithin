import MapKit
import SwiftUI
import UIKit

// MARK: - UIKit 桥接辅助

enum RideNav {
    static var topNavigationController: UINavigationController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let window = scenes.flatMap(\.windows).first { $0.isKeyWindow }
        var vc = window?.rootViewController
        while let presented = vc?.presentedViewController { vc = presented }
        return vc?.navigationController
    }

    static var topViewController: UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let window = scenes.flatMap(\.windows).first { $0.isKeyWindow }
        var vc = window?.rootViewController
        while let presented = vc?.presentedViewController { vc = presented }
        return vc
    }

    static func push(_ viewController: UIViewController) {
        topNavigationController?.pushViewController(viewController, animated: true)
    }

    static func pop() {
        topNavigationController?.popViewController(animated: true)
    }

    static func present(_ vc: UIViewController) {
        topViewController?.present(vc, animated: true)
    }

    static func share(_ items: [Any]) {
        let controller = UIActivityViewController(activityItems: items, applicationActivities: nil)
        if let popover = controller.popoverPresentationController {
            popover.sourceView = topViewController?.view
            popover.sourceRect = CGRect(x: UIScreen.main.bounds.midX, y: UIScreen.main.bounds.midY, width: 0, height: 0)
            popover.permittedArrowDirections = []
        }
        present(controller)
    }
}

enum RideKitEntry {
    static func tracks() -> UIViewController {
        hosting(TrackListScreen(), title: "骑行记录")
    }
    static func record() -> UIViewController {
        hosting(TrackRecordScreen(), title: "记录骑行")
    }
    static func speed() -> UIViewController {
        hosting(SpeedScreen(), title: "实时速度")
    }
    static func parking() -> UIViewController {
        hosting(ParkingScreen(), title: "停车找车")
    }
    static func fuel(autoOpenAdd: Bool = false) -> UIViewController {
        hosting(FuelScreen(autoOpenAdd: autoOpenAdd), title: "加油与油耗")
    }
    static func wizard() -> UIViewController {
        hosting(ConnectionWizardScreen(), title: "450CL-C 连接自检")
    }
    static func detail(_ track: RideTrack) -> UIViewController {
        hosting(TrackDetailScreen(track: track), title: track.displayName)
    }

    private static func hosting<V: View>(_ view: V, title: String) -> UIViewController {
        let vc = UIHostingController(rootView: view)
        vc.title = title
        vc.view.backgroundColor = .systemBackground
        return vc
    }
}

// MARK: - 通用小组件

struct StatCard: View {
    let title: String
    let value: String
    let unit: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value).font(.title3).fontWeight(.semibold)
                Text(unit).font(.caption2).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

// MARK: - 地图

struct RideMapView: UIViewRepresentable {
    var coordinates: [CLLocationCoordinate2D] = []
    var pins: [ParkingPin] = []
    var showUserLocation: Bool = true
    var fitToCoordinates: Bool = true

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView()
        map.delegate = context.coordinator
        map.showsUserLocation = showUserLocation
        map.userTrackingMode = .followWithHeading
        map.pointOfInterestFilter = .excludingAll
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        map.removeOverlays(map.overlays)
        map.removeAnnotations(map.annotations.filter { !($0 is MKUserLocation) })

        if coordinates.count >= 2 {
            let polyline = MKPolyline(coordinates: coordinates, count: coordinates.count)
            map.addOverlay(polyline)
            if fitToCoordinates {
                map.setVisibleMapRect(polyline.boundingMapRect,
                                      edgePadding: UIEdgeInsets(top: 60, left: 40, bottom: 60, right: 40),
                                      animated: true)
            }
        }

        for pin in pins {
            let annotation = MKPointAnnotation()
            annotation.coordinate = pin.coordinate
            annotation.title = pin.note?.isEmpty == false ? pin.note! : "停车位置"
            map.addAnnotation(annotation)
        }
        if let first = coordinates.first {
            let start = MKPointAnnotation()
            start.coordinate = first
            start.title = "起点"
            map.addAnnotation(start)
        }
        if let last = coordinates.last, coordinates.count >= 2 {
            let end = MKPointAnnotation()
            end.coordinate = last
            end.title = "终点"
            map.addAnnotation(end)
        }
    }

    final class Coordinator: NSObject, MKMapViewDelegate {
        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            let renderer = MKPolylineRenderer(overlay: overlay)
            renderer.strokeColor = .systemBlue
            renderer.lineWidth = 5
            return renderer
        }

        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            if annotation is MKUserLocation { return nil }
            let identifier = "pin"
            let view = mapView.dequeueReusableAnnotationView(withIdentifier: identifier)
                ?? MKMarkerAnnotationView(annotation: annotation, reuseIdentifier: identifier)
            view.annotation = annotation
            view.canShowCallout = true
            if let marker = view as? MKMarkerAnnotationView {
                marker.markerTintColor = .systemRed
            }
            return view
        }
    }
}

// MARK: - 轨迹列表

struct TrackListScreen: View {
    @ObservedObject private var store = RideStore.shared
    @StateObject private var location = RideLocationManager.shared

    var body: some View {
        List {
            Section {
                Button {
                    RideNav.push(RideKitEntry.record())
                } label: {
                    Label("开始新的骑行记录", systemImage: "record.circle")
                        .foregroundStyle(.tint)
                }
            }
            if store.tracks.isEmpty {
                ContentUnavailableViewCompat(title: "还没有骑行记录",
                                             message: "点击上方按钮开始；也可以在设置中开启按速度自动记录。",
                                             symbol: "map")
            } else {
                ForEach(store.tracks) { track in
                    Button {
                        RideNav.push(RideKitEntry.detail(track))
                    } label: {
                        TrackRow(track: track)
                    }
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            store.deleteTrack(track.id)
                        } label: { Label("删除", systemImage: "trash") }
                    }
                }
            }
        }
        .navigationTitle("骑行记录")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    RideNav.push(RideKitEntry.record())
                } label: { Image(systemName: "plus") }
            }
        }
        .task { location.bootstrap() }
    }
}

struct TrackRow: View {
    let track: RideTrack
    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(track.displayName).font(.headline)
                Text("\(RideMath.formatDuration(track.duration)) · 均速 \(String(format: "%.1f", RideMath.kmh(track.avgSpeed))) km/h")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 4) {
                Text("\(String(format: "%.2f", track.distance / 1000)) km")
                    .font(.title3).fontWeight(.semibold)
                Text("\(track.points.count) 点")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
        .foregroundStyle(.primary)
    }
}

// MARK: - 记录页

struct TrackRecordScreen: View {
    @StateObject private var loc = RideLocationManager.shared
    @ObservedObject private var store = RideStore.shared

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                speedHeader
                statsGrid
                mapCard
                controls
                permissions
                if let message = loc.statusMessage {
                    Text(message).font(.footnote).foregroundStyle(.secondary)
                }
            }
            .padding()
        }
        .navigationTitle("记录骑行")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            loc.bootstrap()
            loc.startDisplay()
        }
        .onDisappear { loc.stopDisplay() }
    }

    private var speedHeader: some View {
        VStack(spacing: 2) {
            Text(loc.speedMps >= 0 ? String(format: "%.0f", RideMath.kmh(loc.speedMps)) : "--")
                .font(.system(size: 72, weight: .bold, design: .rounded))
                .monospacedDigit()
            Text("km/h")
                .font(.title3).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 20))
    }

    private var statsGrid: some View {
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
            StatCard(title: "时长", value: RideMath.formatDuration(loc.elapsed), unit: "")
            StatCard(title: "里程", value: String(format: "%.2f", loc.liveDistance / 1000), unit: "km")
            StatCard(title: "最高速", value: String(format: "%.0f", RideMath.kmh(loc.liveMaxSpeed)), unit: "km/h")
            StatCard(title: "累计爬升", value: String(format: "%.0f", loc.liveGain), unit: "m")
        }
    }

    private var mapCard: some View {
        RideMapView(coordinates: loc.liveCoordinates, showUserLocation: true)
            .frame(height: 220)
            .clipShape(RoundedRectangle(cornerRadius: 16))
            .overlay(alignment: .topLeading) {
                if loc.tracking {
                    Label("记录中 · \(loc.pointsCount) 点", systemImage: "record.circle.fill")
                        .font(.caption).padding(8)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding(8)
                }
            }
    }

    private var controls: some View {
        VStack(spacing: 12) {
            Toggle(isOn: $loc.autoRecord) {
                Label("按速度自动记录", systemImage: "waveform.path.ecg")
            }
            Text("开启后：速度持续高于 12 km/h 自动开始；低于 5 km/h 约 3 分钟自动结束。")
                .font(.caption2).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)

            if loc.tracking {
                Button(role: .destructive) {
                    if let track = loc.stop() {
                        store.saveTrack(track)
                        RideNav.pop()
                    }
                } label: {
                    Label("结束并保存", systemImage: "stop.fill")
                        .frame(maxWidth: .infinity)
                        .padding()
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
            } else {
                Button {
                    loc.startManual()
                } label: {
                    Label("开始记录", systemImage: "play.fill")
                        .frame(maxWidth: .infinity)
                        .padding()
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding()
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    private var permissions: some View {
        Group {
            switch loc.authorization {
            case .notDetermined:
                Button("授予定位权限（使用期间即可）") { loc.requestWhenInUse() }
                    .buttonStyle(.bordered)
            case .whenInUse:
                Button("升级为始终允许（支持后台记录）") { loc.requestAlways() }
                    .buttonStyle(.bordered)
            case .denied, .restricted:
                Button("去系统设置开启定位") { loc.openSystemSettings() }
                    .buttonStyle(.bordered)
            default:
                EmptyView()
            }
        }
    }
}

// MARK: - 轨迹详情

struct TrackDetailScreen: View {
    let track: RideTrack
    @ObservedObject private var store = RideStore.shared

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                RideMapView(coordinates: track.points.map(\.coordinate))
                    .frame(height: 300)
                    .clipShape(RoundedRectangle(cornerRadius: 16))

                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                    StatCard(title: "里程", value: String(format: "%.2f", track.distance / 1000), unit: "km")
                    StatCard(title: "时长", value: RideMath.formatDuration(track.duration), unit: "")
                    StatCard(title: "平均速度", value: String(format: "%.1f", RideMath.kmh(track.avgSpeed)), unit: "km/h")
                    StatCard(title: "最高速度", value: String(format: "%.1f", RideMath.kmh(track.maxSpeed)), unit: "km/h")
                    StatCard(title: "累计爬升", value: String(format: "%.0f", track.elevationGain), unit: "m")
                    StatCard(title: "采样点", value: "\(track.points.count)", unit: "个")
                }

                VStack(spacing: 10) {
                    Button {
                        let url = exportFile(track, format: "gpx")
                        RideNav.share([url])
                    } label: {
                        Label("导出 GPX（地图/运动 App 通用）", systemImage: "square.and.arrow.up")
                            .frame(maxWidth: .infinity).padding()
                    }
                    .buttonStyle(.borderedProminent)

                    Button {
                        let url = exportFile(track, format: "csv")
                        RideNav.share([url])
                    } label: {
                        Label("导出 CSV（表格）", systemImage: "tablecells")
                            .frame(maxWidth: .infinity).padding()
                    }
                    .buttonStyle(.bordered)
                }
            }
            .padding()
        }
        .navigationTitle(track.displayName)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func exportFile(_ track: RideTrack, format: String) -> URL {
        let ext = format
        let name = "ride-\(track.startedAt.timeIntervalSince1970).\(ext)"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        if format == "gpx" {
            try? GpxBuilder.data(for: track).write(to: url)
        } else {
            var csv = "timestamp,lat,lon,altitude_m,speed_kmh,course_deg,accuracy_m\n"
            let iso = ISO8601DateFormatter()
            for p in track.points {
                csv += "\(iso.string(from: p.timestamp)),\(p.lat),\(p.lon),\(p.altitude),"
                csv += "\(max(0, p.speed) * 3.6),\(p.course),\(p.horizontalAccuracy)\n"
            }
            try? csv.data(using: .utf8)?.write(to: url)
        }
        return url
    }
}

// MARK: - 停车找车

struct ParkingScreen: View {
    @ObservedObject private var store = RideStore.shared
    @StateObject private var loc = RideLocationManager.shared
    @State private var showingAdd = false
    @State private var note = ""

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                RideMapView(coordinates: [], pins: store.pins, showUserLocation: true, fitToCoordinates: false)
                    .frame(height: 320)
                    .clipShape(RoundedRectangle(cornerRadius: 16))
                    .overlay(alignment: .bottom) {
                        Button {
                            showingAdd = true
                        } label: {
                            Label("记录当前停车位置", systemImage: "mappin.circle.fill")
                                .font(.headline)
                                .padding()
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .padding()
                    }

                if store.pins.isEmpty {
                    ContentUnavailableViewCompat(title: "尚未记录停车点",
                                                 message: "停好车后点上方按钮，位置只保存在本机。",
                                                 symbol: "car")
                } else {
                    ForEach(store.pins) { pin in
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(pin.note?.isEmpty == false ? pin.note! : "停车位置")
                                    .font(.headline)
                                Text(Self.dateText(pin.date))
                                    .font(.caption).foregroundStyle(.secondary)
                                Text(String(format: "%.5f, %.5f", pin.lat, pin.lon))
                                    .font(.caption2).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button {
                                openMaps(lat: pin.lat, lon: pin.lon)
                            } label: {
                                Label("步行导航", systemImage: "figure.walk")
                            }
                            .buttonStyle(.bordered)
                        }
                        .padding(10)
                        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                store.deletePin(pin.id)
                            } label: { Label("删除", systemImage: "trash") }
                        }
                    }
                }
            }
            .padding()
        }
        .navigationTitle("停车找车")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            loc.bootstrap()
            loc.startDisplay()
        }
        .onDisappear { loc.stopDisplay() }
        .sheet(isPresented: $showingAdd) {
            NavigationStack {
                Form {
                    Section("备注（可选）") {
                        TextField("例如：商场 B2 停车场 C 区", text: $note)
                    }
                    Section {
                        if let c = loc.currentLocation {
                            Text(String(format: "%.5f, %.5f", c.coordinate.latitude, c.coordinate.longitude))
                                .font(.footnote)
                        } else {
                            Text("正在获取当前位置，请稍候…").foregroundStyle(.secondary)
                        }
                    }
                }
                .navigationTitle("记录停车点")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") { showingAdd = false; note = "" }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("保存") {
                            if let c = loc.currentLocation {
                                store.addPin(ParkingPin(id: UUID(), date: Date(),
                                                         lat: c.coordinate.latitude, lon: c.coordinate.longitude,
                                                         note: note.isEmpty ? nil : note))
                            }
                            showingAdd = false; note = ""
                        }
                        .disabled(loc.currentLocation == nil)
                    }
                }
            }
        }
    }

    private static func dateText(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_Hans_CN")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.string(from: date)
    }

    private func openMaps(lat: Double, lon: Double) {
        let url = URL(string: "http://maps.apple.com/?daddr=\(lat),\(lon)&dirflg=w")!
        UIApplication.shared.open(url)
    }
}

// MARK: - 加油 / 油耗

struct FuelScreen: View {
    var autoOpenAdd = false
    @ObservedObject private var store = RideStore.shared
    @State private var showingAdd = false
    @State private var didAutoOpen = false

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                summary
                Button {
                    showingAdd = true
                } label: {
                    Label("记一笔加油", systemImage: "fuelpump.fill")
                        .frame(maxWidth: .infinity).padding()
                }
                .buttonStyle(.borderedProminent)

                if store.fuelEntries.isEmpty {
                    ContentUnavailableViewCompat(title: "还没有加油记录",
                                                 message: "录入加油量、里程表读数和金额后自动计算百公里油耗。",
                                                 symbol: "fuelpump")
                } else {
                    ForEach(Array(store.fuelEntries.reversed())) { entry in
                        FuelRow(entry: entry,
                                consumption: consumption(for: entry.id))
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) {
                                    store.deleteFuel(entry.id)
                                } label: { Label("删除", systemImage: "trash") }
                            }
                    }
                }
                Text("口径：按里程表读数排序，相邻两次记录之间的加油量 ÷ 里程差 ×100；假设每次加油接近跳枪满油，中途补油会使结果偏高。")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            .padding()
        }
        .navigationTitle("加油与油耗")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            guard autoOpenAdd, !didAutoOpen else { return }
            didAutoOpen = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { showingAdd = true }
        }
        .sheet(isPresented: $showingAdd) { FuelAddSheet() }
    }

    private var summary: some View {
        let sorted = store.fuelEntries.sorted { $0.odometerKm < $1.odometerKm }
        let totalCost = store.fuelEntries.reduce(0) { $0 + $1.cost }
        let totalLiters = store.fuelEntries.reduce(0) { $0 + $1.liters }
        let rangeKm: Double = sorted.count >= 2 ? (sorted.last!.odometerKm - sorted.first!.odometerKm) : 0
        let avg = rangeKm > 0 ? totalLiters / rangeKm * 100 : nil
        return HStack(spacing: 10) {
            StatCard(title: "累计油费", value: String(format: "%.0f", totalCost), unit: "元")
            StatCard(title: "累计加油", value: String(format: "%.1f", totalLiters), unit: "L")
            StatCard(title: "平均油耗", value: avg.map { String(format: "%.2f", $0) } ?? "--", unit: "L/100km")
        }
    }

    private func consumption(for id: UUID) -> Double? {
        RideMath.fuelConsumption(store.fuelEntries).first { $0.entry.id == id }?.litersPer100Km
    }
}

struct FuelRow: View {
    let entry: FuelEntry
    let consumption: Double?

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(FuelRow.dateText(entry.date)).font(.headline)
                Text("\(String(format: "%.0f", entry.odometerKm)) km · \(String(format: "%.2f", entry.liters)) L · ¥\(String(format: "%.2f", entry.cost))")
                    .font(.caption).foregroundStyle(.secondary)
                if let note = entry.note, !note.isEmpty {
                    Text(note).font(.caption2).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if let consumption {
                Text(String(format: "%.2f", consumption))
                    .font(.title3).fontWeight(.semibold)
                Text("L/100km").font(.caption2).foregroundStyle(.secondary)
            }
        }
        .padding(10)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
    }

    static func dateText(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_Hans_CN")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.string(from: date)
    }
}

struct FuelAddSheet: View {
    @ObservedObject private var store = RideStore.shared
    @Environment(\.dismiss) private var dismiss

    @State private var date = Date()
    @State private var liters = ""
    @State private var odometer = ""
    @State private var cost = ""
    @State private var note = ""

    var body: some View {
        NavigationStack {
            Form {
                DatePicker("日期", selection: $date)
                TextField("里程表读数（km）", text: $odometer)
                    .keyboardType(.decimalPad)
                TextField("加油量（升）", text: $liters)
                    .keyboardType(.decimalPad)
                TextField("金额（元）", text: $cost)
                    .keyboardType(.decimalPad)
                TextField("备注（可选）", text: $note)
            }
            .navigationTitle("记一笔加油")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }
                        .disabled(!isValid)
                }
            }
        }
    }

    private var isValid: Bool {
        Double(liters) ?? 0 > 0
            && Double(odometer) ?? 0 > 0
            && Double(cost) != nil
    }

    private func save() {
        guard let l = Double(liters), let o = Double(odometer), let c = Double(cost) else { return }
        store.addFuel(FuelEntry(id: UUID(), date: date, liters: l,
                                odometerKm: o, cost: c,
                                note: note.isEmpty ? nil : note))
        dismiss()
    }
}

// MARK: - 实时速度卡片

struct SpeedScreen: View {
    @StateObject private var loc = RideLocationManager.shared
    @State private var overlayOn = RideOverlay.shared.isVisible

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                VStack(spacing: 2) {
                    Text(loc.speedMps >= 0 ? String(format: "%.0f", RideMath.kmh(loc.speedMps)) : "--")
                        .font(.system(size: 88, weight: .bold, design: .rounded))
                        .monospacedDigit()
                    Text("km/h").font(.title3).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 24))

                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                    StatCard(title: "海拔", value: loc.currentLocation.map { String(format: "%.0f", $0.altitude) } ?? "--", unit: "m")
                    StatCard(title: "航向", value: loc.headingDegrees >= 0 ? String(format: "%.0f°", loc.headingDegrees) : "--", unit: "")
                    StatCard(title: "水平精度", value: loc.accuracy >= 0 ? String(format: "%.0f", loc.accuracy) : "--", unit: "m")
                    StatCard(title: "坐标", value: loc.currentLocation.map { String(format: "%.4f,%.4f", $0.coordinate.latitude, $0.coordinate.longitude) } ?? "--", unit: "")
                }

                Toggle("开启悬浮速度卡片", isOn: $overlayOn)
                    .onChange(of: overlayOn) { on in
                        if on { RideOverlay.shared.show() } else { RideOverlay.shared.hide() }
                    }
                    .padding()
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16))

                permissionRow

                Text("数据来自 iPhone GPS，不是车机仪表。模拟器中速度来自模拟位置；室内/地下车库会出现漂移或无速度。")
                    .font(.caption2).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding()
        }
        .navigationTitle("实时速度")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            loc.bootstrap()
            loc.startDisplay()
        }
        .onDisappear { loc.stopDisplay() }
    }

    @ViewBuilder
    private var permissionRow: some View {
        switch loc.authorization {
        case .notDetermined:
            Button("授予定位权限") { loc.requestWhenInUse() }.buttonStyle(.bordered)
        case .denied, .restricted:
            Button("去系统设置开启定位") { loc.openSystemSettings() }.buttonStyle(.bordered)
        default:
            EmptyView()
        }
    }
}

// MARK: - 连接向导

struct ConnectionWizardScreen: View {
    @StateObject private var loc = RideLocationManager.shared
    @State private var items: [DiagItem] = []
    @State private var running = false

    private let steps = [
        ("1", "连接仪表 Wi-Fi", "在仪表上打开 Wi-Fi/热点，用 iPhone 连接该热点；确认没有连错其他网络。"),
        ("2", "在仪表打开投屏", "在 450CL-C 圆屏上进入 MotoPlay/投屏界面，等待仪表进入可连接状态。"),
        ("3", "选择 450CL-C 输出", "在 CarWithin 设置中确认输出为「春风 450CL-C 圆屏」（本版本已锁定）。"),
        ("4", "启动 CarPlay/PXC", "回到主界面启动连接；App 会通过 10920/10922 等端口协商视频与控制通道。"),
        ("5", "按自检结果排查", "运行下方自检；TCP 可达只代表端口开放，不代表 PXC 握手成功，握手失败请导出日志反馈。")
    ]

    var body: some View {
        List {
            Section("操作步骤（需实车）") {
                ForEach(steps, id: \.0) { step in
                    HStack(alignment: .top, spacing: 12) {
                        Text(step.0)
                            .font(.headline)
                            .frame(width: 26, height: 26)
                            .background(.tint, in: Circle())
                            .foregroundStyle(.white)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(step.1).font(.subheadline).fontWeight(.semibold)
                            Text(step.2).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }

            Section("本机自检（模拟器也可运行）") {
                Button {
                    Task { await run() }
                } label: {
                    HStack {
                        if running { ProgressView().controlSize(.small) }
                        Text(running ? "正在检测…" : "重新检测")
                    }
                }
                .disabled(running)

                if items.isEmpty {
                    Text("点击「重新检测」检查权限、Wi-Fi、IP、输出模式、端口与日志。")
                        .font(.footnote).foregroundStyle(.secondary)
                } else {
                    ForEach(items) { item in
                        DiagRow(item: item)
                    }
                }
            }

            Section {
                Button {
                    LocalDiagnosticLog.export { url in
                        if let url { RideNav.share([url]) }
                    }
                } label: {
                    Label("导出完整诊断日志", systemImage: "square.and.arrow.up")
                }
                Text("模拟器没有真实仪表硬件：Wi-Fi 名称、IP、端口、蓝牙状态可能为失败/未知，属于预期；步骤 1–4 必须在实车完成验证。")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("连接自检向导")
        .navigationBarTitleDisplayMode(.inline)
        .task { await run() }
    }

    private func run() async {
        running = true
        items = await RideDiagnostics.runChecks()
        running = false
    }
}

struct DiagRow: View {
    let item: DiagItem
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: item.level.icon)
                    .foregroundStyle(Color(item.level.tint))
                Text(item.title).font(.subheadline).fontWeight(.semibold)
                Spacer()
            }
            Text(item.detail).font(.caption).foregroundStyle(.secondary)
            if let advice = item.advice {
                Text("建议：\(advice)").font(.caption2).foregroundStyle(.tint)
            }
        }
        .padding(.vertical, 2)
    }
}

// MARK: - 悬浮速度卡片

@MainActor
final class RideOverlay: NSObject {
    static let shared = RideOverlay()
    private var window: UIWindow?
    private let manager = RideLocationManager.shared

    var isVisible: Bool { window != nil }

    func show() {
        guard window == nil else { return }
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first else { return }
        let window = UIWindow(windowScene: scene)
        let vc = UIHostingController(rootView: RideOverlayView())
        vc.view.backgroundColor = .clear
        window.rootViewController = vc
        window.windowLevel = .alert + 1
        window.frame = CGRect(x: 16, y: 64, width: 168, height: 92)
        window.isHidden = false
        self.window = window
        manager.startDisplay()
    }

    func hide() {
        window?.isHidden = true
        window = nil
        manager.stopDisplay()
    }
}

private struct RideOverlayView: View {
    @ObservedObject private var loc = RideLocationManager.shared
    @State private var offset: CGSize = .zero

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 0) {
                Text(loc.speedMps >= 0 ? String(format: "%.0f", RideMath.kmh(loc.speedMps)) : "--")
                    .font(.system(size: 34, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                Text("km/h")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.8))
            }
            Spacer()
            Button { RideOverlay.shared.hide() } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.title3)
                    .foregroundStyle(.white.opacity(0.8))
            }
        }
        .padding(.horizontal, 12)
        .frame(width: 168, height: 72)
        .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 16))
        .offset(offset)
        .gesture(DragGesture().onChanged { offset = $0.translation })
    }
}

// MARK: - 空态（兼容 iOS 16）

struct ContentUnavailableViewCompat: View {
    let title: String
    let message: String
    let symbol: String

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 40))
                .foregroundStyle(.secondary)
            Text(title).font(.headline)
            Text(message)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 32)
        .listRowBackground(Color.clear)
    }
}
