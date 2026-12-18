import SwiftUI

struct MacControlView: View {
    @EnvironmentObject private var session: RemoteSession

    var body: some View {
        List {
            statusSection
            if let state = session.state {
                displaySection(state)
                volumeSection(state)
                mediaSection
                SleepSection(scheduled: state.scheduledSleep) { session.send($0) }
            }
        }
        .refreshable { session.refresh() }
    }

    // MARK: - 연결 상태

    private var statusSection: some View {
        Section {
            HStack(spacing: 10) {
                Circle().fill(statusColor).frame(width: 10, height: 10)
                VStack(alignment: .leading, spacing: 2) {
                    Text(statusTitle).font(.subheadline.weight(.medium))
                    if case let .failed(message) = session.status {
                        Text(message).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            if case .failed = session.status {
                Button("다시 연결") { session.reload() }
            }
        }
    }

    private var statusTitle: String {
        switch session.status {
        case .notConfigured: return "설정 필요"
        case .connecting: return "연결 중…"
        case .connected: return "연결됨"
        case .failed: return "연결 안 됨"
        }
    }

    private var statusColor: Color {
        switch session.status {
        case .connected: return .green
        case .connecting: return .yellow
        case .failed, .notConfigured: return .red
        }
    }

    // MARK: - 디스플레이

    private func displaySection(_ state: RemoteState) -> some View {
        Section("디스플레이 밝기") {
            if state.displays.isEmpty {
                Text("조절할 수 있는 디스플레이가 없어요").foregroundStyle(.secondary)
            }
            ForEach(state.displays) { display in
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(display.name).font(.body.weight(.medium))
                        Spacer()
                        MethodBadge(method: display.method)
                    }
                    HStack {
                        Image(systemName: "sun.min")
                        SyncedSlider(value: display.brightness) {
                            session.send(.setBrightness(displayID: display.id, value: $0))
                        }
                        Image(systemName: "sun.max.fill")
                    }
                    .foregroundStyle(.secondary)
                    .disabled(display.method == .unavailable)

                    if let hint = hint(for: display.method) {
                        Text(hint).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
            }
        }
    }

    private func hint(for method: BrightnessMethod) -> String? {
        switch method {
        case .software:
            return "모니터 백라이트는 그대로 두고 화면만 어둡게 해요."
        case .unavailable:
            return "DDC가 응답하지 않아요. 맥에 BetterDisplay와 betterdisplaycli를 설치하면 조절할 수 있어요."
        case .ddc:
            return nil
        }
    }

    // MARK: - 볼륨

    private func volumeSection(_ state: RemoteState) -> some View {
        Section {
            if let volume = state.volume {
                HStack(spacing: 12) {
                    Button {
                        session.send(.setMute(!(state.muted ?? false)))
                    } label: {
                        Image(systemName: state.muted == true ? "speaker.slash.fill" : "speaker.wave.2.fill")
                            .frame(width: 28)
                    }
                    .buttonStyle(.borderless)
                    SyncedSlider(value: volume) { session.send(.setVolume($0)) }
                    Text("\(Int((volume * 100).rounded()))")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 32, alignment: .trailing)
                }
            } else {
                Text("현재 출력 장치는 볼륨을 조절할 수 없어요").foregroundStyle(.secondary)
            }
        } header: {
            Text("볼륨")
        } footer: {
            if let device = state.outputDeviceName { Text(device) }
        }
    }

    // MARK: - 미디어·화면

    /// 아이콘만 보이는 같은 너비의 버튼 (문구는 VoiceOver용)
    private func mediaButton(_ title: String, icon: String, command: MediaCommand) -> some View {
        Button {
            session.send(.media(command))
        } label: {
            Image(systemName: icon)
                .font(.title3)
                .frame(maxWidth: .infinity, minHeight: 28)
        }
        .accessibilityLabel(title)
    }

    @ViewBuilder
    private var mediaSection: some View {
        Section {
            HStack(spacing: 12) {
                mediaButton("10초 뒤로", icon: "gobackward.10", command: .seek(-10))
                mediaButton("재생", icon: "play.fill", command: .play)
                mediaButton("일시정지", icon: "pause.fill", command: .pause)
                mediaButton("10초 앞으로", icon: "goforward.10", command: .seek(10))
            }
            .buttonStyle(.bordered)
        } header: {
            Text("미디어")
        } footer: {
            Text("맥 Chrome에서 보는 영상(넷플릭스, 유튜브 등)을 제어해요.")
        }

        Section {
            HStack(spacing: 12) {
                Button {
                    session.send(.toggleFullscreen)
                } label: {
                    Label("전체화면", systemImage: "arrow.up.left.and.arrow.down.right").frame(maxWidth: .infinity)
                }
                Button {
                    session.send(.moveWindowToNextScreen)
                } label: {
                    Label("모니터 이동", systemImage: "rectangle.2.swap").frame(maxWidth: .infinity)
                }
            }
            .buttonStyle(.bordered)
        } header: {
            Text("화면")
        } footer: {
            Text("영상이 있는 Chrome 창의 전체화면을 켜고 끄거나 다음 모니터로 옮겨요.")
        }
    }
}

/// 드래그하는 동안에는 서버에서 온 값으로 슬라이더가 튀지 않게 로컬 값을 우선한다.
struct SyncedSlider: View {
    let value: Double
    let onChange: (Double) -> Void
    @State private var editingValue: Double?

    var body: some View {
        Slider(
            value: Binding(
                get: { editingValue ?? value },
                set: { newValue in
                    editingValue = newValue
                    onChange(newValue)
                }
            ),
            in: 0...1,
            onEditingChanged: { editing in
                if !editing { editingValue = nil }
            }
        )
    }
}

struct SleepSection: View {
    let scheduled: Date?
    let send: (RemoteCommand) -> Void

    @State private var pickedTime = Calendar.current.date(byAdding: .hour, value: 1, to: Date()) ?? Date()
    @State private var confirmSleepNow = false

    var body: some View {
        Section("잠자기") {
            if let scheduled {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(scheduled.formatted(date: .omitted, time: .shortened))에 잠자기 예약됨")
                        Text(scheduled, style: .relative).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("취소", role: .destructive) { send(.cancelSleep) }
                        .buttonStyle(.borderless)
                }
            }

            HStack {
                ForEach([15, 30, 60], id: \.self) { minutes in
                    Button("\(minutes)분 뒤") {
                        send(.scheduleSleep(at: Date().addingTimeInterval(Double(minutes) * 60)))
                    }
                    .buttonStyle(.bordered)
                    .frame(maxWidth: .infinity)
                }
            }

            HStack {
                DatePicker("시각 지정", selection: $pickedTime, displayedComponents: .hourAndMinute)
                Button("예약") { send(.scheduleSleep(at: nextOccurrence(of: pickedTime))) }
                    .buttonStyle(.borderless)
            }

            Button("지금 잠자기", role: .destructive) { confirmSleepNow = true }
                .confirmationDialog("맥을 지금 잠자기 상태로 바꿀까요?", isPresented: $confirmSleepNow, titleVisibility: .visible) {
                    Button("잠자기", role: .destructive) { send(.sleepNow) }
                } message: {
                    Text("잠든 맥은 아이폰에서 깨울 수 없어요.")
                }
        }
    }

    /// 고른 시각이 이미 지났으면 다음 날 같은 시각으로 예약한다.
    private func nextOccurrence(of time: Date) -> Date {
        let calendar = Calendar.current
        let parts = calendar.dateComponents([.hour, .minute], from: time)
        return calendar.nextDate(after: Date(), matching: parts, matchingPolicy: .nextTime) ?? time
    }
}

/// 맥 탭 내용: 접속 정보가 없으면 안내, 있으면 제어 화면
struct MacTabView: View {
    @EnvironmentObject private var session: RemoteSession
    @State private var showSettings = false

