import CoreBluetooth
import CoreLocation
import Darwin
import Foundation
import Network
import NetworkExtension

/// 450CL-C 连接自检：只做本机可验证项，不冒充车机握手成功。
struct DiagItem: Identifiable {
    let id = UUID()
    enum Level { case ok, warn, fail, unknown
        var icon: String {
            switch self {
            case .ok: return "checkmark.circle.fill"
            case .warn: return "exclamationmark.triangle.fill"
            case .fail: return "xmark.octagon.fill"
            case .unknown: return "questionmark.circle"
            }
        }
        var tint: String {
            switch self {
            case .ok: return "systemGreen"
            case .warn: return "systemOrange"
            case .fail: return "systemRed"
            case .unknown: return "systemGray"
            }
        }
    }
    let title: String
    let level: Level
    let detail: String
    let advice: String?
}

@MainActor
enum RideDiagnostics {
    static let outputKey = "headUnitOutputV2"
    /// 与 ReceiverViewController.HeadUnitOutput 枚举顺序一致（cfmoto450CLC 为第 29 个 case）。
    static let cfmoto450CLCOutputRaw = 28
    static let addressKey = "cfmotoAddress"
    /// 公开逆向得到的 PXC 通道端口；10930 为工程内自动探测默认端口。
    static let candidatePorts = [10922, 10930, 10920]

    static func runChecks() async -> [DiagItem] {
        var items: [DiagItem] = []

        // 1. 定位权限（读取 Wi-Fi 名称在 iOS 13+ 也需要）
        let auth = RideLocationManager.shared.authorization
        switch auth {
        case .always, .whenInUse:
            items.append(.init(title: "定位权限", level: .ok,
                               detail: auth == .always ? "始终允许" : "仅使用期间（读 Wi-Fi 名称够用）",
                               advice: nil))
        case .notDetermined:
            items.append(.init(title: "定位权限", level: .warn, detail: "尚未授权",
                               advice: "点击「授予定位权限」，用于读取当前 Wi-Fi 名称与骑行轨迹。"))
        case .denied, .restricted:
            items.append(.init(title: "定位权限", level: .fail, detail: "已拒绝或受限制",
                               advice: "到系统设置 → CarWithin → 位置 中允许定位。"))
        }

        print("RIDE_DIAG stage1 auth=\(auth.title)")
        // 2. 当前 Wi-Fi SSID
        let ssid = await currentSSID()
        print("RIDE_DIAG stage2 ssid=\(ssid ?? "nil")")
        if let ssid {
            let looksLikeCfmoto = ssid.lowercased().contains("cfmoto")
                || ssid.lowercased().contains("moto") || ssid.contains("春风")
            items.append(.init(
                title: "当前 Wi-Fi",
                level: looksLikeCfmoto ? .ok : .warn,
                detail: ssid,
                advice: looksLikeCfmoto ? nil : "未发现明显的春风/摩托热点名称，请确认已连接仪表发出的 Wi-Fi。"))
        } else {
            items.append(.init(title: "当前 Wi-Fi", level: .unknown,
                               detail: "读不到 SSID（需定位权限，且部分系统版本需手动授权）",
                               advice: "确认已连接仪表 Wi-Fi，并授予定位权限；可在设置中手动填写仪表 IP。"))
        }

        // 3. 本机局域网 IP
        if let ip = localIPv4Address() {
            items.append(.init(title: "本机局域网 IP", level: .ok, detail: ip, advice: nil))
        } else {
            items.append(.init(title: "本机局域网 IP", level: .warn, detail: "未获取到 en0 地址",
                               advice: "确认 iPhone 已加入仪表 Wi-Fi 且未开启 VPN/私有地址限制。"))
        }

        // 4. 输出模式
        let raw = UserDefaults.standard.integer(forKey: outputKey)
        if raw == cfmoto450CLCOutputRaw {
            items.append(.init(title: "输出模式", level: .ok, detail: "春风 450CL-C 圆屏（\(raw)）", advice: nil))
        } else {
            items.append(.init(title: "输出模式", level: .fail,
                               detail: raw == 0 ? "未持久化选择（默认应为 450CL-C）" : "当前持久化值 \(raw)，不是 450CL-C（\(cfmoto450CLCOutputRaw)）",
                               advice: "回到设置页确认输出已锁定为「春风 450CL-C 圆屏」。"))
        }

        // 5. 仪表 IP
        let typed = UserDefaults.standard.string(forKey: addressKey)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let targetIP: String
        if !typed.isEmpty {
            targetIP = typed
            items.append(.init(title: "仪表 IP（手动填写）", level: .ok, detail: targetIP, advice: nil))
        } else if let local = localIPv4Address(), let gateway = inferredGateway(from: local) {
            targetIP = gateway
            items.append(.init(title: "仪表 IP（按网段推断）", level: .warn,
                               detail: "未手动填写，推断网关为 \(gateway)（推断，未经车机证实）",
                               advice: "若连接失败，请在仪表 Wi-Fi 详情中查看实际网关 IP 并填入设置页。"))
        } else {
            targetIP = ""
            items.append(.init(title: "仪表 IP", level: .fail, detail: "无法推断网段",
                               advice: "请在设置页手动填写仪表 IP（通常为 192.168.x.1）。"))
        }

        print("RIDE_DIAG stage6 ssid/ip/output done")
        // 6. 蓝牙（仅辅助项）
        let bt = await bluetoothState()
        print("RIDE_DIAG stage7 bt done \(bt.detail)")
        items.append(.init(title: "蓝牙状态（辅助）", level: bt.level, detail: bt.detail,
                           advice: bt.level == .warn ? "蓝牙不是投屏必需；若仪表通过蓝牙配网，请确认已配对。" : nil))

        // 7. 端口 TCP 探测
        if !targetIP.isEmpty {
            for port in candidatePorts {
                print("RIDE_DIAG tcp start \(targetIP):\(port)")
                let result = await tcpProbe(host: targetIP, port: port)
                print("RIDE_DIAG tcp done \(port) open=\(result.open)")
                items.append(.init(
                    title: "TCP 端口 \(port)",
                    level: result.open ? .ok : .fail,
                    detail: result.open ? "连接成功（端口开放）" : "连接失败/超时（\(result.reason)）",
                    advice: result.open ? nil : "确认仪表已开启投屏/MotoPlay 且 iPhone 与仪表在同一 Wi-Fi；不同固件端口可能不同。"))
            }
        }

        // 8. 本地诊断日志
        items.append(contentsOf: logChecks())
        print("RIDE_DIAG done items=\(items.count)")
        return items
    }

