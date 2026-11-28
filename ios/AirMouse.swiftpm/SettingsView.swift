import SwiftUI

/// 우상단 설정 버튼으로 여는 바텀시트
struct SettingsView: View {
    @ObservedObject var link: MouseLink
    @Binding var pointerOn: Bool

    @AppStorage("sensitivity") private var sensitivity = 900.0
    @AppStorage("trackpadSpeed") private var trackpadSpeed = 2.0
    @AppStorage("scrollSpeed") private var scrollSpeed = 4.0
    @AppStorage("naturalScroll") private var naturalScroll = true
    @AppStorage("tapToDrag") private var tapToDrag = true

    @State private var manualHost = ""
    @State private var manualPort = 50505
    @State private var invalidHost = false
    @FocusState private var editing: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                connectionSection
                manualSection

                Section("트랙패드") {
                    SliderRow(title: "포인터 속도", value: $trackpadSpeed, range: 0.5...5, step: 0.1)
                    SliderRow(title: "스크롤 속도", value: $scrollSpeed, range: 1...12, step: 0.5)
                    Toggle("자연스러운 스크롤", isOn: $naturalScroll)
                    Toggle("두 번 탭하고 끌어서 드래그", isOn: $tapToDrag)
                }

                Section {
                    Toggle("폰 움직임으로 포인터 이동", isOn: $pointerOn)
                    SliderRow(title: "감도", value: $sensitivity, range: 200...2500, step: 50)
                } header: {
                    Text("자이로 포인터")
                } footer: {
                    Text("상단의 자이로 버튼으로도 바로 켜고 끌 수 있어요.")
                }
            }
            .navigationTitle("설정")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("완료") { dismiss() }
                }
            }
            .onAppear {
                manualHost = link.current?.host ?? ""
                manualPort = Int(link.port)
            }
        }
    }

    private var connectionSection: some View {
        Section {
            if link.servers.isEmpty && !link.isConnected {
                HStack {
                    ProgressView()
                    Text("같은 Wi-Fi에서 PC를 찾는 중…").foregroundStyle(.secondary)
                }
            }
            ForEach(link.servers) { server in
                Button { link.connect(to: server) } label: {
                    HStack {
                        VStack(alignment: .leading) {
                            Text(server.name).foregroundStyle(.primary)
                            Text(server.host).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if link.current?.host == server.host {
                            Image(systemName: link.isConnected ? "checkmark.circle.fill" : "ellipsis.circle")
                                .foregroundStyle(link.isConnected ? .green : .secondary)
                        }
                    }
                }
            }
            Button { link.rescan() } label: {
                HStack {
                    Label("PC 다시 찾기", systemImage: "arrow.clockwise")
                    if link.isScanning {
                        Spacer()
                        ProgressView()
                    }
                }
            }
        } header: {
            Text("연결")
        } footer: {
            Text("PC에서 서버가 켜져 있고 같은 Wi-Fi라면 자동으로 연결돼요.")
        }
    }

    private var manualSection: some View {
        Section {
            HStack {
                TextField("PC 주소 (예: 192.168.0.10)", text: $manualHost)
                    .keyboardType(.decimalPad)
                    .focused($editing)
                TextField("포트", value: $manualPort, format: .number.grouping(.never))
                    .keyboardType(.numberPad)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 70)
                    .focused($editing)
                Button("연결") {
                    editing = false
                    invalidHost = !link.connect(host: manualHost, port: manualPort)
                }
                .buttonStyle(.borderless)
            }
            if invalidHost {
                Text("주소 형식이 올바르지 않아요.").font(.caption).foregroundStyle(.red)
            }
        } header: {
            Text("직접 입력")
        } footer: {
            Text("자동으로 찾지 못할 때만 PC 서버 창에 표시된 주소를 입력하세요.")
        }
    }
}

private struct SliderRow: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                Text(value, format: .number.precision(.fractionLength(step < 1 ? 1 : 0)))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            Slider(value: $value, in: range, step: step)
        }
    }
}
