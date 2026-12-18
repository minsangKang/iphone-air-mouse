import Foundation

/// 모니터 밝기를 조절하는 방식
enum BrightnessMethod {
    /// 외부 모니터 백라이트 (m1ddc로 DDC/CI 제어)
    case ddc
    /// BetterDisplay로 화면만 어둡게 (DDC가 안 되는 모니터)
    case software
    /// 조절할 수 없음 (DDC 실패 + BetterDisplay 없음)
    case unavailable
}

struct DisplayInfo: Identifiable, Equatable {
    /// 디스플레이 UUID (재부팅 후에도 유지)
    var id: String
    var name: String
    var method: BrightnessMethod
    /// 0~1
    var brightness: Double
}

struct RemoteState: Equatable {
    var macName: String
    var displays: [DisplayInfo]
    /// 0~1, 조절할 수 없는 출력 장치면 nil
    var volume: Double?
    var muted: Bool?
    var outputDeviceName: String?
    var scheduledSleep: Date?
    /// 잠든 맥을 깨우는 데 필요한 MAC·IP 주소 (깨어 있을 때 읽어 저장해 둔다)
    var wakeInfo: MacWakeInfo?
    /// 맥의 '네트워크 접근 시 깨우기'(pmset womp) 설정
    var wakeOnNetwork: Bool?
}

/// Chrome 영상 제어
enum MediaCommand {
    case play
    case pause
    /// 초 단위, 음수면 뒤로
    case seek(Double)
}

/// 아이폰 → 맥
enum RemoteCommand {
    case setBrightness(displayID: String, value: Double)
    case setVolume(Double)
    case setMute(Bool)
    case sleepNow
    /// 화면을 켠다. 네트워크로 깨우면 맥이 화면을 끈 채(다크 웨이크) 깨어나서 필요하다
    case wakeDisplay
    case scheduleSleep(at: Date)
    case cancelSleep
    case media(MediaCommand)
    /// 영상이 있는 Chrome 창의 전체화면을 켜거나 끈다
    case toggleFullscreen
    /// 영상이 있는 Chrome 창을 다음 모니터로 옮긴다
    case moveWindowToNextScreen
}
