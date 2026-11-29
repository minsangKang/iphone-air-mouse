import SwiftUI
import UIKit

struct ContentView: View {
    @AppStorage("sensitivity") private var sensitivity = 900.0
    @AppStorage("trackpadSpeed") private var trackpadSpeed = 2.0
    @AppStorage("scrollSpeed") private var scrollSpeed = 4.0
    @AppStorage("naturalScroll") private var naturalScroll = true
    @AppStorage("tapToDrag") private var tapToDrag = true
    @AppStorage("tab") private var tab = 0
    @AppStorage("showTitles") private var showTitles = true
    @AppStorage("lockPaging") private var lockPaging = false

    @StateObject private var link = MouseLink()
    @StateObject private var store = GameBoxStore()
    @State private var motion = MotionPointer()
    @State private var mapper = TrackpadMapper()
    @State private var pointerOn = false
    @State private var showSettings = false
    @State private var showKeyboard = false
    @Environment(\.scenePhase) private var scenePhase

    // 게임박스
    @State private var gameEditing = false
    @State private var gamePage = 0
    @State private var editorTarget: EditorTarget?
    @State private var presetPrompt: PresetPrompt?
    @State private var presetName = ""
    @State private var confirmDeletePreset = false

    struct EditorTarget: Identifiable {
        var button: GameButton
        var isNew: Bool
        var id: UUID { button.id }
    }

    enum PresetPrompt { case new, rename }

