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
    @StateObject private var macSession = RemoteSession()   // 맥 탭 (SSH 제어)
    @State private var showMacSheet = false                 // 아이패드 나란히 보기에서 맥 제어 열기
    @State private var motion = MotionPointer()
    @State private var mapper = TrackpadMapper()
    @State private var pointerOn = false
    @State private var showSettings = false
    @State private var showKeyboard = false
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var sizeClass

    /// 상단 왼쪽 이름 표시 폭 (아이패드처럼 넓은 화면에서는 넉넉하게)
    private var labelWidth: CGFloat { sizeClass == .regular ? 320 : 140 }

    // 게임박스
    @State private var gameEditing = false
    @State private var gamePage = 0
    @State private var editorTarget: EditorTarget?
    @State private var presetPrompt: PresetPrompt?
    @State private var presetName = ""
    @State private var confirmDeletePreset = false
    @State private var showPresetImporter = false
    @State private var pendingImport: GamePreset?     // 받은 파일에서 읽은, 추가 전 프리셋
    @State private var presetFileError: String?

    struct EditorTarget: Identifiable {
        var button: GameButton
        var isNew: Bool
        var id: UUID { button.id }
    }

    enum PresetPrompt { case new, rename }

    // 아이패드 가로: 왼쪽 트랙패드 | 오른쪽 게임박스
    @AppStorage("splitRatio") private var splitRatio = 0.45   // 트랙패드가 차지하는 비율
    @AppStorage("splitWithTrackpad") private var splitWithTrackpad = true   // 설정에서 끌 수 있음
    @AppStorage("trackpadOnRight") private var trackpadOnRight = false      // 트랙패드를 오른쪽에 둘지
    @State private var dragRatio: Double?                       // 구분선을 끄는 동안의 비율
    @State private var screenSize = CGSize.zero                 // 키보드와 상관없는 전체 크기

    /// 넓은 화면(아이패드)을 가로로 들었을 때만 두 화면을 나란히 보여 준다
    private var isSplit: Bool {
        splitWithTrackpad && sizeClass == .regular && screenSize.width > screenSize.height
    }

    private static let handleWidth: CGFloat = 24

    /// 맥 제어 화면이 보이고 있는지. 보일 때만 SSH로 연결해 상태를 읽는다.
    private var macVisible: Bool {
        scenePhase == .active && (isSplit ? showMacSheet : tab == 2)
    }

    var body: some View {
        Group {
            if isSplit { splitScreen } else { tabScreen }
        }
        .background(
            // 키보드가 올라와도 줄어들지 않는 크기로 가로/세로를 판단한다
            GeometryReader { geo in
                Color.clear
                    .onAppear { screenSize = geo.size }
                    .onChange(of: geo.size) { size in screenSize = size }
            }
            .ignoresSafeArea(.keyboard)
        )
        .sheet(isPresented: $showSettings) {
            SettingsView(link: link, store: store, pointerOn: $pointerOn, gameTab: isSplit || tab == 1, inSplit: isSplit,
                         macTab: !isSplit && tab == 2)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
                .environmentObject(macSession)
        }
        .sheet(isPresented: $showMacSheet) {
            NavigationStack {
                MacTabView()
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .navigationBarLeading) { MacStatusLabel() }
                        ToolbarItem(placement: .navigationBarTrailing) { MacPowerButton() }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("닫기") { showMacSheet = false }
                        }
                    }
            }
            .environmentObject(macSession)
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
        .fileImporter(isPresented: $showPresetImporter, allowedContentTypes: [.airMousePreset, .json]) { result in
            switch result {
            case .success(let url): openPresetFile(url)
            case .failure(let error): presetFileError = error.localizedDescription
            }
        }
        // 에어드롭이나 파일 앱에서 프리셋 파일을 열면 여기로 들어온다
        .onOpenURL(perform: openPresetFile)
        .alert("프리셋 가져오기",
               isPresented: Binding(get: { pendingImport != nil }, set: { if !$0 { pendingImport = nil } }),
               presenting: pendingImport) { preset in
            Button("취소", role: .cancel) {}
            Button("추가") {
                store.importPreset(preset)
                gameEditing = false
                if !isSplit { tab = 1 }
            }
        } message: { preset in
            Text("'\(preset.name)' 프리셋(버튼 \(preset.buttons.count)개)을 추가할까요? 지금 있는 프리셋은 그대로 남아요.")
        }
        .alert("프리셋을 열 수 없어요",
               isPresented: Binding(get: { presetFileError != nil }, set: { if !$0 { presetFileError = nil } }),
               presenting: presetFileError) { _ in
            Button("확인", role: .cancel) {}
        } message: { message in
            Text(message)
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
            guard !isSplit else { return }
            showKeyboard = false
            if newTab != 0 { pointerOn = false }   // 트랙패드 밖에서는 폰을 움직여도 포인터가 움직이지 않게
            if newTab != 1 { gameEditing = false }
        }
        .onChange(of: macVisible) { visible in macSession.setActive(visible) }
        .onChange(of: splitWithTrackpad) { on in
            if !on { tab = 1 }   // 트랙패드 없이 쓰기로 하면 게임박스 화면으로
        }
        .onChange(of: pointerOn) { on in on ? motion.start() : motion.stop() }
        .onChange(of: sensitivity) { value in motion.sensitivity = value }
        .onChange(of: link.isConnected) { connected in
            UIApplication.shared.isIdleTimerDisabled = connected   // 연결 중에는 화면 꺼짐 방지
        }
    }

    // MARK: - 탭 (아이폰, 아이패드 세로)

    private var tabScreen: some View {
        TabView(selection: $tab) {
            NavigationStack {
                trackpadPane
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .navigationBarLeading) { statusLabel }
                        ToolbarItem(placement: .navigationBarTrailing) { gyroButton }
                        ToolbarItem(placement: .navigationBarTrailing) { keyboardButton }
                        ToolbarItem(placement: .navigationBarTrailing) { settingsButton }
                    }
            }
            .tabItem { Label("트랙패드", systemImage: "hand.point.up.left") }
            .tag(0)

            NavigationStack {
                gameBoxPane
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .navigationBarLeading) { presetMenu }
                        ToolbarItem(placement: .navigationBarTrailing) { addButton }
                        ToolbarItem(placement: .navigationBarTrailing) { editButton }
                        ToolbarItem(placement: .navigationBarTrailing) { settingsButton }
                    }
            }
            .tabItem { Label("게임박스", systemImage: "gamecontroller") }
            .tag(1)

            NavigationStack {
                MacTabView()
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .navigationBarLeading) { MacStatusLabel() }
                        ToolbarItem(placement: .navigationBarTrailing) { MacPowerButton() }
                        ToolbarItem(placement: .navigationBarTrailing) { settingsButton }
                    }
            }
            .environmentObject(macSession)
            .tabItem { Label("맥", systemImage: "desktopcomputer") }
            .tag(2)
        }
    }

    // MARK: - 나란히 보기 (아이패드 가로)

    private var splitScreen: some View {
        NavigationStack {
            GeometryReader { geo in
                let available = max(geo.size.width - Self.handleWidth, 1)
                let ratio = dragRatio ?? splitRatio
                HStack(spacing: 0) {
                    if trackpadOnRight {
                        gameBoxPane
                            .frame(width: available * (1 - ratio))
                        splitHandle(available: available)
                        trackpadPane
                            .frame(width: available * ratio)
                    } else {
                        trackpadPane
                            .frame(width: available * ratio)
                        splitHandle(available: available)
                        gameBoxPane
                            .frame(width: available * (1 - ratio))
                    }
                }
            }
            .coordinateSpace(name: "split")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                // 각 화면의 버튼은 그 화면 위쪽에 둔다
                ToolbarItemGroup(placement: trackpadOnRight ? .navigationBarTrailing : .navigationBarLeading) {
                    statusLabel
                    gyroButton
                    keyboardButton
                    macButton
                }
                ToolbarItemGroup(placement: trackpadOnRight ? .navigationBarLeading : .navigationBarTrailing) {
                    presetMenu
                    addButton
                    editButton
                }
                ToolbarItem(placement: .navigationBarTrailing) { settingsButton }
            }
        }
    }

    /// 가운데 구분선. 점 세 개 손잡이를 누른 채 좌우로 끌면 두 화면의 비율이 바뀐다
    private func splitHandle(available: CGFloat) -> some View {
        let dragging = dragRatio != nil
        return ZStack {
            Rectangle()
                .fill(Color.secondary.opacity(0.25))
                .frame(width: 1)
                .padding(.vertical, 12)
            VStack(spacing: 5) {
                ForEach(0..<3, id: \.self) { _ in
                    Circle().frame(width: 5, height: 5)
                }
            }
            .foregroundStyle(dragging ? Color.accentColor : Color.secondary)
            .frame(width: Self.handleWidth, height: 64)
            .background(Capsule().fill(Color(.tertiarySystemFill)))
            .scaleEffect(dragging ? 1.15 : 1)
            .animation(.easeOut(duration: 0.15), value: dragging)
            .frame(width: Self.handleWidth, height: 140)   // 손가락으로 잡기 쉽게 위아래로 넉넉한 영역
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .named("split"))
                    .onChanged { value in
                        if dragRatio == nil { UIImpactFeedbackGenerator(style: .medium).impactOccurred() }
                        let x = value.location.x - Self.handleWidth / 2
                        let left = Double(x / available)   // 왼쪽 화면이 차지하는 비율
                        dragRatio = min(max(trackpadOnRight ? 1 - left : left, 0.2), 0.8)
                    }
                    .onEnded { _ in
                        if let ratio = dragRatio { splitRatio = ratio }
                        dragRatio = nil
                    }
            )
            .accessibilityLabel("트랙패드와 게임박스 크기 조절")
        }
        .frame(width: Self.handleWidth)
    }

    // MARK: - 각 화면

    private var trackpadPane: some View {
        VStack(spacing: 0) {
            trackpad
                .padding([.horizontal, .bottom], 12)
            if showKeyboard {
                KeyboardSheet(link: link) { showKeyboard = false }
                    .transition(.move(edge: .bottom))
            }
        }
        .animation(.snappy(duration: 0.25), value: showKeyboard)
    }

    private var gameBoxPane: some View {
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
    }

    // MARK: - 상단 버튼

    private var keyboardButton: some View {
        Button { showKeyboard.toggle() } label: {
            Image(systemName: "keyboard")
        }
        .accessibilityLabel(showKeyboard ? "키보드 닫기" : "키보드 열기")
    }

    /// 나란히 보기에는 탭이 없으므로 맥 제어를 시트로 연다
    private var macButton: some View {
        Button { showMacSheet = true } label: {
            Image(systemName: "desktopcomputer")
        }
        .accessibilityLabel("맥 제어 열기")
    }

    private var addButton: some View {
        Button {
            let slot = store.current.firstFreeSlot(from: gamePage)
            openNewButton(page: slot.page, row: slot.row, col: slot.col)
        } label: {
            Image(systemName: "plus")
        }
        .accessibilityLabel("버튼 추가")
    }

    private var editButton: some View {
        Button { gameEditing.toggle() } label: {
            Image(systemName: gameEditing ? "checkmark" : "square.and.pencil")
                .fontWeight(gameEditing ? .bold : .regular)
        }
        .accessibilityLabel(gameEditing ? "편집 끝내기" : "버튼 배치 편집")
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
            Divider()
            Button(action: sharePreset) {
                Label("공유 (에어드롭·파일 저장)", systemImage: "square.and.arrow.up")
            }
            Button {
                showPresetImporter = true
            } label: {
                Label("파일에서 가져오기", systemImage: "square.and.arrow.down")
            }
            Divider()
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
            .frame(maxWidth: labelWidth + 20, alignment: .leading)
        }
    }

    private func sharePreset() {
        do {
            PresetFile.share(try PresetFile.write(store.current))
        } catch {
            presetFileError = error.localizedDescription
        }
    }

    private func openPresetFile(_ url: URL) {
        do {
            pendingImport = try PresetFile.read(url)
        } catch {
            presetFileError = error.localizedDescription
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
        .overlay(alignment: .topTrailing) {
            escButton.padding(10)
        }
    }

    /// 트랙패드 오른쪽 위 Esc. PC 키보드의 Esc를 누르고 떼는 것과 같다
    private var escButton: some View {
        Button {
            haptic(.light)
            let esc = GameAction.key(0x1B, name: "Esc")
            if let down = esc.command(down: true), let up = esc.command(down: false) {
                link.send(down)
                link.send(up)
                link.send(up)   // 키가 눌린 채 남지 않게 한 번 더 (서버는 중복을 무시)
            }
        } label: {
            Text("esc")
                .font(.subheadline.weight(.semibold))
                .frame(width: 56, height: 34)
                .background(Capsule().fill(Color(.tertiarySystemFill)))
                .foregroundStyle(.primary)
        }
        .accessibilityLabel("Esc 키")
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
            .frame(maxWidth: labelWidth, alignment: .leading)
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
        macSession.setActive(macVisible)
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
