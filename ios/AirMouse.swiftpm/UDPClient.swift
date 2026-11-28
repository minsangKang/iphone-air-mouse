import Foundation
import Network

/// PC 서버로 UDP 명령을 보내고, 1초마다 연결 상태를 확인한다.
final class UDPClient: ObservableObject {
    @Published private(set) var isConnected = false

    private var connection: NWConnection?
    private let queue = DispatchQueue(label: "airmouse.udp")
    private var pingTimer: Timer?
    private var lastPong = Date.distantPast

    /// 서버 주소로 연결한다. (UDP라 실제 연결은 없고, 보낼 대상을 정하는 것)
    func connect(host: String, port: Int) {
        disconnect()
        let trimmed = host.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty,
              let nwPort = NWEndpoint.Port(rawValue: UInt16(clamping: port)) else { return }

        let conn = NWConnection(host: NWEndpoint.Host(trimmed), port: nwPort, using: .udp)
        conn.stateUpdateHandler = { [weak self] state in
            if case .ready = state {
                self?.receive(on: conn)
            }
        }
        conn.start(queue: queue)
        connection = conn
        startPing()
    }

    func disconnect() {
        pingTimer?.invalidate()
        pingTimer = nil
        connection?.cancel()
        connection = nil
        isConnected = false
    }

    /// 명령 한 줄을 보낸다. 예: "M 3 -2", "D L", "U L", "S 120"
    func send(_ command: String) {
        guard let connection, let data = command.data(using: .utf8) else { return }
        connection.send(content: data, completion: .contentProcessed { _ in })
    }

    // MARK: - 연결 확인 (P -> PONG)

    private func receive(on conn: NWConnection) {
        conn.receiveMessage { [weak self] data, _, _, error in
            guard let self else { return }
            if let data, String(data: data, encoding: .utf8) == "PONG" {
                DispatchQueue.main.async {
                    self.lastPong = Date()
                    self.isConnected = true
                }
            }
            if error == nil, conn.state == .ready {
                self.receive(on: conn)
            }
        }
    }

    private func startPing() {
        send("P")
        pingTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.send("P")
            if Date().timeIntervalSince(self.lastPong) > 3 {
                self.isConnected = false
            }
        }
    }
}