    var body: some View {
        TabView(selection: $tab) {
            trackpadTab
                .tabItem { Label("트랙패드", systemImage: "hand.point.up.left") }
                .tag(0)
            gameBoxTab
                .tabItem { Label("게임박스", systemImage: "gamecontroller") }
                .tag(1)
        }
        .sheet(isPresented: $showSettings) {
            SettingsView(link: link, store: store, pointerOn: $pointerOn, gameTab: tab == 1)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .onAppear(perform: setUp)
        .onChange(of: scenePhase) { phase in
            if phase == .active {
                link.start()
            } else if phase == .background {
                pointerOn = false
                link.stop()
            }
        }
        .onChange(of: tab) { newTab in
            showKeyboard = false
            if newTab == 1 { pointerOn = false }   // 게임박스에서는 폰을 움직여도 포인터가 움직이지 않게
            else { gameEditing = false }
        }
        .onChange(of: pointerOn) { on in on ? motion.start() : motion.stop() }
        .onChange(of: sensitivity) { value in motion.sensitivity = value }
        .onChange(of: link.isConnected) { connected in
            UIApplication.shared.isIdleTimerDisabled = connected   // 연결 중에는 화면 꺼짐 방지
        }
    }

    // MARK: - 트랙패드 탭

    private var trackpadTab: some View {
        NavigationStack {
            VStack(spacing: 0) {
                trackpad
                    .padding([.horizontal, .bottom], 12)
                if showKeyboard {
                    KeyboardSheet(link: link) { showKeyboard = false }
                        .transition(.move(edge: .bottom))
                }
            }
            .animation(.snappy(duration: 0.25), value: showKeyboard)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) { statusLabel }
                ToolbarItem(placement: .navigationBarTrailing) { gyroButton }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { showKeyboard.toggle() } label: {
                        Image(systemName: "keyboard")
                    }
                    .accessibilityLabel(showKeyboard ? "키보드 닫기" : "키보드 열기")
                }
                ToolbarItem(placement: .navigationBarTrailing) { settingsButton }
            }
        }
    }

    // MARK: - 게임박스 탭

    private var gameBoxTab: some View {
        NavigationStack {
            GameBoxView(
                store: store,
                link: link,
                editing: gameEditing,
                showTitles: showTitles,
                lockPaging: lockPaging,
                page: $gamePage,
                onEdit: { button in editorTarget = EditorTarget(button: button, isNew: false) },
                onAdd: { page, row, col in openNewButton(page: page, row: row, col: col) }
            )
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) { presetMenu }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        let slot = store.current.firstFreeSlot(from: gamePage)
                        openNewButton(page: slot.page, row: slot.row, col: slot.col)
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("버튼 추가")
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { gameEditing.toggle() } label: {
                        Image(systemName: gameEditing ? "checkmark" : "square.and.pencil")
                            .fontWeight(gameEditing ? .bold : .regular)
                    }
                    .accessibilityLabel(gameEditing ? "편집 끝내기" : "버튼 배치 편집")
                }
                ToolbarItem(placement: .navigationBarTrailing) { settingsButton }
            }
            .sheet(item: $editorTarget) { target in
                ButtonEditorView(link: link, store: store, button: target.button, isNew: target.isNew)
            }
            .alert(presetPrompt == .rename ? "프리셋 이름 바꾸기" : "새 프리셋",
                   isPresented: Binding(get: { presetPrompt != nil }, set: { if !$0 { presetPrompt = nil } })) {
                TextField("이름 (예: 레이싱, 회사 맥)", text: $presetName)
                Button("취소", role: .cancel) {}
                Button("저장") {
                    let name = presetName.trimmingCharacters(in: .whitespaces)
                    guard !name.isEmpty else { return }
                    if presetPrompt == .rename { store.renameCurrent(to: name) } else { store.addPreset(named: name) }
                }
            }
            .confirmationDialog("'\(store.current.name)' 프리셋을 삭제할까요?", isPresented: $confirmDeletePreset,
                                titleVisibility: .visible) {
                Button("삭제", role: .destructive) { store.deleteCurrent() }
            } message: {
                Text("이 프리셋의 버튼도 모두 지워져요.")
            }
        }
    }

    /// 좌상단: 연결 상태 점 + 현재 프리셋 이름. 누르면 프리셋 전환·관리
    private var presetMenu: some View {
        Menu {
            Picker("프리셋", selection: $store.currentID) {
                ForEach(store.presets) { preset in
                    Text(preset.name).tag(preset.id)
                }
            }
            Divider()
            Button {
                presetName = ""
                presetPrompt = .new
            } label: {
                Label("새 프리셋", systemImage: "plus")
            }
            Button {
                presetName = store.current.name
                presetPrompt = .rename
            } label: {
                Label("이름 바꾸기", systemImage: "pencil")
            }
            Button {
                store.duplicateCurrent()
            } label: {
                Label("복제", systemImage: "plus.square.on.square")
            }
            Button(role: .destructive) {
                confirmDeletePreset = true
            } label: {
                Label("삭제", systemImage: "trash")
            }
            .disabled(store.presets.count < 2)
        } label: {
            HStack(spacing: 6) {
                Circle().fill(link.isConnected ? Color.green : Color.orange).frame(width: 8, height: 8)
                Text(store.current.name).lineLimit(1)
                Image(systemName: "chevron.down").font(.caption2.weight(.bold))
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.primary)
            .frame(maxWidth: 160, alignment: .leading)
        }
    }

    private func openNewButton(page: Int, row: Int, col: Int) {
        editorTarget = EditorTarget(button: GameButton(page: page, row: row, col: col), isNew: true)
    }

    private var settingsButton: some View {
        Button(action: openSettings) {
            Image(systemName: "gearshape")
        }
        .accessibilityLabel("설정")
    }

    // MARK: - 화면 구성

    private var trackpad: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 28)
                .fill(Color(.secondarySystemBackground))
            VStack(spacing: 10) {
                Label("한 손가락으로 밀어서 포인터 이동", systemImage: "hand.point.up.left")
                Label("탭: 좌클릭 · 1초 누르기: 우클릭", systemImage: "hand.tap")
                Label("두 손가락으로 위아래: 스크롤", systemImage: "arrow.up.and.down")
                Label("두 손가락 벌리기·오므리기: 확대·축소", systemImage: "arrow.up.left.and.arrow.down.right")
            }
            .font(.footnote)
            .foregroundStyle(.tertiary)
            .allowsHitTesting(false)
            TrackpadView(tapToDrag: tapToDrag, onEvent: handle) { orientation in
                motion.orientation = orientation
            }
        }
    }

    private var statusLabel: some View {
        Button(action: openSettings) {
            HStack(spacing: 6) {
                if link.isConnected {
                    Circle().fill(.green).frame(width: 8, height: 8)
                    Text(link.current?.name ?? "")
                } else {
                    ProgressView().controlSize(.small)
                    Text("PC 찾는 중…")
                }
            }
            .font(.subheadline)
            .foregroundStyle(link.isConnected ? .primary : .secondary)
            .lineLimit(1)
            .truncationMode(.middle)
            .frame(maxWidth: 140, alignment: .leading)
        }
    }

    private var gyroButton: some View {
        Button { pointerOn.toggle() } label: {
            Image(systemName: "gyroscope")
                .foregroundStyle(pointerOn ? Color.white : Color.accentColor)
                .padding(6)
                .background(Circle().fill(pointerOn ? Color.accentColor : Color.clear))
        }
        .disabled(!motion.isAvailable)
        .accessibilityLabel(pointerOn ? "폰 움직임으로 포인터 이동 끄기" : "폰 움직임으로 포인터 이동 켜기")
    }

    // MARK: - 동작

    private func openSettings() {
        showKeyboard = false
        showSettings = true
    }

    private func setUp() {
        motion.sensitivity = sensitivity
        let sender = link
        motion.onMove = { dx, dy in sender.send("M \(dx) \(dy)") }
        link.start()
    }

    private func handle(_ event: TrackpadEvent) {
        switch event {
        case let .move(dx, dy, dt):
            if let (x, y) = mapper.pixels(dx: dx, dy: dy, dt: dt, speed: trackpadSpeed) {
                link.send("M \(x) \(y)")
            }
        case let .scroll(dy):
            if let amount = mapper.wheel(dy: dy, speed: scrollSpeed, natural: naturalScroll) {
                link.send("S \(amount)")
            }
        case let .zoom(steps):
            UISelectionFeedbackGenerator().selectionChanged()
            link.send("Z \(steps)")
        case .leftClick:
            haptic(.light)
            link.send("D L\nU L")
        case .rightClick:
            haptic(.heavy)
            link.send("D R\nU R")
        case .dragStart:
            haptic(.medium)
            link.send("D L")
        case .dragEnd:
            // 버튼이 눌린 채로 남지 않게 두 번 보낸다 (서버는 중복을 무시함)
            link.send("U L")
            link.send("U L")
        }
    }

    private func haptic(_ style: UIImpactFeedbackGenerator.FeedbackStyle) {
        UIImpactFeedbackGenerator(style: style).impactOccurred()
    }
}
