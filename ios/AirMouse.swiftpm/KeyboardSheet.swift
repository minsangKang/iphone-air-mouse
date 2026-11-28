import SwiftUI
import UIKit

/// 상단 키보드 버튼으로 여는 하단 입력창. 입력한 글자가 PC 커서 위치에 바로 적힌다.
/// (시스템 시트는 뒤쪽 터치를 중간에 끊어서, 트랙패드를 계속 쓸 수 있게 화면 하단에 직접 붙인다)
struct KeyboardSheet: View {
    @ObservedObject var link: MouseLink
    var onClose: () -> Void

    @State private var height: CGFloat = 36
    @State private var isEmpty = true
    @State private var clearCount = 0

    var body: some View {
        HStack(alignment: .bottom, spacing: 12) {
            TypingField(
                height: $height,
                isEmpty: $isEmpty,
                clearCount: clearCount,
                onInsert: insert,
                onBackspace: { count in link.send("K backspace \(count)") }
            )
            .frame(height: height)
            .overlay(alignment: .leading) {
                if isEmpty {
                    Text("입력하면 PC에 바로 적혀요")
                        .foregroundStyle(.tertiary)
                        .allowsHitTesting(false)
                }
            }

            // 보내기: PC에 Enter. 채팅 앱에서는 메시지가 전송되므로 입력창도 비운다
            Button {
                link.send("K enter")
                clearCount += 1
            } label: {
                Image(systemName: "return")
                    .font(.title3)
                    .frame(height: 36)
            }
            .accessibilityLabel("Enter 보내기")

            Button(action: onClose) {
                Image(systemName: "keyboard.chevron.compact.down")
                    .font(.title3)
                    .frame(height: 36)
            }
            .accessibilityLabel("키보드 닫기")
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .background(
            // 아래쪽 모서리는 키보드/화면 밖으로 밀어내서 위쪽만 둥글게 보이게 한다 (iOS 16 호환)
            RoundedRectangle(cornerRadius: 24)
                .fill(Color(.secondarySystemBackground))
                .padding(.bottom, -40)
                .ignoresSafeArea(edges: .bottom)
        )
    }

    /// 줄바꿈은 Shift+Enter로(채팅 앱에서도 보내지 않고 줄만 바꿈), 긴 글은 패킷 하나에 들어가게 나눠 보낸다
    private func insert(_ text: String) {
        for (index, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            if index > 0 { link.send("K newline") }
            var rest = Substring(line)
            while !rest.isEmpty {
                link.send("T " + rest.prefix(100))
                rest = rest.dropFirst(100)
            }
        }
    }
}

/// 여러 줄 입력창. 글이 길어지면 4줄까지 늘어나고, 그 뒤로는 스크롤된다.
/// 내용이 바뀔 때마다 "이전에 보낸 내용"과 비교해서 달라진 부분만 PC로 보낸다.
/// 한글은 ㅎ → 하 → 한 처럼 조합되므로, 바뀐 글자를 지우고(backspace) 새 글자를 적는 식으로 따라간다.
/// 줄바꿈(Return)도 그대로 글자로 들어가서 PC에는 Shift+Enter로 전달된다.
struct TypingField: UIViewRepresentable {
    @Binding var height: CGFloat
    @Binding var isEmpty: Bool
    /// 값이 바뀌면 입력창을 비운다 (PC에는 아무것도 보내지 않음)
    var clearCount: Int
    var onInsert: (String) -> Void
    var onBackspace: (Int) -> Void

    static let maxLines: CGFloat = 4

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> TypingTextView {
        let view = TypingTextView()
        view.font = .preferredFont(forTextStyle: .body)
        view.backgroundColor = .clear
        view.textContainerInset = UIEdgeInsets(top: 8, left: 0, bottom: 8, right: 0)
        view.textContainer.lineFragmentPadding = 0
        view.autocorrectionType = .no
        view.autocapitalizationType = .none
        view.spellCheckingType = .no
        view.smartQuotesType = .no
        view.smartDashesType = .no
        view.smartInsertDeleteType = .no
        view.delegate = context.coordinator
        view.onEmptyBackspace = { [weak coordinator = context.coordinator] in
            coordinator?.parent.onBackspace(1)
        }
        DispatchQueue.main.async { view.becomeFirstResponder() }
        return view
    }

    func updateUIView(_ view: TypingTextView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.clearIfNeeded(view, count: clearCount)
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: TypingField
        private var sent = ""   // PC에 적혀 있다고 보는 내용
        private var clearCount = 0

        init(_ parent: TypingField) { self.parent = parent }

        func textViewDidChange(_ view: UITextView) {
            let old = Array(sent)
            let new = Array(view.text ?? "")
            var same = 0
            while same < old.count, same < new.count, old[same] == new[same] { same += 1 }
            if old.count > same { parent.onBackspace(old.count - same) }
            if new.count > same { parent.onInsert(String(new[same...])) }
            sent = String(new)

            // 아주 길어지면 앞부분을 덜어낸다 (PC 쪽 글자는 그대로, 비교 기준만 줄임)
            if view.markedTextRange == nil, new.count > 1000 {
                sent = String(new.suffix(300))
                view.text = sent
            }

            parent.isEmpty = sent.isEmpty
            updateHeight(view)
            view.scrollRangeToVisible(NSRange(location: (view.text as NSString).length, length: 0))
        }

        func clearIfNeeded(_ view: UITextView, count: Int) {
            guard count != clearCount else { return }
            clearCount = count
            view.unmarkText()   // 한글 조합 중이던 글자도 확정 후 비움
            view.text = ""
            sent = ""
            DispatchQueue.main.async {
                self.parent.isEmpty = true
                self.updateHeight(view)
            }
        }

        private func updateHeight(_ view: UITextView) {
            let lineHeight = view.font?.lineHeight ?? 20
            let inset = view.textContainerInset.top + view.textContainerInset.bottom
            let fitting = view.sizeThatFits(CGSize(width: view.bounds.width, height: .greatestFiniteMagnitude)).height
            let height = min(max(fitting, lineHeight + inset), lineHeight * TypingField.maxLines + inset)
            if abs(parent.height - height) > 0.5 { parent.height = height }
        }
    }
}

final class TypingTextView: UITextView {
    var onEmptyBackspace: (() -> Void)?

    /// 입력란이 비어 있어도 지우기를 누르면 PC의 글자를 지운다
    override func deleteBackward() {
        if text.isEmpty { onEmptyBackspace?() }
        super.deleteBackward()
    }

    /// 커서는 항상 맨 끝에 둔다 (중간을 고치면 PC 쪽과 어긋나므로)
    override func closestPosition(to point: CGPoint) -> UITextPosition? {
        endOfDocument
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        action == #selector(paste(_:))
    }
}
