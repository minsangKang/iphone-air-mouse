import SwiftUI
import UIKit

enum TrackpadEvent {
    /// 한 손가락 이동 (pt 단위, dt = 이전 이동과의 시간 간격)
    case move(dx: CGFloat, dy: CGFloat, dt: TimeInterval)
    /// 두 손가락 위아래 이동 (pt 단위)
    case scroll(dy: CGFloat)
    /// 두 손가락 벌리기(+) / 오므리기(-) 단계
    case zoom(steps: Int)
    case leftClick
    case rightClick
    /// 두 번 탭한 뒤 누른 채로 끌기
    case dragStart
    case dragEnd
}

/// 화면 전체를 노트북 트랙패드처럼 쓰는 터치 영역
struct TrackpadView: UIViewRepresentable {
    var tapToDrag: Bool
    var onEvent: (TrackpadEvent) -> Void
    /// 화면이 가로/세로로 돌아갈 때 호출된다
    var onOrientationChange: (UIInterfaceOrientation) -> Void = { _ in }

    func makeUIView(context: Context) -> TrackpadSurface {
        let view = TrackpadSurface()
        view.isMultipleTouchEnabled = true
        view.backgroundColor = .clear
        return view
    }

    func updateUIView(_ view: TrackpadSurface, context: Context) {
        view.onEvent = onEvent
        view.tapToDrag = tapToDrag
        view.onOrientationChange = onOrientationChange
    }
}

/// - 한 손가락으로 끌기: 포인터 이동
/// - 두 손가락으로 위아래: 스크롤
/// - 두 손가락 벌리기/오므리기: 확대/축소
/// - 짧게 탭: 좌클릭 / 1초 누르기: 우클릭
/// - 탭 후 바로 다시 눌러 끌기: 드래그 (눌렀다 바로 떼면 더블클릭)
final class TrackpadSurface: UIView {
    var onEvent: ((TrackpadEvent) -> Void)?
    var onOrientationChange: ((UIInterfaceOrientation) -> Void)?
    var tapToDrag = true
    private var orientation: UIInterfaceOrientation?

    override func layoutSubviews() {
        super.layoutSubviews()
        // 회전이 끝나면 크기가 바뀌면서 여기가 불린다
        guard let current = window?.windowScene?.interfaceOrientation, current != orientation else { return }
        orientation = current
        onOrientationChange?(current)
    }

    private let tapMaxDuration: TimeInterval = 0.35
    private let longPressDuration: TimeInterval = 1.0
    private let doubleTapWindow: TimeInterval = 0.3
    private let moveTolerance: CGFloat = 10   // 이보다 덜 움직이면 탭/길게 누르기로 본다
    private let zoomStepRatio = 1.25          // 손가락 간격이 이 비율만큼 바뀔 때마다 한 단계 확대/축소

    /// 두 손가락 제스처는 처음 움직임을 보고 스크롤인지 확대/축소인지 정한 뒤 끝날 때까지 유지한다
    private enum TwoFingerMode { case undecided, scroll, zoom }
    private var twoFingerMode = TwoFingerMode.undecided
    private var twoFingerStartCentroid = CGPoint.zero
    private var twoFingerStartSpread: CGFloat = 0
    private var zoomStepsSent = 0

    private var active = Set<UITouch>()
    private var origins: [ObjectIdentifier: CGPoint] = [:]
    private var lastCentroid: CGPoint?
    private var lastTime: TimeInterval = 0

    private var startTime: TimeInterval = 0
    private var maxFingers = 0
    private var moved = false
    private var longPressFired = false
    private var dragging = false
    private var lastTapEnd: TimeInterval = -.infinity
    private var longPressTimer: Timer?

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        let wasIdle = active.isEmpty
        for touch in touches {
            active.insert(touch)
            origins[ObjectIdentifier(touch)] = touch.location(in: self)
        }
        let now = touches.first?.timestamp ?? 0

        if wasIdle {
            startTime = now
            maxFingers = 0
            moved = false
            longPressFired = false
            if tapToDrag, active.count == 1, now - lastTapEnd < doubleTapWindow {
                dragging = true
                onEvent?(.dragStart)
            } else if active.count == 1 {
                scheduleLongPress()
            }
        }
        maxFingers = max(maxFingers, active.count)
        if active.count > 1 {
            cancelLongPress()
            endDrag()
        }
        resetTracking(at: now)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let centroid = centroid(), let now = touches.first?.timestamp else { return }
        if let last = lastCentroid {
            let dx = centroid.x - last.x
            let dy = centroid.y - last.y
            if active.count == 1 {
                onEvent?(.move(dx: dx, dy: dy, dt: now - lastTime))
            } else {
                handleTwoFingers(centroid: centroid, dy: dy)
            }
        }
        lastCentroid = centroid
        lastTime = now

