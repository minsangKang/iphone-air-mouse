import SwiftUI

/// 맥 SSH 접속 정보. 설정 화면에서 밀어 들어오거나(push) 맥 탭에서 시트로 연다.
struct MacSSHSettingsView: View {
    @EnvironmentObject private var session: RemoteSession
    @Environment(\.dismiss) private var dismiss
    /// 시트로 열었으면 닫기 버튼을 둔다 (밀어 들어온 경우엔 뒤로 가기가 있음)
    var showsClose = false

    @State private var ssh = MacSSHStore.ssh
    @State private var portText = String(MacSSHStore.ssh.port)
    @State private var hostKeyCleared = false

    var body: some View {
        Form {
            sshSections
        }
        .navigationTitle("맥 SSH 접속")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if showsClose {
                ToolbarItem(placement: .cancellationAction) {
                    Button("닫기") { dismiss() }
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("저장") { save() }
                    .disabled(!canSave)
            }
        }
    }

    private var canSave: Bool {
        ssh.isComplete && Int(portText) != nil
    }

    // MARK: - SSH

    @ViewBuilder
    private var sshSections: some View {
        Section {
            TextField("호스트 (예: macmini.local)", text: $ssh.host)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
            TextField("포트", text: $portText)
                .keyboardType(.numberPad)
            TextField("사용자 이름", text: $ssh.username)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            SecureField("비밀번호", text: $ssh.password)
        } header: {
            Text("맥 접속 정보")
        } footer: {
            Text("맥의 원격 로그인(SSH)으로 명령을 보내고, 상태는 5초마다 새로 읽어와요.")
        }

        Section {
            VStack(alignment: .leading, spacing: 6) {
                Text("1. 시스템 설정 → 일반 → 공유 → 원격 로그인 켜기")
                Text("2. 터미널에서 brew install m1ddc")
                Text("3. (선택) DDC가 안 되는 모니터: BetterDisplay 실행 + brew install waydabber/betterdisplay/betterdisplaycli")
                Text("4. (선택) 영상 제어·모니터 이동: Chrome → 보기 → 개발자 → Apple 이벤트의 JavaScript 허용")
                Text("5. (선택) 전체화면: 개인정보 보호 및 보안 → 손쉬운 사용에 /usr/libexec/sshd-keygen-wrapper 추가")
                Text("6. (선택) 전원 버튼으로 깨우기: 시스템 설정 → 에너지 → 네트워크 접근 시 깨우기 켜기 (유선 연결이 가장 확실해요)")
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
        } header: {
            Text("맥 준비")
        }

        Section {
            Button("저장된 호스트 키 지우기", role: .destructive) {
                MacSSHStore.setTrustedHostKey(nil, for: ssh.host)
                hostKeyCleared = true
            }
            .disabled(ssh.host.isEmpty || MacSSHStore.trustedHostKey(for: ssh.host) == nil && !hostKeyCleared)
        } footer: {
            Text(hostKeyCleared
                 ? "다음 연결 때 맥의 호스트 키를 새로 저장해요."
                 : "처음 연결할 때 맥의 호스트 키를 저장하고, 이후 키가 바뀌면 연결을 막아요. 맥을 재설치했다면 지워 주세요.")
        }
    }

    private func save() {
        ssh.port = Int(portText) ?? 22
        ssh.host = ssh.host.trimmingCharacters(in: .whitespaces)
        MacSSHStore.ssh = ssh
        session.reload()
        dismiss()
    }
}