    var body: some View {
        Group {
            if session.isConfigured {
                MacControlView()
            } else {
                ContentUnavailableView {
                    Label("제어할 맥을 설정해 주세요", systemImage: "desktopcomputer")
                } description: {
                    Text("맥의 원격 로그인(SSH)으로 밝기·볼륨·영상·잠자기를 제어해요.")
                } actions: {
                    Button("접속 정보 입력") { showSettings = true }
                        .buttonStyle(.borderedProminent)
                }
            }
        }
        .sheet(isPresented: $showSettings) {
            NavigationStack {
                MacSSHSettingsView(showsClose: true)
            }
            .environmentObject(session)
        }
    }
}

/// 상단 왼쪽: SSH 연결 상태 점 + 맥 이름
struct MacStatusLabel: View {
    @EnvironmentObject private var session: RemoteSession

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(session.state?.macName ?? title)
        }
        .font(.subheadline)
        .lineLimit(1)
    }

    private var title: String {
        switch session.status {
        case .notConfigured: return "설정 필요"
        case .connecting: return "연결 중…"
        case .connected: return "맥"
        case .failed: return "연결 안 됨"
        }
    }

    private var color: Color {
        switch session.status {
        case .connected: return .green
        case .connecting: return .yellow
        case .failed, .notConfigured: return .red
        }
    }
}