        if !moved, active.contains(where: { distanceFromOrigin($0) > moveTolerance }) {
            moved = true
            cancelLongPress()
        }
    }

    private func handleTwoFingers(centroid: CGPoint, dy: CGFloat) {
        if twoFingerMode == .undecided {
            let slide = hypot(centroid.x - twoFingerStartCentroid.x, centroid.y - twoFingerStartCentroid.y)
            let spreadChange = abs(spread() - twoFingerStartSpread)
            if active.count == 2, spreadChange > 24, spreadChange > slide {
                twoFingerMode = .zoom
            } else if slide > 12 {
                twoFingerMode = .scroll
                // 판단하는 동안 움직인 만큼 한 번에 스크롤
                onEvent?(.scroll(dy: centroid.y - twoFingerStartCentroid.y))
                return
            }
        }
        switch twoFingerMode {
        case .scroll:
            onEvent?(.scroll(dy: dy))
        case .zoom:
            guard active.count == 2, twoFingerStartSpread > 0 else { return }
            let scale = Double(spread() / twoFingerStartSpread)
            let steps = Int((log(scale) / log(zoomStepRatio)).rounded(.towardZero))
            if steps != zoomStepsSent {
                onEvent?(.zoom(steps: steps - zoomStepsSent))
                zoomStepsSent = steps
            }
        case .undecided:
            break
        }
    }

    /// 두 손가락 사이 거리 (손가락이 셋 이상이면 처음 두 개)
    private func spread() -> CGFloat {
        let points = active.prefix(2).map { $0.location(in: self) }
        guard points.count == 2 else { return 0 }
        return hypot(points[0].x - points[1].x, points[0].y - points[1].y)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        finish(touches, cancelled: false)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        finish(touches, cancelled: true)
    }

    private func finish(_ touches: Set<UITouch>, cancelled: Bool) {
        for touch in touches {
            active.remove(touch)
            origins[ObjectIdentifier(touch)] = nil
        }
        let now = touches.first?.timestamp ?? 0
        guard active.isEmpty else {
            resetTracking(at: now)   // 손가락 수가 바뀌면 중심점이 튀지 않게 기준을 다시 잡음
            return
        }

        cancelLongPress()
        lastCentroid = nil
        if dragging {
            endDrag()
            lastTapEnd = -.infinity
        } else if !cancelled, !moved, !longPressFired, maxFingers == 1, now - startTime < tapMaxDuration {
            onEvent?(.leftClick)
            lastTapEnd = now
        }
    }

    private func endDrag() {
        guard dragging else { return }
        dragging = false
        onEvent?(.dragEnd)
    }

    private func scheduleLongPress() {
        cancelLongPress()
        longPressTimer = Timer.scheduledTimer(withTimeInterval: longPressDuration, repeats: false) { [weak self] _ in
            guard let self, self.active.count == 1, !self.moved, !self.dragging else { return }
            self.longPressFired = true
            self.onEvent?(.rightClick)
        }
    }

    private func cancelLongPress() {
        longPressTimer?.invalidate()
        longPressTimer = nil
    }

    private func resetTracking(at time: TimeInterval) {
        lastCentroid = centroid()
        lastTime = time
        // 손가락 수가 바뀌면 두 손가락 제스처를 처음부터 다시 판단
        twoFingerMode = active.count > 2 ? .scroll : .undecided
        twoFingerStartCentroid = lastCentroid ?? .zero
        twoFingerStartSpread = spread()
        zoomStepsSent = 0
    }

    private func centroid() -> CGPoint? {
        guard !active.isEmpty else { return nil }
        let sum = active.reduce(CGPoint.zero) { partial, touch in
            let p = touch.location(in: self)
            return CGPoint(x: partial.x + p.x, y: partial.y + p.y)
        }
        let n = CGFloat(active.count)
        return CGPoint(x: sum.x / n, y: sum.y / n)
    }

    private func distanceFromOrigin(_ touch: UITouch) -> CGFloat {
        guard let origin = origins[ObjectIdentifier(touch)] else { return 0 }
        let p = touch.location(in: self)
        return hypot(p.x - origin.x, p.y - origin.y)
    }
}

/// 손가락 이동량(pt)을 PC 커서 픽셀 / 휠 값으로 바꾼다.
final class TrackpadMapper {
    private var remainX = 0.0, remainY = 0.0, remainScroll = 0.0

    /// speed: 천천히 움직일 때 1pt당 픽셀. 빠르게 움직일수록 최대 3배까지 가속된다.
    func pixels(dx: CGFloat, dy: CGFloat, dt: TimeInterval, speed: Double) -> (Int, Int)? {
        let velocity = Double(hypot(dx, dy)) / max(dt, 1.0 / 240)   // pt/s
        let gain = speed * min(1 + velocity / 600, 3)
        let x = Double(dx) * gain + remainX
        let y = Double(dy) * gain + remainY
        let px = Int(x.rounded(.towardZero))
        let py = Int(y.rounded(.towardZero))
        remainX = x - Double(px)
        remainY = y - Double(py)
        return (px != 0 || py != 0) ? (px, py) : nil
    }

    /// speed: 1pt당 휠 값 (120 = 한 칸). natural이면 손가락 방향대로 화면이 움직인다.
    func wheel(dy: CGFloat, speed: Double, natural: Bool) -> Int? {
        let value = Double(dy) * speed * (natural ? 1 : -1) + remainScroll
        let amount = Int(value.rounded(.towardZero))
        remainScroll = value - Double(amount)
        return amount != 0 ? amount : nil
    }
}
