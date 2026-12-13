import SwiftUI
import UIKit

/// 한 페이지 안에서 칸의 위치를 계산한다. 그리기(SwiftUI)와 터치 판정(UIKit)이 같은 값을 쓴다.
struct GameGridLayout: Equatable {
    var size: CGSize
    var rows: Int
    var columns: Int
    var spacing: CGFloat

    static let inset: CGFloat = 12
    static let bottomInset: CGFloat = 26   // 페이지 점 자리

    var cellSize: CGSize {
        let width = (size.width - Self.inset * 2 - spacing * CGFloat(columns - 1)) / CGFloat(columns)
        let height = (size.height - Self.inset - Self.bottomInset - spacing * CGFloat(rows - 1)) / CGFloat(rows)
        return CGSize(width: max(width, 1), height: max(height, 1))
    }

    func frame(row: Int, col: Int) -> CGRect {
        let cell = cellSize
        return CGRect(x: Self.inset + CGFloat(col) * (cell.width + spacing),
                      y: Self.inset + CGFloat(row) * (cell.height + spacing),
                      width: cell.width, height: cell.height)
    }

    /// 점이 들어 있는 칸. nearest면 칸 사이 틈에 있어도 가장 가까운 칸을 돌려준다.
    func cell(at point: CGPoint, nearest: Bool = false) -> (row: Int, col: Int)? {
        let cell = cellSize
        let col = Int(((point.x - Self.inset) / (cell.width + spacing)).rounded(.down))
        let row = Int(((point.y - Self.inset) / (cell.height + spacing)).rounded(.down))
        if nearest {
            guard point.y < size.height - Self.bottomInset + spacing else { return nil }
            return (min(max(row, 0), rows - 1), min(max(col, 0), columns - 1))
        }
        guard (0..<rows).contains(row), (0..<columns).contains(col),
              frame(row: row, col: col).contains(point) else { return nil }
        return (row, col)
    }
}

struct GameBoxView: View {
    @ObservedObject var store: GameBoxStore
    let link: MouseLink
    let editing: Bool
    let showTitles: Bool
    let lockPaging: Bool
    @Binding var page: Int
    var onEdit: (GameButton) -> Void
    var onAdd: (_ page: Int, _ row: Int, _ col: Int) -> Void

    @State private var pressed: Set<UUID> = []
    @State private var swipeOffset: CGFloat = 0
    @State private var dragID: UUID?
    @State private var dragPoint = CGPoint.zero

    var body: some View {
        GeometryReader { geo in
            let preset = store.current
            let layout = GameGridLayout(size: geo.size, rows: preset.rows, columns: preset.columns,
                                        spacing: preset.spacing)
            // 편집 중에는 맨 뒤에 빈 페이지를 하나 더 둬서 새 페이지로 옮길 수 있게 한다
            let pageCount = max(preset.pageCount + (editing ? 1 : 0), page + 1)

            ZStack(alignment: .topLeading) {
                HStack(spacing: 0) {
                    ForEach(0..<pageCount, id: \.self) { p in
                        pageView(p, preset: preset, layout: layout)
                            .frame(width: geo.size.width, height: geo.size.height)
                    }
                }
                .offset(x: -CGFloat(page) * geo.size.width + swipeOffset)

                if preset.buttons.isEmpty && !editing {
                    Label("오른쪽 위 ＋ 버튼으로 첫 버튼을 추가해 보세요", systemImage: "plus.square.dashed")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(width: geo.size.width, height: geo.size.height)
                }

                if let id = dragID, let button = preset.buttons.first(where: { $0.id == id }) {
                    GameButtonView(button: button, iconSize: preset.iconSize, showTitle: showTitles)
                        .frame(width: layout.cellSize.width, height: layout.cellSize.height)
                        .scaleEffect(1.12)
                        .shadow(radius: 12)
                        .position(dragPoint)
                        .allowsHitTesting(false)
                }

                if pageCount > 1 {
                    HStack(spacing: 8) {
                        ForEach(0..<pageCount, id: \.self) { p in
                            Circle()
                                .fill(p == page ? Color.primary : Color.secondary.opacity(0.4))
                                .frame(width: 7, height: 7)
                        }
                    }
                    .frame(width: geo.size.width, height: GameGridLayout.bottomInset)
                    .offset(y: geo.size.height - GameGridLayout.bottomInset)
                    .allowsHitTesting(false)
                }

                GameTouchSurface(
                    layout: layout,
                    buttons: preset.buttons,
                    page: page,
                    pageCount: pageCount,
                    editing: editing,
                    lockPaging: lockPaging,
                    handlers: handlers(pageCount: pageCount)
                )
                .frame(width: geo.size.width, height: geo.size.height)
            }
            .clipped()
        }
        .onAppear(perform: prepareVolume)
        .onChange(of: store.currentID) { _ in
            releaseAll()
            page = 0
            prepareVolume()
        }
        .onChange(of: editing) { _ in
            if page >= store.current.pageCount { page = max(0, store.current.pageCount - 1) }
        }
        .onDisappear(perform: releaseAll)
    }

