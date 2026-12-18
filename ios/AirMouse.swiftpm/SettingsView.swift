import SwiftUI
import UIKit

/// 우상단 설정 버튼으로 여는 바텀시트
struct SettingsView: View {
    @ObservedObject var link: MouseLink
    @ObservedObject var store: GameBoxStore
    @Binding var pointerOn: Bool
    /// 게임박스 탭에서 열었으면 게임박스 설정을 맨 위에 보여 준다
    var gameTab = false
    /// 지금 트랙패드와 게임박스를 나란히 보고 있는지
    var inSplit = false
    /// 맥 탭에서 열었으면 맥 SSH 설정을 맨 위에 보여 준다
    var macTab = false

    @AppStorage("showTitles") private var showTitles = true
    @AppStorage("lockPaging") private var lockPaging = false
    @AppStorage("splitWithTrackpad") private var splitWithTrackpad = true
    @AppStorage("trackpadOnRight") private var trackpadOnRight = false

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
                if macTab { macSection }
                if gameTab { gameBoxSection }
                connectionSection
                manualSection
                if !gameTab { gameBoxSection }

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

                if !macTab { macSection }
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

    private var macSection: some View {
        Section {
            NavigationLink {
                MacSSHSettingsView()
            } label: {
                LabeledContent("맥 SSH 접속") {
                    Text(MacSSHStore.ssh.isComplete ? MacSSHStore.ssh.host : "설정 안 됨")
                }
            }
        } header: {
            Text("맥 제어")
        } footer: {
            Text("맥 탭에서 원격 로그인(SSH)으로 맥의 밝기·볼륨·영상·잠자기를 제어해요.")
        }
    }

    /// 가로 화면 나란히 보기 설정을 보여 줄지 (아이패드, 또는 지금 나란히 보고 있는 큰 아이폰)
    private var showSplitOptions: Bool {
        UIDevice.current.userInterfaceIdiom == .pad || inSplit
    }

    private var gameBoxSection: some View {
        Section {
            if showSplitOptions {
                Toggle("가로 화면에서 트랙패드 함께 쓰기", isOn: $splitWithTrackpad)
                if splitWithTrackpad {
                    Picker("트랙패드 위치", selection: $trackpadOnRight) {
                        Text("왼쪽").tag(false)
                        Text("오른쪽").tag(true)
                    }
                }
            }
            Toggle("타이틀 표시", isOn: $showTitles)
            Toggle("페이지 넘김 잠금", isOn: $lockPaging)
            // 아이패드처럼 큰 화면에서도 쓰도록 상한은 두지 않는다 (최소 1개)
            Stepper("행 \(store.current.rows)개", value: layoutBinding(\.rows), in: 1...Int.max)
            Stepper("열 \(store.current.columns)개", value: layoutBinding(\.columns), in: 1...Int.max)
            SliderRow(title: "간격", value: layoutBinding(\.spacing), range: 0...30, step: 1)
            SliderRow(title: "아이콘 크기", value: layoutBinding(\.iconSize), range: 14...60, step: 1)
        } header: {
            Text("게임박스 · \(store.current.name)")
        } footer: {
            Text(showSplitOptions
                 ? "가로 화면에서 트랙패드를 끄면 게임박스만 크게 보여요. 행·열·간격·아이콘 크기는 프리셋마다 따로 저장돼요. 페이지 넘김을 잠그면 버튼을 누른 채 손가락이 밀려도 페이지가 넘어가지 않아요."
                 : "행·열·간격·아이콘 크기는 프리셋마다 따로 저장돼요. 페이지 넘김을 잠그면 버튼을 누른 채 손가락이 밀려도 페이지가 넘어가지 않아요.")
        }
    }

    /// 현재 프리셋의 배치 값을 바꾸는 바인딩 (행·열을 줄이면 밖으로 나간 버튼은 빈칸으로 옮김)
    private func layoutBinding<Value>(_ keyPath: WritableKeyPath<GamePreset, Value>) -> Binding<Value> {
        Binding(
            get: { store.current[keyPath: keyPath] },
            set: { value in store.updateLayout { $0[keyPath: keyPath] = value } }
        )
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
