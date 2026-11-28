import SwiftUI
import UIKit

struct ContentView: View {
    @AppStorage("sensitivity") private var sensitivity = 900.0
    @AppStorage("trackpadSpeed") private var trackpadSpeed = 2.0
    @AppStorage("scrollSpeed") private var scrollSpeed = 4.0
    @AppStorage("naturalScroll") private var naturalScroll = true
    @AppStorage("tapToDrag") private var tapToDrag = true

    @StateObject private var link = MouseLink()
    @State private var motion = MotionPointer()
    @State private var mapper = TrackpadMapper()
    @State private var pointerOn = false
    @State private var showSettings = false
    @State private var showKeyboard = false
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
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
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Button(action: openSettings) {
                            Image(systemName: "gearshape")
                        }
                        .accessibilityLabel("설정")
                    }
                }
                .sheet(isPresented: $showSettings) {
                    SettingsView(link: link, pointerOn: $pointerOn)
                        .presentationDetents([.medium, .large])
                        .presentationDragIndicator(.visible)
                }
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
        .onChange(of: pointerOn) { on in on ? motion.start() : motion.stop() }
        .onChange(of: sensitivity) { value in motion.sensitivity = value }
        .onChange(of: link.isConnected) { connected in
            UIApplication.shared.isIdleTimerDisabled = connected   // 연결 중에는 화면 꺼짐 방지
        }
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