    // MARK: - 그리기

    private func pageView(_ p: Int, preset: GamePreset, layout: GameGridLayout) -> some View {
        ZStack(alignment: .topLeading) {
            if editing {
                ForEach(0..<(preset.rows * preset.columns), id: \.self) { index in
                    let row = index / preset.columns, col = index % preset.columns
                    let frame = layout.frame(row: row, col: col)
                    let occupied = preset.button(page: p, row: row, col: col).map { $0.id != dragID } ?? false
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color.secondary.opacity(0.35), style: StrokeStyle(lineWidth: 1.5, dash: [5]))
                        .overlay(Image(systemName: "plus").foregroundStyle(Color.secondary.opacity(0.5)))
                        .frame(width: frame.width, height: frame.height)
                        .position(x: frame.midX, y: frame.midY)
                        .opacity(occupied ? 0 : 1)
                }
            }
            ForEach(preset.buttons.filter { $0.page == p && $0.row < preset.rows && $0.col < preset.columns }) { button in
                let frame = layout.frame(row: button.row, col: button.col)
                GameButtonView(button: button, pressed: pressed.contains(button.id),
                               iconSize: preset.iconSize, showTitle: showTitles, editing: editing)
                    .frame(width: frame.width, height: frame.height)
                    .position(x: frame.midX, y: frame.midY)
                    .opacity(dragID == button.id ? 0.25 : 1)
            }
        }
    }

    // MARK: - 터치 처리 결과

    private func handlers(pageCount: Int) -> GameTouchHandlers {
        GameTouchHandlers(
            press: { button, down in
                if down {
                    pressed.insert(button.id)
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    if let control = button.action.phoneControl { PhoneMedia.shared.perform(control) }
                    if let command = button.action.command(down: true) { link.send(command) }
                } else {
                    pressed.remove(button.id)
                    if let command = button.action.command(down: false) {
                        link.send(command)
                        link.send(command)   // 키가 눌린 채 남지 않게 한 번 더 (서버는 중복을 무시)
                    }
                }
            },
            swipe: { offset in swipeOffset = offset },
            changePage: { newPage in
                withAnimation(.interactiveSpring(response: 0.35, dampingFraction: 0.86)) {
                    page = min(max(newPage, 0), pageCount - 1)
                    swipeOffset = 0
                }
            },
            tap: { button in onEdit(button) },
            tapEmpty: { p, row, col in onAdd(p, row, col) },
            drag: { id, point in
                if dragID == nil, id != nil { UIImpactFeedbackGenerator(style: .medium).impactOccurred() }
                dragID = id
                dragPoint = point
            },
            drop: { id, p, row, col in
                withAnimation(.easeOut(duration: 0.2)) {
                    store.move(id, toPage: p, row: row, col: col)
                }
            }
        )
    }

    /// 아이폰 볼륨 버튼이 있는 프리셋이면 첫 누름부터 지금 볼륨을 알 수 있게 미리 준비한다
    private func prepareVolume() {
        if store.current.buttons.contains(where: { $0.action.phoneControl?.isVolume == true }) {
            PhoneMedia.shared.prepareVolume()
        }
    }

    private func releaseAll() {
        for id in pressed {
            if let button = store.current.buttons.first(where: { $0.id == id }),
               let command = button.action.command(down: false) {
                link.send(command)
            }
        }
        pressed.removeAll()
    }
}

/// 게임박스 버튼 한 개의 모양
struct GameButtonView: View {
    let button: GameButton
    var pressed = false
    var iconSize: Double = 28
    var showTitle = true
    var editing = false

    var body: some View {
        let foreground = GameStyle.foreground(button.color)
        ZStack {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(GameStyle.color(button.color).opacity(pressed ? 1 : 0.8))
            if editing {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.7), lineWidth: 2)
            }
            VStack(spacing: 4) {
                Image(systemName: button.icon)
                    .font(.system(size: iconSize, weight: .semibold))
                if showTitle && !button.title.isEmpty {
                    Text(button.title)
                        .font(.caption.weight(.semibold))
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .minimumScaleFactor(0.5)
                }
            }
            .foregroundStyle(foreground)
            .padding(6)
        }
        .scaleEffect(pressed ? 0.93 : 1)
        .animation(.easeOut(duration: 0.08), value: pressed)
    }
}

