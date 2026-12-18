import Foundation

enum ConnectionStatus: Equatable {
    case notConfigured
    case connecting
    case connected
    /// 연결이 끊겼거나 실패함 (맥이 잠들었을 때 포함)
    case failed(String)

    var isConnected: Bool { self == .connected }
}

/// 화면이 바라보는 상태. SSH 백엔드를 만들어 쓴다.
/// 맥 탭이 보일 때만 연결하고 5초마다 상태를 읽는다 (게임 중 다른 탭에서는 쉬게).
@MainActor
final class RemoteSession: ObservableObject {
    @Published private(set) var state: RemoteState?
    @Published private(set) var status: ConnectionStatus = .notConfigured

    private var backend: SSHBackend?
    private var isActive = false

    init() {
        status = isConfigured ? .connecting : .notConfigured
    }

    var isConfigured: Bool { MacSSHStore.ssh.isComplete }

    /// 맥 탭이 보이기 시작하면 true, 가려지거나 앱이 백그라운드로 가면 false
    func setActive(_ active: Bool) {
        guard active != isActive else { return }
        isActive = active
        if !active {
            backend?.stop()
        } else if let backend {
            backend.start()
        } else {
            reload()
        }
    }

    /// 설정이 바뀌면 호출: 기존 연결을 끊고 다시 연결한다.
    func reload() {
        backend?.stop()
        backend = nil
        state = nil

        guard isConfigured else {
            status = .notConfigured
            return
        }
        guard isActive else {
            status = .connecting   // 탭이 보이면 그때 연결한다
            return
        }

        let backend = SSHBackend(settings: MacSSHStore.ssh)
        backend.onState = { [weak self] state in
            Task { @MainActor in self?.state = state }
        }
        backend.onStatus = { [weak self] status in
            Task { @MainActor in self?.status = status }
        }
        self.backend = backend
        status = .connecting
        backend.start()
    }

    func refresh() {
        backend?.refresh()
    }

    func send(_ command: RemoteCommand) {
        applyOptimistically(command)
        backend?.send(command)
    }

    /// 슬라이더가 서버 응답을 기다리지 않고 바로 반응하도록 로컬 상태를 먼저 바꾼다.
    private func applyOptimistically(_ command: RemoteCommand) {
        guard var state else { return }
        switch command {
        case let .setBrightness(id, value):
            if let index = state.displays.firstIndex(where: { $0.id == id }) {
                state.displays[index].brightness = value
            }
        case let .setVolume(value):
            state.volume = value
        case let .setMute(value):
            state.muted = value
        case let .scheduleSleep(date):
            state.scheduledSleep = date
        case .cancelSleep:
            state.scheduledSleep = nil
        case .sleepNow, .media, .toggleFullscreen, .moveWindowToNextScreen:
            return
        }
        self.state = state
    }
}