    // MARK: - Wi-Fi

    private static func currentSSID() async -> String? {
        await withTaskGroup(of: String?.self) { group in
            group.addTask {
                await withCheckedContinuation { continuation in
                    NEHotspotNetwork.fetchCurrent { network in
                        continuation.resume(returning: network?.ssid)
                    }
                }
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                return nil
            }
            let result = await group.next() ?? nil
            group.cancelAll()
            return result
        }
    }

    // MARK: - 网络接口

    static func localIPv4Address() -> String? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }
        var address: String?
        for ptr in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let flags = Int32(ptr.pointee.ifa_flags)
            guard (flags & IFF_UP) == IFF_UP, (flags & IFF_LOOPBACK) == 0 else { continue }
            let name = String(cString: ptr.pointee.ifa_name)
            guard name == "en0", let addr = ptr.pointee.ifa_addr else { continue }
            guard addr.pointee.sa_family == AF_INET else { continue }
            var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(addr, socklen_t(addr.pointee.sa_len), &hostname, socklen_t(hostname.count),
                           nil, 0, NI_NUMERICHOST) == 0 {
                address = String(cString: hostname)
            }
        }
        return address
    }

    static func inferredGateway(from ip: String) -> String? {
        let parts = ip.split(separator: ".")
        guard parts.count == 4, let last = parts.last, Int(last) ?? 0 > 0 else { return nil }
        return parts.dropLast().joined(separator: ".") + ".1"
    }

    // MARK: - TCP

    private struct TCPResult { let open: Bool; let reason: String }

    private static func tcpProbe(host: String, port: Int) async -> TCPResult {
        await withCheckedContinuation { continuation in
            let connection = NWConnection(host: NWEndpoint.Host(host),
                                          port: NWEndpoint.Port(integerLiteral: UInt16(port)),
                                          using: .tcp)
            let resumed = Resumable()
            let timeout = DispatchWorkItem {
                connection.cancel()
                if resumed.once() { continuation.resume(returning: TCPResult(open: false, reason: "2.5 秒超时")) }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + 2.5, execute: timeout)
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    timeout.cancel()
                    connection.cancel()
                    if resumed.once() { continuation.resume(returning: TCPResult(open: true, reason: "ready")) }
                case .failed(let error):
                    timeout.cancel()
                    connection.cancel()
                    if resumed.once() {
                        continuation.resume(returning: TCPResult(open: false, reason: error.localizedDescription))
                    }
                case .cancelled:
                    timeout.cancel()
                    if resumed.once() { continuation.resume(returning: TCPResult(open: false, reason: "已取消")) }
                default:
                    break
                }
            }
            connection.start(queue: .global())
        }
    }

    private final class Resumable: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        func once() -> Bool {
            lock.lock(); defer { lock.unlock() }
            guard !done else { return false }
            done = true; return true
        }
    }

    // MARK: - 蓝牙

    private static func bluetoothState() async -> (level: DiagItem.Level, detail: String) {
        await withCheckedContinuation { continuation in
            final class Holder: NSObject, CBCentralManagerDelegate {
                var central: CBCentralManager?
                var didResume = false
                let continuation: CheckedContinuation<(level: DiagItem.Level, detail: String), Never>
                init(continuation: CheckedContinuation<(level: DiagItem.Level, detail: String), Never>) {
                    self.continuation = continuation
                }
                func centralManagerDidUpdateState(_ central: CBCentralManager) {
                    print("RIDE_DIAG bt delegate state=\(central.state.rawValue)")
                    guard !didResume else { return }
                    didResume = true
                    let text: String
                    switch central.authorization {
                    case .allowedAlways: text = "已授权（\(stateText(central.state))）"
                    default: text = "未授权/不可用（\(stateText(central.state))）"
                    }
                    let level: DiagItem.Level
                    switch central.state {
                    case .poweredOn: level = .ok
                    case .unsupported, .poweredOff: level = .warn
                    default: level = .unknown
                    }
                    continuation.resume(returning: (level, text))
                }
                private func stateText(_ state: CBManagerState) -> String {
                    switch state {
                    case .unknown: return "未知"
                    case .resetting: return "重置中"
                    case .unsupported: return "不支持"
                    case .unauthorized: return "未授权"
                    case .poweredOff: return "已关闭"
                    case .poweredOn: return "已开启"
                    @unknown default: return "未知"
                    }
                }
            }
            print("RIDE_DIAG bt init begin")
            let holder = Holder(continuation: continuation)
            holder.central = CBCentralManager(delegate: holder, queue: nil)
            print("RIDE_DIAG bt init done")
            // CBCentralManager.delegate 为 weak，这里必须由超时块强持有 holder 与 central。
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [holder] in
                print("RIDE_DIAG bt timeout fired")
                guard !holder.didResume else { return }
                holder.didResume = true
                continuation.resume(returning: (.unknown, "蓝牙状态读取超时"))
            }
        }
    }

    // MARK: - 日志分析

    static func logChecks() -> [DiagItem] {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Diagnostics", isDirectory: true)
        let lines = ["current.log", "previous.log"].flatMap { name -> [String] in
            guard let data = try? Data(contentsOf: dir.appendingPathComponent(name)),
                  let text = String(data: data, encoding: .utf8) else { return [] }
            return text.components(separatedBy: .newlines)
        }
        guard !lines.isEmpty else {
            return [.init(title: "本地诊断日志", level: .unknown,
                          detail: "暂无日志（还没启动过投屏连接）", advice: nil)]
        }

        let keywords = ["拒绝", "reset", "超时", "未找到", "失败", "error", "refused", "timeout"]
        let hits = lines.filter { line in
            keywords.contains { line.localizedCaseInsensitiveContains($0) }
        }
        if hits.isEmpty {
            return [.init(title: "本地诊断日志", level: .ok,
                          detail: "近 \(lines.count) 行日志未见错误关键词", advice: nil)]
        }
        let tail = Array(hits.suffix(3)).joined(separator: "\n")
        return [.init(title: "本地诊断日志", level: .warn,
                      detail: "发现 \(hits.count) 行疑似错误，最后几行：\n\(tail)",
                      advice: "按上方端口/IP 检查后重试；也可在设置页导出完整诊断日志。")]
    }
}
