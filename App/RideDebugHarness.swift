#if DEBUG
import UIKit

/// 仅用于模拟器自动化验证的启动参数钩子；Release 构建不编译本文件。
/// 用法示例：
///   simctl launch <udid> <bundle> -ridePage record -rideAutoStart -rideStopAfter 20
enum RideDebugHarness {
    static func run(navigation: UINavigationController) {
        let args = ProcessInfo.processInfo.arguments

        func value(_ key: String) -> String? {
            if let index = args.firstIndex(of: key), index + 1 < args.count {
                return args[index + 1]
            }
            if let hit = args.first(where: { $0.hasPrefix(key + "=") }) {
                return String(hit.dropFirst(key.count + 1))
            }
            return nil
        }

        let page = value("-ridePage")
        let autoStart = args.contains("-rideAutoStart")
        let stopAfter = value("-rideStopAfter").flatMap(Double.init)
        let seed = args.contains("-rideSeed")
        let savePin = args.contains("-rideSavePin")
        let export = args.contains("-rideExport")
        let share = args.contains("-rideShare")
        let fuelAdd = args.contains("-rideFuelAdd")
        let overlay = args.contains("-rideOverlay")
        let scrollYText = value("-rideScrollY")
        let scrollY = scrollYText.flatMap(Double.init)
        let delay = value("-rideDelay").flatMap(Double.init) ?? 0.6

        if scrollYText != nil {
            func performScroll() {
                guard let window = UIApplication.shared.connectedScenes
                    .compactMap({ $0 as? UIWindowScene }).flatMap({ $0.windows }).first(where: { $0.isKeyWindow }) else { return }
                func findScroll(_ view: UIView) -> UIScrollView? {
                    if let s = view as? UIScrollView { return s }
                    for sub in view.subviews { if let hit = findScroll(sub) { return hit } }
                    return nil
                }
                if let sv = findScroll(window) {
                    let target: CGFloat = scrollYText == "bottom"
                        ? max(0, sv.contentSize.height - sv.bounds.height)
                        : (scrollY ?? 0)
                    sv.setContentOffset(CGPoint(x: 0, y: target), animated: false)
                    print("RIDE_DEBUG scrolled y=\(target) max=\(sv.contentSize.height - sv.bounds.height)")
                }
            }
            for t in [20.0, 24.0, 28.0, 31.0] {
                DispatchQueue.main.asyncAfter(deadline: .now() + t) { performScroll() }
            }
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            if seed { seedData() }

            if page == "settings" {
                if let receiver = navigation.viewControllers.first as? ReceiverViewController {
                    receiver.revealSettings()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                        // 滚动到「骑行助手」分区（第 4 个 section）。
                        let presented = receiver.presentedViewController
                        let settings = (presented as? UINavigationController)?.topViewController
                            ?? presented
                        if let settings = settings as? SettingsPageController,
                           let table = settings.tableView {
                            let section = min(3, max(0, table.numberOfSections - 1))
                            if table.numberOfRows(inSection: section) > 0 {
                                table.scrollToRow(at: IndexPath(row: 0, section: section),
                                                  at: .top, animated: false)
                            }
                        }
                    }
                }
            } else {
                let target: UIViewController?
                switch page {
                case "tracks": target = RideKitEntry.tracks()
                case "record": target = RideKitEntry.record()
                case "speed": target = RideKitEntry.speed()
                case "parking": target = RideKitEntry.parking()
                case "fuel": target = RideKitEntry.fuel(autoOpenAdd: fuelAdd)
                case "wizard": target = RideKitEntry.wizard()
                default: target = nil
                }
                if let target { navigation.pushViewController(target, animated: false) }
            }

            if savePin {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                    if let coordinate = RideLocationManager.shared.currentLocation?.coordinate {
                        RideStore.shared.addPin(ParkingPin(id: UUID(), date: Date(),
                                                          lat: coordinate.latitude, lon: coordinate.longitude,
                                                          note: "模拟器测试停车点"))
                        print("RIDE_DEBUG pin saved \(coordinate.latitude),\(coordinate.longitude)")
                    } else {
                        print("RIDE_DEBUG no location for pin")
                    }
                }
            }

            if autoStart {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                    RideLocationManager.shared.startManual()
                    print("RIDE_DEBUG auto start")
                    if let stopAfter {
                        DispatchQueue.main.asyncAfter(deadline: .now() + stopAfter) {
                            if let track = RideLocationManager.shared.stop() {
                                print("RIDE_DEBUG saved track points=\(track.points.count) dist=\(track.distance)")
                                navigation.pushViewController(RideKitEntry.detail(track), animated: true)
                                if export { exportArtifacts() }
                            } else {
                                print("RIDE_DEBUG stop produced no track")
                            }
                        }
                    }
                }
            }

            if overlay {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                    RideOverlay.shared.show()
                }
            }

            if export {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    exportArtifacts()
                }
            }

            if share {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    if let track = RideStore.shared.tracks.first {
                        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                        let url = docs.appendingPathComponent("ride-share.gpx")
                        try? GpxBuilder.data(for: track).write(to: url)
                        RideNav.share([url])
                        print("RIDE_DEBUG share \(url.path)")
                    }
                }
            }
        }
    }

    private static func seedData() {
        let store = RideStore.shared
        let calendar = Calendar.current
        let now = Date()
        // 三条加油记录：里程递增，用于验证相邻区间油耗计算。
        let seeds: [(Double, Double, Double)] = [
            (10_000, 9.5, 76.0),
            (10_420, 10.2, 82.0), // 420 km / 10.2 L => 2.43 L/100km（示例口径）
            (10_830, 9.8, 79.0)   // 410 km / 9.8 L => 2.39 L/100km
        ]
        for (index, item) in seeds.enumerated() {
            store.addFuel(FuelEntry(id: UUID(),
                                    date: calendar.date(byAdding: .day, value: -(20 - index * 7), to: now)!,
                                    liters: item.1, odometerKm: item.0, cost: item.2,
                                    note: index == 2 ? "满油跳枪" : nil))
        }
        store.addPin(ParkingPin(id: UUID(), date: now.addingTimeInterval(-3600),
                                lat: 31.2304, lon: 121.4737, note: "测试：陆家嘴停车场"))
        print("RIDE_DEBUG seeded fuel=\(store.fuelEntries.count) pins=\(store.pins.count)")
    }

    private static func exportArtifacts() {
        let store = RideStore.shared
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        if let track = store.tracks.first {
            let gpx = docs.appendingPathComponent("ride-debug.gpx")
            try? GpxBuilder.data(for: track).write(to: gpx)
            let csv = docs.appendingPathComponent("ride-debug.csv")
            var text = "timestamp,lat,lon,altitude_m,speed_kmh,course_deg,accuracy_m\n"
            let iso = ISO8601DateFormatter()
            for p in track.points {
                text += "\(iso.string(from: p.timestamp)),\(p.lat),\(p.lon),\(p.altitude),\(max(0,p.speed)*3.6),\(p.course),\(p.horizontalAccuracy)\n"
            }
            try? text.data(using: .utf8)?.write(to: csv)
            print("RIDE_DEBUG exported \(gpx.path)")
            print("RIDE_DEBUG exported \(csv.path)")
        }
        print("RIDE_DEBUG summary tracks=\(store.tracks.count) pins=\(store.pins.count) fuel=\(store.fuelEntries.count)")
    }
}
#endif
