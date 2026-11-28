import CoreMotion
import Foundation

/// 자이로스코프(회전 속도)를 읽어 커서 이동량(픽셀)으로 바꾼다.
///
/// - 좌우: 폰을 세워 들든 눕혀 들든, 바닥 기준으로 좌우로 돌린 만큼 이동
/// - 상하: 폰 윗부분을 들어 올리거나 내린 만큼 이동
/// 가속도계는 오차가 쌓여 커서가 흘러가므로 쓰지 않는다.
final class MotionPointer {
    /// 1라디안(약 57도) 돌렸을 때 움직일 픽셀 수
    var sensitivity: Double = 900
    /// 이동량이 생길 때마다 호출된다 (백그라운드 스레드)
    var onMove: ((Int, Int) -> Void)?

    var isAvailable: Bool { manager.isDeviceMotionAvailable }

    private let manager = CMMotionManager()
    private let queue: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 1
        return q
    }()

    private let deadZone = 0.015      // 이보다 느린 회전(손떨림)은 무시 (rad/s)
    private let smoothing = 0.5       // 0~1, 클수록 부드럽지만 반응이 늦음
    private var lastTimestamp: TimeInterval?
    private var smoothX = 0.0, smoothY = 0.0
    private var remainX = 0.0, remainY = 0.0   // 1픽셀 미만 남은 값

    func start() {
        guard manager.isDeviceMotionAvailable, !manager.isDeviceMotionActive else { return }
        resetState()
        manager.deviceMotionUpdateInterval = 1.0 / 100.0
        manager.startDeviceMotionUpdates(to: queue) { [weak self] motion, _ in
            guard let self, let motion else { return }
            self.process(motion)
        }
    }

    func stop() {
        manager.stopDeviceMotionUpdates()
        queue.addOperation { [weak self] in self?.resetState() }
    }

    private func resetState() {
        lastTimestamp = nil
        smoothX = 0; smoothY = 0
        remainX = 0; remainY = 0
    }

    private func process(_ motion: CMDeviceMotion) {
        defer { lastTimestamp = motion.timestamp }
        guard let last = lastTimestamp else { return }
        let dt = min(max(motion.timestamp - last, 0), 0.05)

        let rate = motion.rotationRate   // 보정된 자이로 값
        let g = motion.gravity
        let gLength = (g.x * g.x + g.y * g.y + g.z * g.z).squareRoot()
        guard gLength > 0.1 else { return }

        // 바닥 기준 좌우 회전 속도 (위쪽 방향 = 중력의 반대)
        let yawRate = -(rate.x * g.x + rate.y * g.y + rate.z * g.z) / gLength
        // 화면 좌표: 왼쪽으로 돌리면 x 감소, 위로 들면 y 감소
        let vx = applyDeadZone(-yawRate)
        let vy = applyDeadZone(-rate.x)

        smoothX = smoothX * smoothing + vx * (1 - smoothing)
        smoothY = smoothY * smoothing + vy * (1 - smoothing)

        let moveX = smoothX * sensitivity * dt + remainX
        let moveY = smoothY * sensitivity * dt + remainY
        let dx = Int(moveX.rounded(.towardZero))
        let dy = Int(moveY.rounded(.towardZero))
        remainX = moveX - Double(dx)
        remainY = moveY - Double(dy)

        if dx != 0 || dy != 0 {
            onMove?(dx, dy)
        }
    }

    private func applyDeadZone(_ value: Double) -> Double {
        abs(value) < deadZone ? 0 : value
    }
}
