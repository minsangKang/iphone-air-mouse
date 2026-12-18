import SwiftUI

/// 게임박스 버튼 하나가 PC에서 하는 일
struct GameAction: Codable, Hashable {
    enum Kind: String, Codable {
        case key          // 키(조합) 누르기. 버튼을 누르는 동안 키도 눌려 있다
        case brightness   // 화면 밝기 조절 (amount %)
        case phone        // PC가 아니라 아이폰에서 실행 (음악 제어·볼륨)
    }

    var kind: Kind = .key
    var vk = 0          // Windows 가상 키 코드 (Mac은 서버가 바꿔서 씀)
    var scan = 0        // 스캔 코드 (0이면 서버가 계산)
    var ext = false     // 확장 키 여부
    var mods = 0        // 1 Ctrl, 2 Shift, 4 Alt, 8 Win/Cmd
    var amount = 0
    var name = ""       // 화면에 보여 줄 이름. 예: "Ctrl + F5"
    var phone: PhoneControl? = nil   // kind가 .phone일 때 할 일

    /// PC로 보내지 않고 아이폰에서 바로 실행하는 동작
    var phoneControl: PhoneControl? { kind == .phone ? phone : nil }

    var isEmpty: Bool { name.isEmpty }

    /// 버튼을 누를 때(down)와 뗄 때 서버로 보낼 명령
    func command(down: Bool) -> String? {
        switch kind {
        case .key:
            return "G \(down ? "D" : "U") \(vk) \(scan) \(ext ? 1 : 0) \(mods)"
        case .brightness:
            return down ? "A brightness \(amount)" : nil
        case .phone:
            return nil
        }
    }

    static func phone(_ control: PhoneControl) -> GameAction {
        GameAction(kind: .phone, name: control.name, phone: control)
    }

    static func key(_ vk: Int, mods: Int = 0, name: String) -> GameAction {
        GameAction(kind: .key, vk: vk, mods: mods, name: KeyCatalog.fullName(name, mods: mods))
    }
}

struct GameButton: Codable, Identifiable, Hashable {
    var id = UUID()
    var action = GameAction()
    var icon = "gamecontroller.fill"
    var color = "blue"
    /// 버튼 이름. 동작을 지정하면 그 이름으로 채워지고, 자유롭게 고칠 수 있다
    var title = ""
    var page = 0
    var row = 0
    var col = 0

    init(page: Int = 0, row: Int = 0, col: Int = 0) {
        self.page = page
        self.row = row
        self.col = col
    }

    private enum CodingKeys: String, CodingKey {
        case id, action, icon, color, title, hint, page, row, col
    }

    /// 예전 버전에서 저장한 버튼은 "hint"를 타이틀로, 힌트가 없으면 동작 이름을 타이틀로 쓴다
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        action = try c.decodeIfPresent(GameAction.self, forKey: .action) ?? GameAction()
        icon = try c.decodeIfPresent(String.self, forKey: .icon) ?? "gamecontroller.fill"
        color = try c.decodeIfPresent(String.self, forKey: .color) ?? "blue"
        page = try c.decodeIfPresent(Int.self, forKey: .page) ?? 0
        row = try c.decodeIfPresent(Int.self, forKey: .row) ?? 0
        col = try c.decodeIfPresent(Int.self, forKey: .col) ?? 0
        if let saved = try c.decodeIfPresent(String.self, forKey: .title) {
            title = saved
        } else {
            let hint = try c.decodeIfPresent(String.self, forKey: .hint) ?? ""
            title = hint.isEmpty ? action.name : hint
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(action, forKey: .action)
        try c.encode(icon, forKey: .icon)
        try c.encode(color, forKey: .color)
        try c.encode(title, forKey: .title)
        try c.encode(page, forKey: .page)
        try c.encode(row, forKey: .row)
        try c.encode(col, forKey: .col)
    }
}

/// 용도별 버튼 묶음 (예: 레이싱, 회사 맥). 배치와 격자 설정도 프리셋마다 따로 가진다.
struct GamePreset: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var rows = 3
    var columns = 4
    var spacing: Double = 10
    var iconSize: Double = 28
    var buttons: [GameButton] = []

    /// 버튼이 있는 마지막 페이지까지의 페이지 수 (최소 1)
    var pageCount: Int { (buttons.map(\.page).max() ?? 0) + 1 }

    func button(page: Int, row: Int, col: Int) -> GameButton? {
        buttons.first { $0.page == page && $0.row == row && $0.col == col }
    }

    /// page부터 차례로 찾은 첫 빈칸
    func firstFreeSlot(from page: Int = 0, excluding: UUID? = nil) -> (page: Int, row: Int, col: Int) {
        var p = max(0, page)
        while true {
            for r in 0..<rows {
                for c in 0..<columns {
                    let occupant = button(page: p, row: r, col: c)
                    if occupant == nil || occupant?.id == excluding { return (p, r, c) }
                }
            }
            p += 1
        }
    }

    /// 행·열 수를 줄였을 때 격자 밖으로 나간 버튼을 빈칸으로 옮긴다
    mutating func normalize() {
        for index in buttons.indices where buttons[index].row >= rows || buttons[index].col >= columns {
            let slot = firstFreeSlot(from: buttons[index].page, excluding: buttons[index].id)
            buttons[index].page = slot.page
            buttons[index].row = slot.row
            buttons[index].col = slot.col
        }
    }
}

