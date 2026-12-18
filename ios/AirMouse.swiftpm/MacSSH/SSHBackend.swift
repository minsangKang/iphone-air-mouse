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

    /// 탭을 빠르게 오가도 start·stop이 들어온 순서대로 실행되게 이어 붙인다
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
        serial { await $0.pollNow() }
    }

    func send(_ command: RemoteCommand) {
        serial { await $0.enqueue(command) }
    }
}

/// SSH 연결과 명령 큐를 직렬로 처리하는 actor.
/// 슬라이더처럼 같은 대상에 연속으로 들어온 명령은 마지막 값만 실행한다.
private actor Worker {
    private let settings: SSHSettings
    private var client: SSHClient?
    private var isRunning = false
    private var isBusy = false
    private var pollTask: Task<Void, Never>?

    /// 실행 대기 중인 명령 (키별 마지막 값만 유지, 들어온 순서대로 실행)
    private var pending: [(key: String, script: String)] = []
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
                await self?.pollIfIdle()
                try? await Task.sleep(nanoseconds: 5_000_000_000)
            }
        }
    }

    func stop() async {
        isRunning = false
        pollTask?.cancel()
        pollTask = nil
        pending.removeAll()
        if let client { try? await client.close() }
        client = nil
    }

    func pollNow() async {
        await pollIfIdle()
    }

    func enqueue(_ command: RemoteCommand) async {
        guard let (key, script) = script(for: command) else { return }
        pending.removeAll { $0.key == key }
        pending.append((key, script))
        await drain()
    }

    // MARK: - 실행

    private func drain() async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }

        var didRun = false
        while isRunning, !pending.isEmpty {
            let next = pending.removeFirst()
            _ = await run(next.script)
            didRun = true
        }
        if didRun { await readState() }
    }

    private func pollIfIdle() async {
        guard isRunning, !isBusy else { return }
        isBusy = true
        await readState()
        isBusy = false
        // 폴링 중에 들어온 명령 처리
        if !pending.isEmpty { await drain() }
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

    private func connectedClient() async throws -> SSHClient {
        if let client, client.isConnected { return client }
        let client = try await SSHClient.connect(
            host: settings.host,
            port: settings.port,
            authenticationMethod: .passwordBased(username: settings.username, password: settings.password),
            hostKeyValidator: .custom(TrustOnFirstUseValidator(host: settings.host)),
            reconnect: .never,
            connectTimeout: .seconds(8)   // 잠든 맥에 오래 매달리지 않게
        )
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
