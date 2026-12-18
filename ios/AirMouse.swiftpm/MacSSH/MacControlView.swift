import SwiftUI

struct MacControlView: View {
    @EnvironmentObject private var session: RemoteSession

    var body: some View {
        List {
            // 연결됨은 좌상단에 보이므로, 연결이 안 될 때만 이유와 다시 연결 버튼을 보여 준다
            if !session.status.isConnected || session.isWaking {
                statusSection
            } else if session.state?.wakeOnNetwork == false {
                Section {
                    Label("맥의 시스템 설정 → 에너지에서 '네트워크 접근 시 깨우기'를 켜야 잠든 맥을 깨울 수 있어요.",
                          systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            if let state = session.state {
                volumeSection(state)
                displaySection(state)
                mediaSection
            }
        }
        .refreshable { session.refresh() }
    }

    // MARK: - 연결 상태

    private var statusSection: some View {
        Section {
            HStack(spacing: 10) {
                Circle().fill(session.status.color).frame(width: 10, height: 10)
                VStack(alignment: .leading, spacing: 2) {
                    Text(session.isWaking ? "맥을 깨우는 중…" : session.status.title).font(.subheadline.weight(.medium))
                    if case let .failed(message) = session.status, !session.isWaking {
                        Text(message).font(.caption).foregroundStyle(.secondary)
                        Text("잠들어 있다면 상단의 전원 버튼을 누르면 깨워요.").font(.caption).foregroundStyle(.secondary)
                    } else if session.status == .asleep {
                        Text("상단의 전원 버튼을 누르면 깨워요.").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if session.isWaking { ProgressView() }
            }
            if isFailed, !session.isWaking {
                Button("다시 연결") {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    session.reload()
                }
            }
        }
    }

    private var isFailed: Bool {
        if case .failed = session.status { return true }
        return false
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

    /// 볼륨을 1씩 바꾸는 버튼. 꾹 누르고 있으면 0.15초마다 계속 바뀐다
    private func stepButton(_ title: String, icon: String, volume: Double, by step: Int) -> some View {
        let current = Int((volume * 100).rounded())
        let atLimit = step < 0 ? current <= 0 : current >= 100
        return RepeatButton(title: title) {
            session.stepVolume(by: step)
        } label: {
            Image(systemName: icon)
                .font(.body.weight(.semibold))
                .frame(width: 30, height: 30)
                .background(Circle().fill(Color(.tertiarySystemFill)))
                .foregroundStyle(atLimit ? Color.secondary : Color.accentColor)
        }
    }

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
                    stepButton("볼륨 1 낮추기", icon: "minus", volume: volume, by: -1)
                    stepButton("볼륨 1 높이기", icon: "plus", volume: volume, by: 1)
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

/// 상단 왼쪽: SSH 연결 상태 점 + 상태 문구 (연결됨, 연결 중… 등)
struct MacStatusLabel: View {
    @EnvironmentObject private var session: RemoteSession

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(session.status.color).frame(width: 8, height: 8)
            Text(session.isWaking ? "깨우는 중…" : session.status.title)
        }
        .font(.subheadline)
        .foregroundStyle(.primary)
        .fixedSize()   // 짧은 문구라 줄이지 않고 다 보여 준다
        .accessibilityElement(children: .combine)
    }

}

extension ConnectionStatus {
    var title: String {
        switch self {
        case .notConfigured: return "설정 필요"
        case .connecting: return "연결 중…"
        case .connected: return "연결됨"
        case .failed: return "연결 안 됨"
        case .asleep: return "잠자기 중"
        }
    }

    var color: Color {
        switch self {
        case .connected: return .green
        case .connecting: return .yellow
        case .asleep: return .indigo
        case .failed, .notConfigured: return .red
        }
    }
}

/// 상단 전원 버튼
/// - 맥이 잠들어 있거나 연결이 안 될 때: 누르면 깨우고 화면까지 켠다
/// - 맥이 깨어 있을 때: 화면 켜기(모니터만 꺼진 경우), 잠자기 예약, 잠자기를 고른다
struct MacPowerButton: View {
    @EnvironmentObject private var session: RemoteSession
    @State private var showSchedule = false

    var body: some View {
        if session.status.isConnected {
            Menu {
                Button {
                    session.send(.wakeDisplay)
                } label: {
                    Label("화면 켜기", systemImage: "display")
                }
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    showSchedule = true
                } label: {
                    if let scheduled = session.state?.scheduledSleep {
                        Label("잠자기 예약 · \(scheduled.formatted(date: .omitted, time: .shortened))", systemImage: "timer")
                    } else {
                        Label("잠자기 예약", systemImage: "timer")
                    }
                }
                Button(role: .destructive) {
                    session.send(.sleepNow)
                } label: {
                    Label("잠자기", systemImage: "moon.zzz")
                }
            } label: {
                icon.foregroundStyle(Color.green)
            }
            .accessibilityLabel("맥 전원 메뉴")
            .sheet(isPresented: $showSchedule) {
                SleepScheduleSheet()
                    .environmentObject(session)
            }
        } else {
            Button {
                session.wake()
            } label: {
                if session.isWaking { ProgressView() } else { icon.foregroundStyle(Color.secondary) }
            }
            .disabled(!session.isConfigured || session.isWaking)
            .accessibilityLabel("맥 깨우기")
        }
    }

    private var icon: some View {
        Image(systemName: "power").fontWeight(.bold)
    }
}

/// 잠자기 예약 팝업: 휠을 돌려 시각을 고르거나 빠른 버튼으로 맞춘 뒤 예약한다
struct SleepScheduleSheet: View {
    @EnvironmentObject private var session: RemoteSession
    @Environment(\.dismiss) private var dismiss
    @State private var pickedTime = Date().addingTimeInterval(3600)

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                if let scheduled = session.state?.scheduledSleep {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(scheduled.formatted(date: .omitted, time: .shortened))에 잠자기 예약됨")
                                .font(.subheadline.weight(.medium))
                            Text(scheduled, style: .relative).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("예약 취소", role: .destructive) { session.send(.cancelSleep) }
                            .buttonStyle(.bordered)
                    }
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: 12).fill(Color(.secondarySystemBackground)))
                }

                DatePicker("잠잘 시각", selection: $pickedTime, displayedComponents: .hourAndMinute)
                    .datePickerStyle(.wheel)
                    .labelsHidden()

                Text(remainingText)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()

                HStack(spacing: 8) {
                    ForEach([15, 30, 60, 120], id: \.self) { minutes in
                        Button(minutes < 60 ? "\(minutes)분 뒤" : "\(minutes / 60)시간 뒤") {
                            UISelectionFeedbackGenerator().selectionChanged()
                            pickedTime = Date().addingTimeInterval(Double(minutes) * 60 + 30)
                        }
                        .buttonStyle(.bordered)
                        .frame(maxWidth: .infinity)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding()
            .navigationTitle("잠자기 예약")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("닫기") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("예약") {
                        session.send(.scheduleSleep(at: target))
                        dismiss()
                    }
                }
            }
            .onAppear {
                if let scheduled = session.state?.scheduledSleep { pickedTime = scheduled }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    /// 고른 시각이 이미 지났으면 다음 날 같은 시각
    private var target: Date {
        let calendar = Calendar.current
        let parts = calendar.dateComponents([.hour, .minute], from: pickedTime)
        return calendar.nextDate(after: Date(), matching: parts, matchingPolicy: .nextTime) ?? pickedTime
    }

    private var remainingText: String {
        let minutes = max(1, Int(target.timeIntervalSinceNow / 60))
        let hours = minutes / 60, rest = minutes % 60
        let time = hours > 0 ? (rest > 0 ? "\(hours)시간 \(rest)분" : "\(hours)시간") : "\(rest)분"
        return "\(time) 뒤에 잠들어요"
    }
}

/// 누르면 한 번, 꾹 누르고 있으면 0.25초 뒤부터 0.15초마다 반복 실행하는 버튼
struct RepeatButton<Label: View>: View {
    let title: String
    let action: () -> Void
    @ViewBuilder let label: () -> Label

    @State private var pressing = false
    @State private var timer: Timer?

    var body: some View {
        label()
            .opacity(pressing ? 0.5 : 1)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        guard !pressing else { return }
                        pressing = true
                        fire()
                        // 한 번 누르기와 구분되게 0.25초 뒤부터 반복
                        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: false) { _ in
                            timer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { _ in fire() }
                        }
                    }
                    .onEnded { _ in stop() }
            )
            .onDisappear(perform: stop)
            .accessibilityElement()
            .accessibilityLabel(title)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { action() }
    }

    private func fire() {
        UISelectionFeedbackGenerator().selectionChanged()
        action()
    }

    private func stop() {
        pressing = false
        timer?.invalidate()
        timer = nil
    }
}