final class GameBoxStore: ObservableObject {
    @Published var presets: [GamePreset] { didSet { save() } }
    @Published var currentID: UUID { didSet { save() } }

    private let presetsKey = "gamePresets"
    private let currentKey = "gameCurrentPreset"

    init() {
        let defaults = UserDefaults.standard
        var loaded: [GamePreset] = []
        if let data = defaults.data(forKey: presetsKey),
           let decoded = try? JSONDecoder().decode([GamePreset].self, from: data) {
            loaded = decoded
        }
        if loaded.isEmpty { loaded = [GamePreset(name: "기본")] }
        presets = loaded
        let saved = defaults.string(forKey: currentKey).flatMap(UUID.init(uuidString:))
        currentID = loaded.contains { $0.id == saved } ? saved! : loaded[0].id
    }

    private func save() {
        if let data = try? JSONEncoder().encode(presets) {
            UserDefaults.standard.set(data, forKey: presetsKey)
        }
        UserDefaults.standard.set(currentID.uuidString, forKey: currentKey)
    }

    var current: GamePreset {
        get { presets.first { $0.id == currentID } ?? presets[0] }
        set {
            if let index = presets.firstIndex(where: { $0.id == newValue.id }) {
                presets[index] = newValue
            }
        }
    }

    // MARK: 프리셋

    func addPreset(named name: String) {
        let preset = GamePreset(name: name)
        presets.append(preset)
        currentID = preset.id
    }

    func duplicateCurrent() {
        var copy = current
        copy.id = UUID()
        copy.name += " 복사본"
        copy.buttons = copy.buttons.map { var b = $0; b.id = UUID(); return b }
        presets.append(copy)
        currentID = copy.id
    }

    /// 다른 기기에서 받은 프리셋을 새 프리셋으로 추가한다. 이름이 겹치면 뒤에 숫자를 붙인다.
    func importPreset(_ preset: GamePreset) {
        var copy = preset
        copy.id = UUID()
        copy.buttons = copy.buttons.map { var b = $0; b.id = UUID(); return b }
        copy.rows = max(copy.rows, 1)
        copy.columns = max(copy.columns, 1)
        copy.normalize()

        let base = copy.name.trimmingCharacters(in: .whitespaces).isEmpty ? "가져온 프리셋" : copy.name
        var name = base
        var number = 2
        while presets.contains(where: { $0.name == name }) {
            name = "\(base) \(number)"
            number += 1
        }
        copy.name = name

        presets.append(copy)
        currentID = copy.id
    }

    func renameCurrent(to name: String) {
        current.name = name
    }

    func deleteCurrent() {
        guard presets.count > 1, let index = presets.firstIndex(where: { $0.id == currentID }) else { return }
        presets.remove(at: index)
        currentID = presets[max(0, index - 1)].id
    }

    // MARK: 버튼

    func save(_ button: GameButton) {
        var preset = current
        if let index = preset.buttons.firstIndex(where: { $0.id == button.id }) {
            preset.buttons[index] = button
        } else {
            preset.buttons.append(button)
        }
        current = preset
    }

    func delete(_ id: UUID) {
        current.buttons.removeAll { $0.id == id }
    }

    /// 버튼을 다른 칸으로 옮긴다. 그 칸에 버튼이 있으면 서로 자리를 바꾼다.
    func move(_ id: UUID, toPage page: Int, row: Int, col: Int) {
        var preset = current
        guard let index = preset.buttons.firstIndex(where: { $0.id == id }) else { return }
        let from = preset.buttons[index]
        if let other = preset.buttons.firstIndex(where: { $0.page == page && $0.row == row && $0.col == col && $0.id != id }) {
            preset.buttons[other].page = from.page
            preset.buttons[other].row = from.row
            preset.buttons[other].col = from.col
        }
        preset.buttons[index].page = page
        preset.buttons[index].row = row
        preset.buttons[index].col = col
        current = preset
    }

    func updateLayout(_ change: (inout GamePreset) -> Void) {
        var preset = current
        change(&preset)
        preset.normalize()
        current = preset
    }
}

// MARK: - 고를 수 있는 아이콘·색상·키

enum GameStyle {
    static let colors: [(name: String, color: Color)] = [
        ("blue", .blue), ("indigo", .indigo), ("purple", .purple), ("pink", .pink),
        ("red", .red), ("orange", .orange), ("yellow", .yellow), ("green", .green),
        ("mint", .mint), ("teal", .teal), ("cyan", .cyan), ("gray", .gray),
    ]

