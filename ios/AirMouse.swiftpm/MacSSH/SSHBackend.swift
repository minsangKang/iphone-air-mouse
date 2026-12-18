import Citadel
import Foundation
import NIOCore
import NIOSSH

/// 맥의 원격 로그인(SSH)으로 명령을 실행하고, 상태는 주기적으로 읽어온다.
final class SSHBackend {
    var onState: ((RemoteState) -> Void)?
    var onStatus: ((ConnectionStatus) -> Void)?

    private let settings: SSHSettings
    private let worker: Worker

    init(settings: SSHSettings) {
        self.settings = settings
        self.worker = Worker(settings: settings)
    }

    /// 탭을 빠르게 오가도 start·stop이 들어온 순서대로 실행되게 이어 붙인다.
    /// 명령(send)은 여기에 넣지 않는다: 앞 명령과 상태 읽기가 끝날 때까지 기다리게 되어 반영이 늦어진다.
    private var last: Task<Void, Never>?

    private func serial(_ work: @escaping (Worker) async -> Void) {
        let previous = last
        let worker = worker
        last = Task {
            await previous?.value
            await work(worker)
        }
    }

    func start() {
        let onState: (RemoteState) -> Void = { [weak self] in self?.onState?($0) }
        let onStatus: (ConnectionStatus) -> Void = { [weak self] in self?.onStatus?($0) }
        serial { await $0.start(onState: onState, onStatus: onStatus) }
    }

    func stop() {
        serial { await $0.stop() }
    }

    /// 앱이 다시 활성화됐을 때 상태를 새로 가져온다
    func refresh() {
        let worker = worker
        Task { await worker.pollNow() }
    }

    func send(_ command: RemoteCommand) {
        let worker = worker
        Task { await worker.enqueue(command) }
    }
}

