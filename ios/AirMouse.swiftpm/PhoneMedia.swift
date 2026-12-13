import MediaPlayer
import UIKit

/// 게임박스 버튼으로 아이폰에서 바로 하는 일
enum PhoneControl: String, Codable, CaseIterable {
    case playPause, next, previous, volumeUp, volumeDown

    var name: String {
        switch self {
        case .playPause: return "음악 재생/일시정지"
        case .next: return "음악 다음 곡"
        case .previous: return "음악 이전 곡"
        case .volumeUp: return "아이폰 볼륨 크게"
        case .volumeDown: return "아이폰 볼륨 작게"
        }
    }

    var isVolume: Bool { self == .volumeUp || self == .volumeDown }

    var icon: String {
        switch self {
        case .playPause: return "playpause.fill"
        case .next: return "forward.fill"
        case .previous: return "backward.fill"
        case .volumeUp: return "speaker.wave.3.fill"
        case .volumeDown: return "speaker.wave.1.fill"
        }
    }
}

/// Apple Music(음악 앱) 재생 제어와 아이폰 전체 볼륨 조절
@MainActor
final class PhoneMedia {
    static let shared = PhoneMedia()

    private let volumeStep: Float = 1 / 16   // 볼륨 버튼 한 칸과 같은 크기
    private var volumeView: MPVolumeView?

    func perform(_ control: PhoneControl) {
        switch control {
        case .playPause, .next, .previous:
            withMusicAccess { Self.music(control) }
        case .volumeUp:
            changeVolume(by: volumeStep)
        case .volumeDown:
            changeVolume(by: -volumeStep)
        }
    }

    // MARK: 음악

    private static func music(_ control: PhoneControl) {
        let player = MPMusicPlayerController.systemMusicPlayer
        switch control {
        case .playPause:
            if player.playbackState == .playing { player.pause() } else { player.play() }
        case .next:
            player.skipToNextItem()
        case .previous:
            // 곡 앞부분이 아니면 처음으로, 앞부분이면 이전 곡으로 (음악 앱과 같은 동작)
            if player.currentPlaybackTime > 3 { player.skipToBeginning() } else { player.skipToPreviousItem() }
        default:
            break
        }
    }

    /// 음악 앱 제어에는 "미디어 및 Apple Music" 권한이 필요하다. 처음 한 번 묻고, 허용되면 바로 실행한다.
    private func withMusicAccess(_ action: @escaping () -> Void) {
        switch MPMediaLibrary.authorizationStatus() {
        case .authorized:
            action()
        case .notDetermined:
            MPMediaLibrary.requestAuthorization { status in
                guard status == .authorized else { return }
                DispatchQueue.main.async(execute: action)
            }
        default:
            UINotificationFeedbackGenerator().notificationOccurred(.error)
        }
    }

    // MARK: 볼륨

    /// 볼륨 버튼이 있으면 미리 슬라이더를 붙여 둔다. 그래야 첫 번째 누름부터 지금 볼륨을 알고 있다.
    func prepareVolume() {
        _ = installVolumeView()
    }

    /// iOS는 앱이 시스템 볼륨을 직접 바꾸는 API를 주지 않아서, MPVolumeView 안의 슬라이더를 움직인다.
    /// 지금 볼륨도 이 슬라이더 값으로 읽는다. 하드웨어 버튼으로 바꾼 볼륨도 따라가기 때문이다.
    /// (AVAudioSession.outputVolume은 오디오 세션을 켜지 않은 앱에서는 갱신되지 않아 쓸 수 없다)
    private func changeVolume(by delta: Float) {
        let fresh = volumeView?.window == nil
        guard installVolumeView() else { return }
        // 방금 붙인 슬라이더는 시스템 볼륨을 받아 올 때까지 잠깐 기다린다
        DispatchQueue.main.asyncAfter(deadline: .now() + (fresh ? 0.3 : 0)) { [weak self] in
            guard let slider = self?.volumeView?.subviews.compactMap({ $0 as? UISlider }).first else { return }
            slider.value = min(max(slider.value + delta, 0), 1)
            slider.sendActions(for: .valueChanged)
        }
    }

    private func installVolumeView() -> Bool {
        if volumeView?.window != nil { return true }
        volumeView?.removeFromSuperview()
        guard let window = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .flatMap(\.windows)
            .first(where: \.isKeyWindow) else { return false }
        let view = MPVolumeView(frame: CGRect(x: -2000, y: -2000, width: 10, height: 10))
        window.addSubview(view)
        volumeView = view
        return true
    }
}
