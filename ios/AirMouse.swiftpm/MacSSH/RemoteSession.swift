import Foundation
import UIKit

enum ConnectionStatus: Equatable {
    case notConfigured
    case connecting
    case connected
    /// 연결이 끊겼거나 실패함 (맥이 잠들었을 때 포함)
    case failed(String)
    /// 이 앱에서 잠자기를 보냄. 접속 시도가 맥을 다시 깨우지 않게 깨우기 전까지 연결하지 않는다
    case asleep

    var isConnected: Bool { self == .connected }
}

/// 화면이 바라보는 상태. SSH 백엔드를 만들어 쓴다.
/// 맥 탭이 보일 때만 연결하고 5초마다 상태를 읽는다 (게임 중 다른 탭에서는 쉬게).
@MainActor
final class RemoteSession: ObservableObject {
    @Published private(set) var state: RemoteState?
    @Published private(set) var status: ConnectionStatus = .notConfigured
    /// 깨우기 신호를 보내고 다시 연결되기를 기다리는 중
    @Published private(set) var isWaking = false

    private var backend: SSHBackend?
    private var isActive = false
    private var wakeTask: Task<Void, Never>?

    /// 방금 바꾼 값. 5초마다 읽어 오는 상태가 명령이 실행되기 전 값이면 슬라이더가 되돌아갔다
    /// 다시 오는 일이 생겨서, 바꾼 뒤 잠시 동안은 맥에서 읽은 값보다 이 값을 우선한다.
    private var recent: [String: (value: Double, until: Date)] = [:]
    private static let holdTime: TimeInterval = 4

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
        } else if status == .asleep {
            return   // 전원 버튼으로 깨울 때까지 기다린다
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
        cancelWake()

        guard isConfigured else {
            status = .notConfigured
            return
        }
        guard isActive else {
            status = .connecting   // 탭이 보이면 그때 연결한다
            return
        }

        let backend = SSHBackend(settings: MacSSHStore.ssh)
        let host = MacSSHStore.ssh.host
        backend.onState = { [weak self] state in
            if let info = state.wakeInfo { MacSSHStore.setWakeInfo(info, for: host) }
            Task { @MainActor in
                guard let self, self.status != .asleep else { return }
                self.state = self.keepingRecentChanges(state)
            }
        }
        backend.onStatus = { [weak self] status in
            Task { @MainActor in
                guard let self, self.status != .asleep else { return }
                self.status = status
                if status.isConnected, self.isWaking {
                    self.isWaking = false
                    self.backend?.send(.wakeDisplay)   // 깨어났으면 화면도 켠다
                }
            }
        }
        self.backend = backend
        status = .connecting
        backend.start()
    }

    func refresh() {
        backend?.refresh()
    }

    func send(_ command: RemoteCommand) {
        // 버튼으로 보내는 명령은 눌렀다는 느낌을 준다 (슬라이더처럼 계속 들어오는 값은 제외)
        switch command {
        case .setBrightness, .setVolume: break
        case .sleepNow: UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        default: UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
        applyOptimistically(command)
        backend?.send(command)
        if case .sleepNow = command { markAsleep() }
    }

    /// 볼륨을 1 단위로 올리고 내린다. 꾹 누를 때 계속 불리므로 매번 지금 값(방금 바꾼 값 포함)에서 계산한다
    func stepVolume(by step: Int) {
        guard let volume = state?.volume else { return }
        let current = Int((volume * 100).rounded())
        let next = min(max(current + step, 0), 100)
        guard next != current else { return }
        send(.setVolume(Double(next) / 100))
    }

    // MARK: - 전원

    /// 잠자기를 보낸 뒤에는 연결을 멈춘다. 5초마다 접속을 시도하면 그게 맥을 다시 깨울 수 있어서다.
    private func markAsleep() {
        cancelWake()
        status = .asleep
        state = nil
        let backend = backend
        Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)   // 잠자기 명령이 맥에 닿을 시간
            backend?.stop()
        }
    }

    /// 깨우기 신호를 몇 번 보내면서 다시 연결될 때까지 기다린다 (최대 약 40초)
    func wake() {
        guard isConfigured else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        cancelWake()
        if let backend { backend.start() } else { reload() }
        isWaking = true
        status = .connecting

        let ssh = MacSSHStore.ssh
        let info = MacSSHStore.wakeInfo(for: ssh.host)
        wakeTask = Task { [weak self] in
            for _ in 0..<10 {
                MacWaker.wake(host: ssh.host, port: ssh.port, info: info)
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                guard let self, !Task.isCancelled else { return }
                if self.status.isConnected { break }
                self.backend?.refresh()
            }
            self?.isWaking = false
        }
    }

    private func cancelWake() {
        wakeTask?.cancel()
        wakeTask = nil
        isWaking = false
    }

    private func remember(_ key: String, _ value: Double) {
        recent[key] = (value, Date().addingTimeInterval(Self.holdTime))
    }

    private func recentValue(_ key: String) -> Double? {
        guard let entry = recent[key] else { return nil }
        if entry.until < Date() {
            recent[key] = nil
            return nil
        }
        return entry.value
    }

    /// 맥에서 읽은 상태에 방금 바꾼 값을 덮어쓴다
    private func keepingRecentChanges(_ state: RemoteState) -> RemoteState {
        var state = state
        if let volume = recentValue("volume") { state.volume = volume }
        if let muted = recentValue("mute") { state.muted = muted == 1 }
        for index in state.displays.indices {
            if let brightness = recentValue("brightness.\(state.displays[index].id)") {
                state.displays[index].brightness = brightness
            }
        }
        return state
    }

    /// 슬라이더가 서버 응답을 기다리지 않고 바로 반응하도록 로컬 상태를 먼저 바꾼다.
    private func applyOptimistically(_ command: RemoteCommand) {
        switch command {
        case let .setBrightness(id, value): remember("brightness.\(id)", value)
        case let .setVolume(value): remember("volume", value)
        case let .setMute(value): remember("mute", value ? 1 : 0)
        default: break
        }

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
        case .sleepNow, .wakeDisplay, .media, .toggleFullscreen, .moveWindowToNextScreen:
            return
        }
        self.state = state
    }
}
