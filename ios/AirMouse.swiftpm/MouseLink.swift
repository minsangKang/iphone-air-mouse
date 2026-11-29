import Darwin
import Foundation

/// PC 서버와 UDP로 통신하고, 같은 Wi-Fi에 있는 서버를 자동으로 찾는다.
///
/// - 찾기: 내 Wi-Fi 대역의 모든 주소에 "HELLO"를 보내고 "AIRMOUSE <PC이름>" 답장을 기다린다.
///   (브로드캐스트는 iOS에서 Apple 승인 권한이 필요해서, 주소마다 하나씩 보내는 방식을 쓴다)
/// - 연결 확인: 1초마다 "P"를 보내고 3초 안에 "PONG"이 오면 연결된 것으로 본다.
final class MouseLink: ObservableObject {
    struct Server: Identifiable, Hashable {
        let host: String
        let name: String
        var id: String { host }
    }

    @Published private(set) var isConnected = false
    @Published private(set) var current: Server?
    @Published private(set) var servers: [Server] = []
    @Published private(set) var isScanning = false

    /// 게임박스 버튼을 만들 때 PC 키보드로 누른 키를 감지하는 상태
    enum CaptureState: Equatable {
        case idle, waiting
        case captured(GameAction)
        case failed(String)
    }
    @Published private(set) var capture = CaptureState.idle
    private var captureTimeout: DispatchWorkItem?

    private(set) var port: UInt16

    private let defaults = UserDefaults.standard
    private let queue = DispatchQueue(label: "airmouse.link")
    private let lock = NSLock()          // 아래 두 값은 여러 스레드에서 읽으므로 lock으로 보호
    private var fd: Int32 = -1
    private var targetIP: UInt32?        // 호스트 바이트 순서

    private var readSource: DispatchSourceRead?
    private var timer: Timer?
    private var lastPong = Date.distantPast
    private var lastSweep = Date.distantPast
    private var lastSeen: [String: Date] = [:]   // PC별로 마지막으로 응답한 시각

    init() {
        let saved = defaults.integer(forKey: "port")
        port = (1...65535).contains(saved) ? UInt16(saved) : 50505
    }

    // MARK: - 시작 / 정지 (앱이 화면에 보일 때만 동작)

    func start() {
        guard fd < 0 else { return }
        let sock = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard sock >= 0 else { return }
        _ = fcntl(sock, F_SETFL, fcntl(sock, F_GETFL) | O_NONBLOCK)

        let source = DispatchSource.makeReadSource(fileDescriptor: sock, queue: queue)
        source.setEventHandler { [weak self] in self?.receiveAll(from: sock) }
        source.setCancelHandler { close(sock) }
        source.resume()
        readSource = source
        lock.withLock { fd = sock }

        // 마지막으로 쓰던 PC부터 다시 연결해 본다
        if current == nil, let host = defaults.string(forKey: "host"), Self.parseIPv4(host) != nil {
            select(Server(host: host, name: defaults.string(forKey: "hostName") ?? host))
        }

        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        lastSweep = .distantPast
        tick()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        lock.withLock { fd = -1 }
        readSource?.cancel()
        readSource = nil
        isConnected = false
    }

    // MARK: - 연결 대상 고르기

    func connect(to server: Server) {
        select(server)
        tick()
    }

    /// 직접 입력한 주소로 연결한다. 올바른 IPv4 주소가 아니면 false.
    @discardableResult
    func connect(host: String, port newPort: Int) -> Bool {
        let host = host.trimmingCharacters(in: .whitespaces)
        guard Self.parseIPv4(host) != nil else { return false }
        if (1...65535).contains(newPort), UInt16(newPort) != port {
            lock.withLock { port = UInt16(newPort) }
            defaults.set(newPort, forKey: "port")
            // 같은 PC라도 포트가 바뀌면 연결을 처음부터 다시 확인
            isConnected = false
            lastPong = .distantPast
        }
        connect(to: servers.first { $0.host == host } ?? Server(host: host, name: host))
        return true
    }