/// SSH 연결과 명령 큐를 처리하는 actor.
/// - 명령은 들어온 순서대로 하나씩 실행하고, 슬라이더처럼 같은 대상에 연속으로 들어온 명령은 마지막 값만 실행한다.
/// - 5초마다 하는 상태 읽기는 같은 연결의 다른 채널에서 따로 돌아서 명령을 막지 않는다.
private actor Worker {
    private let settings: SSHSettings
    private var client: SSHClient?
    private var connecting: Task<SSHClient, Error>?
    private var isRunning = false
    private var isDraining = false
    private var isPolling = false
    private var pollTask: Task<Void, Never>?

    /// 실행 대기 중인 명령 (키별 마지막 값만 유지, 들어온 순서대로 실행)
    private var pending: [(key: String, script: String, refreshAfter: Bool)] = []
    /// 마지막으로 읽은 디스플레이 정보 (DDC 최대값·이름 확인용)
    private var displays: [String: SSHScripts.ParsedDisplay] = [:]

    private var onState: ((RemoteState) -> Void)?
    private var onStatus: ((ConnectionStatus) -> Void)?

    init(settings: SSHSettings) {
        self.settings = settings
    }

    func start(onState: @escaping (RemoteState) -> Void, onStatus: @escaping (ConnectionStatus) -> Void) {
        self.onState = onState
        self.onStatus = onStatus
        guard !isRunning else { return }
        isRunning = true
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.poll()
                try? await Task.sleep(nanoseconds: 5_000_000_000)
            }
        }
    }

    func stop() async {
        isRunning = false
        pollTask?.cancel()
        pollTask = nil
        pending.removeAll()
        connecting?.cancel()
        connecting = nil
        if let client { try? await client.close() }
        client = nil
    }

    func pollNow() async {
        await poll()
    }

    func enqueue(_ command: RemoteCommand) async {
        guard let (key, script) = script(for: command) else { return }
        pending.removeAll { $0.key == key }
        pending.append((key, script, Self.needsRefresh(command)))
        await drain()
    }

    /// 실행 뒤 바로 상태를 다시 읽을 명령. 볼륨·밝기처럼 화면에 먼저 반영한 값은 5초 주기 읽기로 충분하다
    private static func needsRefresh(_ command: RemoteCommand) -> Bool {
        switch command {
        case .scheduleSleep, .cancelSleep: return true
        default: return false
        }
    }

    // MARK: - 실행

    private func drain() async {
        guard !isDraining else { return }
        isDraining = true
        defer { isDraining = false }

        var refresh = false
        while isRunning, !pending.isEmpty {
            let next = pending.removeFirst()
            _ = await run(next.script)
            refresh = refresh || next.refreshAfter
        }
        if refresh { await poll() }
    }

    private func poll() async {
        guard isRunning, !isPolling else { return }
        isPolling = true
        defer { isPolling = false }
        await readState()
    }

    private func readState() async {
        guard let output = await run(SSHScripts.state) else { return }
        let parsed = SSHScripts.parseState(output)
        displays = Dictionary(uniqueKeysWithValues: parsed.displays.map { ($0.info.id, $0) })
        onState?(parsed.state)
    }

    @discardableResult
    private func run(_ script: String) async -> String? {
        do {
            let client = try await connectedClient()
            let buffer = try await client.executeCommand(script)
            onStatus?(.connected)
            return String(buffer: buffer)
        } catch {
            if let client { try? await client.close() }
            client = nil
            onStatus?(.failed(Self.describe(error)))
            return nil
        }
    }

    /// 명령과 상태 읽기가 동시에 연결을 찾아도 접속은 한 번만 한다
    private func connectedClient() async throws -> SSHClient {
        if let client, client.isConnected { return client }
        if let connecting { return try await connecting.value }
        let settings = settings
        let task = Task {
            try await SSHClient.connect(
                host: settings.host,
                port: settings.port,
                authenticationMethod: .passwordBased(username: settings.username, password: settings.password),
                hostKeyValidator: .custom(TrustOnFirstUseValidator(host: settings.host)),
                reconnect: .never,
                connectTimeout: .seconds(8)   // 잠든 맥에 오래 매달리지 않게
            )
        }
        connecting = task
        defer { connecting = nil }
        let client = try await task.value
        self.client = client
        return client
    }

    private func script(for command: RemoteCommand) -> (String, String)? {
        switch command {
        case let .setBrightness(id, value):
            guard let display = displays[id] else { return nil }
            switch display.info.method {
            case .ddc:
                let raw = Int((min(max(value, 0), 1) * Double(display.maxValue)).rounded())
                return ("brightness.\(id)", SSHScripts.setDDCBrightness(uuid: id, raw: raw))
            case .software:
                return ("brightness.\(id)", SSHScripts.setSoftwareBrightness(uuid: id, value: value))
            case .unavailable:
                return nil
            }
        case let .setVolume(value):
            return ("volume", SSHScripts.setVolume(value))
        case let .setMute(value):
            return ("mute", SSHScripts.setMute(value))
        case .sleepNow:
            return ("sleepNow", SSHScripts.sleepNow)
        case .wakeDisplay:
            return ("wakeDisplay", SSHScripts.wakeDisplay)
        case let .scheduleSleep(date):
            return ("schedule", SSHScripts.scheduleSleep(at: date))
        case .cancelSleep:
            return ("schedule", SSHScripts.cancelSleep)
        case let .media(command):
            // 앞뒤 이동은 누른 만큼 누적되도록 하나씩 실행한다
            if case .seek = command { return ("seek.\(UUID().uuidString)", SSHScripts.media(command)) }
            return ("media", SSHScripts.media(command))
        case .toggleFullscreen:
            return ("window.fullscreen", SSHScripts.chromeWindow(.toggleFullscreen))
        case .moveWindowToNextScreen:
            return ("window.move", SSHScripts.chromeWindow(.moveToNextScreen))
        }
    }

    private static func describe(_ error: Error) -> String {
        if error is HostKeyMismatch {
            return "맥의 SSH 호스트 키가 바뀌었어요. 설정에서 저장된 키를 지운 뒤 다시 연결해 주세요."
        }
        let text = String(describing: error)
        if text.localizedCaseInsensitiveContains("auth") {
            return "SSH 로그인에 실패했어요. 사용자 이름과 비밀번호를 확인해 주세요."
        }
        return "SSH로 연결할 수 없어요. 맥이 잠자기 상태이거나 원격 로그인이 꺼져 있을 수 있어요. (\(text))"
    }
}

struct HostKeyMismatch: Error {}

/// 처음 연결할 때 받은 호스트 키를 저장하고, 이후 키가 바뀌면 연결을 거부한다.
final class TrustOnFirstUseValidator: NIOSSHClientServerAuthenticationDelegate {
    private let host: String

    init(host: String) {
        self.host = host
    }

    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
        let presented = String(openSSHPublicKey: hostKey)
        if let trusted = MacSSHStore.trustedHostKey(for: host) {
            if trusted == presented {
                validationCompletePromise.succeed(())
            } else {
                validationCompletePromise.fail(HostKeyMismatch())
            }
        } else {
            MacSSHStore.setTrustedHostKey(presented, for: host)
            validationCompletePromise.succeed(())
        }
    }
}
