import SwiftUI

/// 게임박스 버튼 추가·편집 화면
/// 새 버튼이면 열리자마자 PC 키보드 감지를 시작한다. 감지 후 아이콘·색상·타이틀을 정하고 저장.
struct ButtonEditorView: View {
    @ObservedObject var link: MouseLink
    @ObservedObject var store: GameBoxStore
    @State var button: GameButton
    let isNew: Bool

    @Environment(\.dismiss) private var dismiss
    @State private var confirmDelete = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        Spacer()
                        GameButtonView(button: button, iconSize: 30, showTitle: true)
                            .frame(width: 120, height: 90)
                        Spacer()
                    }
                }
                .listRowBackground(Color.clear)

                actionSection
                iconSection
                colorSection

                Section {
                    TextField("버튼 이름 (예: 피트 리미터)", text: $button.title, axis: .vertical)
                        .lineLimit(1...3)
                } header: {
                    Text("타이틀")
                } footer: {
                    Text("동작을 지정하면 그 이름으로 채워져요. 설정에서 '타이틀 표시'를 끄면 아이콘만 보여요.")
                }

                if !isNew {
                    Section {
                        Button("버튼 삭제", role: .destructive) { confirmDelete = true }
                    }
                }
            }
            .navigationTitle(isNew ? "버튼 추가" : "버튼 편집")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("취소") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("저장") {
                        store.save(button)
                        dismiss()
                    }
                    .disabled(button.action.isEmpty)
                }
            }
            .confirmationDialog("이 버튼을 삭제할까요?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("삭제", role: .destructive) {
                    store.delete(button.id)
                    dismiss()
                }
            }
            .onAppear {
                if isNew && button.action.isEmpty { link.startCapture() }
            }
            .onDisappear { link.stopCapture() }
            .onChange(of: link.capture) { state in
                if case .captured(let action) = state {
                    setAction(action)
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                }
            }
        }
    }

    // MARK: - 동작

    /// 타이틀이 비어 있거나 이전 동작 이름 그대로면 새 동작 이름으로 바꾼다 (직접 고친 타이틀은 유지)
    private func setAction(_ action: GameAction) {
        if button.title.isEmpty || button.title == button.action.name {
            button.title = action.name
        }
        button.action = action
    }

    private var actionSection: some View {
        Section {
            switch link.capture {
            case .waiting:
                HStack(spacing: 12) {
                    ProgressView()
                    VStack(alignment: .leading, spacing: 2) {
                        Text("PC 키보드에서 맵핑할 키를 눌러 주세요")
                        Text("Ctrl + Shift + F5 같은 조합도 돼요").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("취소") { link.stopCapture() }
                        .buttonStyle(.borderless)
                }
            case .failed(let message):
                Label(message, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
                    .font(.subheadline)
            default:
                if !button.action.isEmpty {
                    LabeledContent("지정된 동작") {
                        Text(button.action.name).fontWeight(.semibold)
                    }
                }
            }

            if link.capture != .waiting {
                Button {
                    link.startCapture()
                } label: {
                    Label(button.action.isEmpty ? "PC 키보드로 키 감지" : "PC 키보드로 다시 감지",
                          systemImage: "keyboard")
                }
            }

            NavigationLink {
                KeyPickerView { action, icon in
                    link.stopCapture()
                    setAction(action)
                    if isNew, let icon { button.icon = icon }
                }
            } label: {
                Label("목록에서 고르기", systemImage: "list.bullet")
            }
        } header: {
            Text("동작")
        } footer: {
            Text("버튼을 누르고 있는 동안 키도 눌린 상태로 유지돼요.")
        }
    }

    // MARK: - 아이콘·색상

    private var iconSection: some View {
        Section("아이콘") {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 6), spacing: 8) {
                ForEach(GameStyle.icons, id: \.self) { icon in
                    Image(systemName: icon)
                        .font(.system(size: 20))
                        .frame(maxWidth: .infinity, minHeight: 40)
                        .background(
                            RoundedRectangle(cornerRadius: 10)
                                .fill(button.icon == icon ? GameStyle.color(button.color).opacity(0.3) : Color.clear)
                        )
                        .contentShape(Rectangle())
                        .onTapGesture { button.icon = icon }
                }
            }
            .padding(.vertical, 4)
        }
    }

    private var colorSection: some View {
        Section("색상") {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 6), spacing: 10) {
                ForEach(GameStyle.colors, id: \.name) { item in
                    Circle()
                        .fill(item.color)
                        .frame(width: 34, height: 34)
                        .overlay(
                            Circle().strokeBorder(Color.primary, lineWidth: button.color == item.name ? 3 : 0)
                        )
                        .onTapGesture { button.color = item.name }
                }
            }
            .padding(.vertical, 4)
        }
    }
}

/// PC 키보드 없이 목록에서 키(조합)나 시스템 동작을 고른다
struct KeyPickerView: View {
    var onPick: (GameAction, _ suggestedIcon: String?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var mods = 0

    var body: some View {
        List {
            Section {
                ForEach(KeyCatalog.system, id: \.0.name) { action, icon in
                    Button {
                        onPick(action, icon)
                        dismiss()
                    } label: {
                        Label(action.name, systemImage: icon)
                    }
                }
            } header: {
                Text("시스템")
            } footer: {
                Text("볼륨·미디어·밝기는 Windows에서 동작해요. 밝기는 모니터가 DDC/CI를 지원해야 해요.")
            }

            Section {
                ForEach(KeyCatalog.phone, id: \.0.name) { action, icon in
                    Button {
                        onPick(action, icon)
                        dismiss()
                    } label: {
                        Label(action.name, systemImage: icon)
                    }
                }
            } header: {
                Text("아이폰")
            } footer: {
                Text("PC가 아니라 이 아이폰에서 실행돼요. 곡 제어는 Apple Music(음악 앱)만 되고, 볼륨은 아이폰 전체 볼륨이에요.")
            }

            Section {
                HStack {
                    ForEach(KeyCatalog.modifierNames, id: \.0) { bit, name in
                        let on = mods & bit != 0
                        Text(name)
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                            .padding(.vertical, 8)
                            .frame(maxWidth: .infinity)
                            .background(RoundedRectangle(cornerRadius: 8).fill(on ? Color.accentColor : Color.secondary.opacity(0.15)))
                            .foregroundStyle(on ? .white : .primary)
                            .onTapGesture { mods ^= bit }
                    }
                }
            } header: {
                Text("함께 누를 키")
            } footer: {
                Text("먼저 켜 두고 아래에서 키를 고르면 조합 키가 돼요. Win/Cmd는 Mac에서 ⌘로 동작해요.")
            }

            ForEach(KeyCatalog.groups) { group in
                Section(group.title) {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 6) {
                        ForEach(group.keys, id: \.vk) { key in
                            Text(key.name)
                                .font(.subheadline.weight(.medium))
                                .lineLimit(1)
                                .minimumScaleFactor(0.6)
                                .frame(maxWidth: .infinity, minHeight: 38)
                                .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.15)))
                                .onTapGesture {
                                    onPick(.key(key.vk, mods: mods, name: key.name), nil)
                                    dismiss()
                                }
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
        .navigationTitle("목록에서 고르기")
        .navigationBarTitleDisplayMode(.inline)
    }
}