    static func color(_ name: String) -> Color {
        colors.first { $0.name == name }?.color ?? .blue
    }

    /// 밝은 배경에서는 아이콘을 어둡게
    static func foreground(_ name: String) -> Color {
        ["yellow", "mint", "cyan"].contains(name) ? .black : .white
    }

    static let icons = [
        "gamecontroller.fill", "steeringwheel", "car.fill", "flag.checkered", "fuelpump.fill", "speedometer",
        "bolt.fill", "flame.fill", "eye.fill", "camera.fill", "video.fill", "map.fill",
        "arrow.up", "arrow.down", "arrow.left", "arrow.right", "arrow.uturn.backward", "arrow.clockwise",
        "lightbulb.fill", "sun.max.fill", "sun.min.fill", "speaker.wave.3.fill", "speaker.wave.1.fill", "speaker.slash.fill",
        "play.fill", "pause.fill", "forward.fill", "backward.fill", "stop.fill", "record.circle",
        "mic.fill", "headphones", "wrench.and.screwdriver.fill", "exclamationmark.triangle.fill", "timer", "clock.fill",
        "keyboard", "command", "option", "escape", "return", "delete.left",
        "doc.on.doc.fill", "scissors", "magnifyingglass", "square.and.arrow.down.fill", "folder.fill", "terminal.fill",
        "1.circle.fill", "2.circle.fill", "3.circle.fill", "4.circle.fill", "star.fill", "heart.fill",
        "playpause.fill", "music.note", "music.note.list", "iphone", "speaker.fill", "speaker.wave.2.fill",
    ]
}

enum KeyCatalog {
    static let modifierNames = [(1, "Ctrl"), (2, "Shift"), (4, "Alt/Option"), (8, "Win/Cmd")]

    static func fullName(_ key: String, mods: Int) -> String {
        let prefix = [(1, "Ctrl"), (2, "Shift"), (4, "Alt"), (8, "Win")].filter { mods & $0.0 != 0 }.map(\.1)
        return (prefix + [key]).joined(separator: " + ")
    }

    struct Group: Identifiable {
        let title: String
        let keys: [(vk: Int, name: String)]
        var id: String { title }
    }

    static let groups: [Group] = [
        Group(title: "글자", keys: (0..<26).map { (0x41 + $0, String(UnicodeScalar(UInt8(0x41 + $0)))) }),
        Group(title: "숫자", keys: (0..<10).map { (0x30 + $0, "\($0)") }),
        Group(title: "기능 키", keys: (0..<12).map { (0x70 + $0, "F\($0 + 1)") }),
        Group(title: "이동", keys: [(0x26, "↑"), (0x28, "↓"), (0x25, "←"), (0x27, "→"),
                                   (0x24, "Home"), (0x23, "End"), (0x21, "Page Up"), (0x22, "Page Down")]),
        Group(title: "편집", keys: [(0x20, "Space"), (0x0D, "Enter"), (0x1B, "Esc"), (0x09, "Tab"),
                                   (0x08, "Backspace"), (0x2E, "Delete")]),
        Group(title: "기호", keys: [(0xBD, "-"), (0xBB, "="), (0xDB, "["), (0xDD, "]"), (0xDC, "\\"),
                                   (0xBA, ";"), (0xDE, "'"), (0xBC, ","), (0xBE, "."), (0xBF, "/"), (0xC0, "`")]),
        Group(title: "조합 키 단독", keys: [(0xA0, "Left Shift"), (0xA1, "Right Shift"), (0xA2, "Left Ctrl"),
                                         (0xA3, "Right Ctrl"), (0xA4, "Left Alt"), (0xA5, "Right Alt"), (0x5B, "Win/Cmd")]),
    ]

    /// 키가 아닌 동작 (볼륨·미디어 키는 Windows 전용, 밝기는 Windows 모니터 지원 필요)
    static let system: [(GameAction, String)] = [
        (GameAction(kind: .key, vk: 0xAF, name: "볼륨 크게"), "speaker.wave.3.fill"),
        (GameAction(kind: .key, vk: 0xAE, name: "볼륨 작게"), "speaker.wave.1.fill"),
        (GameAction(kind: .key, vk: 0xAD, name: "음소거"), "speaker.slash.fill"),
        (GameAction(kind: .brightness, amount: 10, name: "화면 밝게"), "sun.max.fill"),
        (GameAction(kind: .brightness, amount: -10, name: "화면 어둡게"), "sun.min.fill"),
        (GameAction(kind: .key, vk: 0xB3, name: "재생/일시정지"), "playpause.fill"),
        (GameAction(kind: .key, vk: 0xB0, name: "다음 곡"), "forward.fill"),
        (GameAction(kind: .key, vk: 0xB1, name: "이전 곡"), "backward.fill"),
    ]

    /// 아이폰에서 실행하는 동작
    static let phone: [(GameAction, String)] = PhoneControl.allCases.map { (GameAction.phone($0), $0.icon) }
}