    /// 서버 목록을 비우고 다시 찾는다.
    func rescan() {
        servers = current.map { isConnected ? [$0] : [] } ?? []
        sweep()
        isScanning = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.isScanning = false }
    }

    private func select(_ server: Server) {
        guard let ip = Self.parseIPv4(server.host) else { return }
        if current?.host != server.host {
            isConnected = false
            lastPong = .distantPast
        }
        current = server
        lock.withLock { targetIP = ip }
        defaults.set(server.host, forKey: "host")
        defaults.set(server.name, forKey: "hostName")
    }

    // MARK: - 보내기

    /// 명령 한 줄(또는 줄바꿈으로 묶은 여러 줄)을 보낸다. 예: "M 3 -2", "D L\nU L", "S 120"
    func send(_ command: String) {
        let bytes = Array(command.utf8)
        lock.withLock {
            guard let ip = targetIP else { return }
            rawSend(bytes, to: ip)
        }
    }

    /// lock을 잡은 상태에서만 호출한다.
    private func rawSend(_ bytes: [UInt8], to ip: UInt32) {
        guard fd >= 0 else { return }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr.s_addr = ip.bigEndian
        bytes.withUnsafeBytes { buf in
            withUnsafePointer(to: &addr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    _ = sendto(fd, buf.baseAddress, buf.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
    }

    private func tick() {
        if isConnected, Date().timeIntervalSince(lastPong) > 3 {
            isConnected = false
        }
        if current != nil {
            send("P")
        }
        // 연결 전에는 3초마다, 연결된 뒤에도 10초마다 다시 찾아서 새로 켜진 PC가 목록에 나타나게 한다
        if Date().timeIntervalSince(lastSweep) >= (isConnected ? 10 : 3) {
            sweep()
        }
        // 30초 넘게 응답이 없는 PC는 목록에서 뺀다 (연결 중인 PC는 유지)
        let now = Date()
        let stale = servers.filter {
            $0.host != current?.host && now.timeIntervalSince(lastSeen[$0.host] ?? .distantPast) > 30
        }
        if !stale.isEmpty { servers.removeAll { server in stale.contains(server) } }
    }

    /// 내 Wi-Fi 대역의 모든 주소에 "HELLO"를 보낸다.
    private func sweep() {
        lastSweep = Date()
        let hosts = Self.localHosts()
        let payload = Array("HELLO".utf8)
        queue.async { [weak self] in
            for (i, ip) in hosts.enumerated() {
                guard let self else { return }
                self.lock.withLock { self.rawSend(payload, to: ip) }
                if i % 32 == 31 { usleep(2000) }   // 한꺼번에 보내면 일부가 버려져서 조금씩 나눠 보냄
            }
        }
    }

    // MARK: - 받기

    private func receiveAll(from sock: Int32) {
        var buffer = [UInt8](repeating: 0, count: 512)
        while true {
            var addr = sockaddr_in()
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            let count = buffer.withUnsafeMutableBytes { buf in
                withUnsafeMutablePointer(to: &addr) { ptr in
                    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        recvfrom(sock, buf.baseAddress, buf.count, 0, $0, &len)
                    }
                }
            }
            guard count > 0 else { return }
            let text = String(decoding: buffer[0..<count], as: UTF8.self)
            let host = Self.format(UInt32(bigEndian: addr.sin_addr.s_addr))
            DispatchQueue.main.async { [weak self] in self?.handleReply(text, from: host) }
        }
    }

    // MARK: - PC 키 감지

    func startCapture() {
        captureTimeout?.cancel()
        capture = .waiting
        send("CAPTURE")
        let timeout = DispatchWorkItem { [weak self] in
            if self?.capture == .waiting { self?.capture = .failed("PC에서 응답이 없어요. 서버가 최신인지 확인해 주세요.") }
        }
        captureTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 25, execute: timeout)
    }

    func stopCapture() {
        captureTimeout?.cancel()
        if capture == .waiting { send("CAPTURE_STOP") }
        capture = .idle
    }

    private func handleCapture(_ text: String) {
        captureTimeout?.cancel()
        if text.hasPrefix("CAPTURED ") {
            // CAPTURED vk scan ext mods 이름...
            let parts = text.split(separator: " ", maxSplits: 5).map(String.init)
            guard parts.count == 6, let vk = Int(parts[1]), let scan = Int(parts[2]),
                  let ext = Int(parts[3]), let mods = Int(parts[4]) else { return }
            capture = .captured(GameAction(kind: .key, vk: vk, scan: scan, ext: ext != 0, mods: mods, name: parts[5]))
        } else {
            let reason = text.dropFirst("CAPTURE_FAIL".count).trimmingCharacters(in: .whitespaces)
            switch reason {
            case "permission": capture = .failed("PC 서버에 키 감지 권한이 없어요. (Mac: 손쉬운 사용 권한)")
            case "unsupported": capture = .failed("이 PC에서는 키 감지를 지원하지 않아요. 목록에서 골라 주세요.")
            default: capture = .failed("시간이 지나서 감지를 멈췄어요.")
            }
        }
    }

    private func handleReply(_ text: String, from host: String) {
        if text.hasPrefix("CAPTURED ") || text.hasPrefix("CAPTURE_FAIL") {
            if host == current?.host, capture == .waiting { handleCapture(text) }
            return
        }
        if text == "PONG" {
            guard host == current?.host else { return }
            lastPong = Date()
            if !isConnected { isConnected = true }
            return
        }
        guard text.hasPrefix("AIRMOUSE") else { return }

        // "내PC.local" 같은 도메인 꼬리는 떼고 보여준다
        let name = text.dropFirst("AIRMOUSE".count).trimmingCharacters(in: .whitespaces)
            .split(separator: ".").first.map(String.init) ?? ""
        let server = Server(host: host, name: name.isEmpty ? host : name)
        lastSeen[host] = Date()
        if let index = servers.firstIndex(where: { $0.host == host }) {
            servers[index] = server
        } else {
            servers.append(server)
        }
        if current?.host == host {
            select(server)   // PC 이름 갱신
        } else if !isConnected {
            // 아직 연결 전이면, 마지막에 쓰던 PC가 응답했는지 보고 아니면 처음 찾은 PC에 연결
            let preferred = defaults.string(forKey: "host")
            connect(to: servers.first { $0.host == preferred } ?? server)
        }
    }

    // MARK: - 주소 도우미

    static func parseIPv4(_ text: String) -> UInt32? {
        var addr = in_addr()
        guard inet_pton(AF_INET, text, &addr) == 1 else { return nil }
        return UInt32(bigEndian: addr.s_addr)
    }

    static func format(_ ip: UInt32) -> String {
        "\(ip >> 24 & 0xFF).\(ip >> 16 & 0xFF).\(ip >> 8 & 0xFF).\(ip & 0xFF)"
    }

    /// Wi-Fi(en*)와 개인용 핫스팟(bridge*) 대역의 모든 주소
    static func localHosts() -> [UInt32] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [] }
        defer { freeifaddrs(list) }

        var seen = Set<UInt32>()
        var result: [UInt32] = []
        for ptr in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let ifa = ptr.pointee
            let flags = Int32(ifa.ifa_flags)
            let name = String(cString: ifa.ifa_name)
            guard flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0,
                  name.hasPrefix("en") || name.hasPrefix("bridge"),
                  let sa = ifa.ifa_addr, sa.pointee.sa_family == sa_family_t(AF_INET),
                  let nm = ifa.ifa_netmask else { continue }

            let ip = ipv4(of: sa)
            var mask = ipv4(of: nm)
            if mask.nonzeroBitCount < 22 { mask = 0xFFFF_FF00 }   // 대역이 너무 넓으면 내 주소 근처 254개만
            let network = ip & mask
            let broadcast = network | ~mask
            guard broadcast > network &+ 1 else { continue }
            for host in (network + 1)..<broadcast where seen.insert(host).inserted {
                result.append(host)
            }
        }
        return result
    }

    private static func ipv4(of sa: UnsafeMutablePointer<sockaddr>) -> UInt32 {
        sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
            UInt32(bigEndian: $0.pointee.sin_addr.s_addr)
        }
    }
}