// MARK: - 터치 처리 (UIKit)

struct GameTouchHandlers {
    var press: (GameButton, Bool) -> Void
    var swipe: (CGFloat) -> Void
    var changePage: (Int) -> Void
    var tap: (GameButton) -> Void
    var tapEmpty: (Int, Int, Int) -> Void
    var drag: (UUID?, CGPoint) -> Void
    var drop: (UUID, Int, Int, Int) -> Void
}

struct GameTouchSurface: UIViewRepresentable {
    var layout: GameGridLayout
    var buttons: [GameButton]
    var page: Int
    var pageCount: Int
    var editing: Bool
    var lockPaging: Bool
    var handlers: GameTouchHandlers

    func makeUIView(context: Context) -> GameTouchView {
        let view = GameTouchView()
        view.isMultipleTouchEnabled = true
        view.backgroundColor = .clear
        return view
    }

    func updateUIView(_ view: GameTouchView, context: Context) {
        view.update(layout: layout, buttons: buttons, page: page, pageCount: pageCount,
                    editing: editing, lockPaging: lockPaging, handlers: handlers)
    }
}

/// 여러 손가락으로 여러 버튼을 동시에 누를 수 있다.
/// - 평소: 버튼에 손을 대면 키 누름, 떼면 키 뗌. 한 손가락으로 옆으로 밀면 페이지 넘김(누르던 키는 뗌)
/// - 편집: 탭하면 편집, 꾹 누르면 들어서 옮기기(화면 끝에 대고 있으면 옆 페이지로), 빈칸 탭하면 추가
final class GameTouchView: UIView {
    private var layout = GameGridLayout(size: .zero, rows: 1, columns: 1, spacing: 0)
    private var buttons: [GameButton] = []
    private var page = 0
    private var pageCount = 1
    private var editing = false
    private var lockPaging = false
    private var handlers: GameTouchHandlers?

    private enum Role { case press(GameButton), swipe, idle, edit }
    private var roles: [ObjectIdentifier: Role] = [:]
    private var starts: [ObjectIdentifier: CGPoint] = [:]
    private var lastMove: (point: CGPoint, time: TimeInterval)?
    private var velocityX: CGFloat = 0

    // 편집 중 드래그
    private var editTouch: ObjectIdentifier?
    private var editButton: GameButton?
    private var pickupTimer: Timer?
    private var edgeTimer: Timer?
    private var dragging = false
    private var dragPoint = CGPoint.zero

    private let swipeThreshold: CGFloat = 30
    private let edgeWidth: CGFloat = 28

