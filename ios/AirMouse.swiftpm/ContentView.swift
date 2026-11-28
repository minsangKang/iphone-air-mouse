import SwiftUI
import UIKit

struct ContentView: View {
    @AppStorage("host") private var host = ""
    @AppStorage("port") private var port = 50505
    @AppStorage("sensitivity") private var sensitivity = 900.0

    @StateObject private var client = UDPClient()
    @State private var motion = MotionPointer()
    @State private var pointerOn = false
    @FocusState private var editingHost: Bool

    var body: some View {
        VStack(spacing: 16) {
            connectionSection
            sensitivitySection

            Toggle(isOn: $pointerOn) {
                Label("포인터 움직이기", systemImage: "cursorarrow.motionlines")
                    .font(.headline)
            }
            .disabled(!motion.isAvailable)

            ScrollPad { amount in client.send("S \(amount)") }
                .frame(maxHeight: .infinity)

            HStack(spacing: 12) {
                MouseButton(title: "좌클릭") { down in client.send(down ? "D L" : "U L") }
                MouseButton(title: "우클릭") { down in client.send(down ? "D R" : "U R") }
            }
            .frame(height: 180)
        }
        .padding()
        .onAppear(perform: setUp)
        .onChange(of: pointerOn) { on in
            on ? motion.start() : motion.stop()
            UIApplication.shared.isIdleTimerDisabled = on   // 사용 중 화면 꺼짐 방지
        }
        .onChange(of: sensitivity) { value in motion.sensitivity = value }
    }

    // MARK: - 화면 구성

    private var connectionSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                TextField("PC 주소 (예: 192.168.0.10)", text: $host)
                    .keyboardType(.decimalPad)
                    .textFieldStyle(.roundedBorder)
                    .focused($editingHost)
                TextField("포트", value: $port, format: .number.grouping(.never))
                    .keyboardType(.numberPad)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 80)
                    .focused($editingHost)
                Button("연결") {
                    editingHost = false
                    client.connect(host: host, port: port)
                }
                .buttonStyle(.borderedProminent)
            }
            Label(client.isConnected ? "PC와 연결됨" : "연결 안 됨 (PC에서 서버를 켜 주세요)",
                  systemImage: client.isConnected ? "checkmark.circle.fill" : "xmark.circle")
                .font(.subheadline)
                .foregroundStyle(client.isConnected ? .green : .secondary)
        }
    }

    private var sensitivitySection: some View {
        VStack(alignment: .leading) {
            Text("감도 \(Int(sensitivity))").font(.subheadline)
            Slider(value: $sensitivity, in: 200...2500, step: 50)
        }
    }

    private func setUp() {
        motion.sensitivity = sensitivity
        let sender = client
        motion.onMove = { dx, dy in sender.send("M \(dx) \(dy)") }
        if !host.isEmpty {
            client.connect(host: host, port: port)
        }
    }
}

/// 누르고 있는 동안 버튼이 눌린 상태 → 드래그도 가능
struct MouseButton: View {
    let title: String
    let onChange: (_ isDown: Bool) -> Void
    @State private var pressed = false

    var body: some View {
        RoundedRectangle(cornerRadius: 24)
            .fill(pressed ? Color.accentColor.opacity(0.7) : Color.gray.opacity(0.2))
            .overlay(Text(title).font(.title2.bold()))
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        guard !pressed else { return }
                        pressed = true
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        onChange(true)
                    }
                    .onEnded { _ in
                        pressed = false
                        onChange(false)
                    }
            )
    }
}

/// 위아래로 문지르면 스크롤 (터치스크린처럼 손가락 방향대로 화면이 움직임)
struct ScrollPad: View {
    let onScroll: (Int) -> Void
    @State private var lastY: CGFloat?

    var body: some View {
        RoundedRectangle(cornerRadius: 24)
            .strokeBorder(Color.gray.opacity(0.4), style: StrokeStyle(lineWidth: 2, dash: [8]))
            .overlay(
                Label("위아래로 밀어서 스크롤", systemImage: "arrow.up.and.down")
                    .foregroundStyle(.secondary)
            )
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let y = value.translation.height
                        let delta = y - (lastY ?? y)
                        lastY = y
                        let amount = Int(delta * 4)
                        if amount != 0 { onScroll(amount) }
                    }
                    .onEnded { _ in lastY = nil }
            )
    }
}
