import Foundation

struct SSHSettings: Equatable {
    var host: String
    var port: Int
    var username: String
    var password: String

    var isComplete: Bool { !host.isEmpty && !username.isEmpty && !password.isEmpty }
}

/// 설정 저장: 일반 값은 UserDefaults, 비밀값은 Keychain
enum MacSSHStore {
    private static let defaults = UserDefaults.standard

    static var ssh: SSHSettings {
        get {
            SSHSettings(
                host: defaults.string(forKey: "ssh.host") ?? "",
                port: defaults.object(forKey: "ssh.port") as? Int ?? 22,
                username: defaults.string(forKey: "ssh.username") ?? "",
                password: Keychain.get("ssh.password") ?? ""
            )
        }
        set {
            defaults.set(newValue.host, forKey: "ssh.host")
            defaults.set(newValue.port, forKey: "ssh.port")
            defaults.set(newValue.username, forKey: "ssh.username")
            Keychain.set(newValue.password, for: "ssh.password")
        }
    }

    /// SSH 호스트 키 (처음 연결할 때 저장하고 이후 바뀌면 연결 거부)
    static func trustedHostKey(for host: String) -> String? {
        defaults.string(forKey: "ssh.hostKey.\(host)")
    }

    static func setTrustedHostKey(_ key: String?, for host: String) {
        defaults.set(key, forKey: "ssh.hostKey.\(host)")
    }

    /// 마지막으로 읽은 맥의 MAC·IP 주소 (잠든 맥 깨우기용)
    static func wakeInfo(for host: String) -> MacWakeInfo? {
        defaults.data(forKey: "ssh.wake.\(host)").flatMap { try? JSONDecoder().decode(MacWakeInfo.self, from: $0) }
    }

    static func setWakeInfo(_ info: MacWakeInfo, for host: String) {
        guard wakeInfo(for: host) != info, let data = try? JSONEncoder().encode(info) else { return }
        defaults.set(data, forKey: "ssh.wake.\(host)")
    }
}