    func update(layout: GameGridLayout, buttons: [GameButton], page: Int, pageCount: Int,
                editing: Bool, lockPaging: Bool, handlers: GameTouchHandlers) {
        if editing != self.editing { cancelAll() }
        self.layout = layout
        self.buttons = buttons
        self.page = page
        self.pageCount = pageCount
        self.editing = editing
        self.lockPaging = lockPaging
        self.handlers = handlers
    }

    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        if newWindow == nil { cancelAll() }
    }

    private func button(at point: CGPoint) -> GameButton? {
        guard let cell = layout.cell(at: point) else { return nil }
        return buttons.first { $0.page == page && $0.row == cell.row && $0.col == cell.col }
    }

    // MARK: 터치

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            let id = ObjectIdentifier(touch)
            let point = touch.location(in: self)
            starts[id] = point
            if editing {
                guard editTouch == nil else { roles[id] = .idle; continue }
                editTouch = id
                roles[id] = .edit
                editButton = button(at: point)
                if editButton != nil { schedulePickup() }
            } else if let button = button(at: point) {
                roles[id] = .press(button)
                handlers?.press(button, true)
            } else {
                roles[id] = .idle
            }
            lastMove = (point, touch.timestamp)
            velocityX = 0
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            let id = ObjectIdentifier(touch)
            guard let start = starts[id], let role = roles[id] else { continue }
            let point = touch.location(in: self)
            let dx = point.x - start.x, dy = point.y - start.y
            if let last = lastMove, touch.timestamp > last.time {
                velocityX = (point.x - last.point.x) / CGFloat(touch.timestamp - last.time)
            }
            lastMove = (point, touch.timestamp)

            switch role {
            case .swipe:
                handlers?.swipe(rubberBand(dx))
            case .edit where dragging:
                dragPoint = point
                handlers?.drag(editButton?.id, point)
                updateEdgeTimer()
            case .edit:
                if hypot(dx, dy) > 10 {
                    cancelPickup()
                    if abs(dx) > abs(dy) { roles[id] = .swipe; handlers?.swipe(rubberBand(dx)) }
                    else { roles[id] = .idle }
                }
            case .press(let button):
                // 다른 손가락이 버튼을 누르고 있지 않을 때만 페이지를 넘긴다
                if !lockPaging, roles.count == 1, abs(dx) > swipeThreshold, abs(dx) > abs(dy) * 1.2 {
                    handlers?.press(button, false)
                    roles[id] = .swipe
                    handlers?.swipe(rubberBand(dx))
                }
            case .idle:
                if !lockPaging, roles.count == 1, abs(dx) > swipeThreshold, abs(dx) > abs(dy) * 1.2 {
                    roles[id] = .swipe
                    handlers?.swipe(rubberBand(dx))
                }
            }
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        finish(touches, cancelled: false)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        finish(touches, cancelled: true)
    }

    private func finish(_ touches: Set<UITouch>, cancelled: Bool) {
        for touch in touches {
            let id = ObjectIdentifier(touch)
            let point = touch.location(in: self)
            let start = starts[id] ?? point
            switch roles[id] {
            case .press(let button):
                handlers?.press(button, false)
            case .swipe:
                finishSwipe(dx: point.x - start.x)
            case .edit:
                finishEdit(at: point, moved: hypot(point.x - start.x, point.y - start.y) > 10, cancelled: cancelled)
            default:
                break
            }
            roles[id] = nil
            starts[id] = nil
            if editTouch == id { editTouch = nil }
        }
    }

    private func finishSwipe(dx: CGFloat) {
        var target = page
        if dx < -bounds.width * 0.2 || velocityX < -500 { target += 1 }
        if dx > bounds.width * 0.2 || velocityX > 500 { target -= 1 }
        handlers?.changePage(min(max(target, 0), pageCount - 1))
    }

    private func rubberBand(_ dx: CGFloat) -> CGFloat {
        let atStart = page == 0 && dx > 0
        let atEnd = page == pageCount - 1 && dx < 0
        return atStart || atEnd ? dx * 0.3 : dx
    }

    // MARK: 편집

    private func schedulePickup() {
        cancelPickup()
        pickupTimer = Timer.scheduledTimer(withTimeInterval: 0.35, repeats: false) { [weak self] _ in
            guard let self, let button = self.editButton, let id = self.editTouch, let start = self.starts[id] else { return }
            self.dragging = true
            self.dragPoint = start
            self.handlers?.drag(button.id, start)
        }
    }

    private func cancelPickup() {
        pickupTimer?.invalidate()
        pickupTimer = nil
    }

    private func finishEdit(at point: CGPoint, moved: Bool, cancelled: Bool) {
        cancelPickup()
        edgeTimer?.invalidate()
        edgeTimer = nil
        if dragging {
            dragging = false
            if !cancelled, let button = editButton, let cell = layout.cell(at: point, nearest: true) {
                handlers?.drop(button.id, page, cell.row, cell.col)
            }
            handlers?.drag(nil, point)
        } else if !moved && !cancelled {
            if let button = editButton {
                handlers?.tap(button)
            } else if let cell = layout.cell(at: point) {
                handlers?.tapEmpty(page, cell.row, cell.col)
            }
        }
        editButton = nil
    }

    /// 들고 있는 버튼을 화면 끝에 대고 있으면 옆 페이지로 넘긴다
    private func updateEdgeTimer() {
        let atEdge = dragPoint.x < edgeWidth || dragPoint.x > bounds.width - edgeWidth
        if !atEdge {
            edgeTimer?.invalidate()
            edgeTimer = nil
        } else if edgeTimer == nil {
            edgeTimer = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: true) { [weak self] _ in
                guard let self, self.dragging else { return }
                if self.dragPoint.x < self.edgeWidth, self.page > 0 {
                    self.handlers?.changePage(self.page - 1)
                } else if self.dragPoint.x > self.bounds.width - self.edgeWidth, self.page < self.pageCount - 1 {
                    self.handlers?.changePage(self.page + 1)
                }
            }
        }
    }

    private func cancelAll() {
        for role in roles.values {
            if case .press(let button) = role { handlers?.press(button, false) }
        }
        if dragging { handlers?.drag(nil, dragPoint) }
        roles.removeAll()
        starts.removeAll()
        cancelPickup()
        edgeTimer?.invalidate()
        edgeTimer = nil
        dragging = false
        editTouch = nil
        editButton = nil
        handlers?.swipe(0)
    }
}
