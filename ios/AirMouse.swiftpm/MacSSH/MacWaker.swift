import Darwin
import Foundation
import Network

/// 잠든 맥을 깨우는 데 필요한 정보. 맥이 깨어 있을 때 SSH로 읽어 저장해 둔다.
struct MacWakeInfo: Codable, Equatable {
    /// 예: "a1:b2:c3:d4:e5:f6"
    var mac: String
    var ip: String?
    var mask: String?

    var macBytes: [UInt8]? {
        let bytes = mac.split(separator: ":").compactMap { UInt8($0, radix: 16) }
        return bytes.count == 6 ? bytes : nil
    }

    /// 같은 네트워크 전체로 보내는 주소 (예: 192.168.0.255)
    var broadcast: String? {
        guard let ip = ip.flatMap(Self.ipv4), let mask = mask.flatMap(Self.ipv4) else { return nil }
        let value = (ip & mask) | ~mask
        return (0..<4).map { String((value >> (24 - $0 * 8)) & 0xFF) }.joined(separator: ".")
    }

    private static func ipv4(_ text: String) -> UInt32? {
        let parts = text.split(separator: ".").compactMap { UInt32($0) }
        guard parts.count == 4, parts.allSatisfy({ $0 < 256 }) else { return nil }
        return parts.reduce(0) { $0 << 8 | $1 }
    }
}

/// 잠든 맥을 깨운다. 두 가지를 함께 시도한다.
/// 1. Wake-on-LAN 매직 패킷: 맥의 '네트워크 접근 시 깨우기'가 켜져 있어야 한다 (유선 연결이면 가장 확실)
/// 2. SSH 포트 접속 시도: 집에 Apple TV·HomePod가 있으면 이들이 잠든 맥 대신 응답하다가 접속이 오면 맥을 깨운다
enum MacWaker {
    static func wake(host: String, port: Int, info: MacWakeInfo?) {
        DispatchQueue.global(qos: .userInitiated).async {
            if let info, let bytes = info.macBytes {
                let packet = [UInt8](repeating: 0xFF, count: 6) + (0..<16).flatMap { _ in bytes }
                var targets = ["255.255.255.255"]
                if let broadcast = info.broadcast { targets.append(broadcast) }
                if let ip = info.ip { targets.append(ip) }
                for target in targets {
                    for port: UInt16 in [9, 7] { sendUDP(packet, to: target, port: port) }
                }
            }
            knock(host: host, port: port)
        }
    }

    /// 실패해도 조용히 넘어간다 (브로드캐스트는 iOS가 막을 수 있어 여러 주소로 보낸다)
    private static func sendUDP(_ packet: [UInt8], to address: String, port: UInt16) {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return }
        defer { close(fd) }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &on, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        guard inet_pton(AF_INET, address, &addr.sin_addr) == 1 else { return }

        packet.withUnsafeBytes { buffer in
            withUnsafePointer(to: &addr) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                    _ = sendto(fd, buffer.baseAddress, buffer.count, 0, sockaddrPointer,
                               socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
    }

    /// SSH 포트에 잠깐 접속했다가 끊는다
    private static func knock(host: String, port: Int) {
        guard let nwPort = NWEndpoint.Port(rawValue: UInt16(clamping: port)) else { return }
        let connection = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .tcp)
        connection.start(queue: .global(qos: .utility))
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 4) { connection.cancel() }
    }
}
