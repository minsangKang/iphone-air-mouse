import SwiftUI
import UIKit
import UniformTypeIdentifiers

extension UTType {
    /// AirMouse 프리셋 파일 (.airmousepreset). 내용은 JSON이라 다른 곳에서도 열어 볼 수 있다.
    /// 앱이 이 형식의 주인으로 등록돼 있어서 에어드롭으로 받으면 바로 AirMouse에서 열린다.
    static let airMousePreset = UTType(exportedAs: "com.minsangkang.airmouse.preset", conformingTo: .json)
}

/// 프리셋을 파일로 주고받는다 (에어드롭, 파일 앱, 메시지 등)
enum PresetFile {
    static let fileExtension = "airmousepreset"

    private struct Envelope: Codable {
        var app = "AirMouse"
        var version = 1
        var preset: GamePreset
    }

    enum ReadError: LocalizedError {
        case invalid
        var errorDescription: String? { "AirMouse 프리셋 파일이 아니거나 내용이 손상됐어요." }
    }

    /// 임시 폴더에 "<프리셋 이름>.airmousepreset" 파일을 만든다
    static func write(_ preset: GamePreset) throws -> URL {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(Envelope(preset: preset))

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("SharePreset", isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(safeName(preset.name)).appendingPathExtension(fileExtension)
        try data.write(to: url)
        return url
    }

    /// 받은 파일에서 프리셋을 읽는다. 다 읽은 뒤 iOS가 받아 둔 사본(Inbox)은 지운다.
    static func read(_ url: URL) throws -> GamePreset {
        let scoped = url.startAccessingSecurityScopedResource()
        defer {
            if scoped { url.stopAccessingSecurityScopedResource() }
            if url.pathComponents.contains("Inbox") { try? FileManager.default.removeItem(at: url) }
        }
        let data = try Data(contentsOf: url)
        let decoder = JSONDecoder()
        if let envelope = try? decoder.decode(Envelope.self, from: data) { return envelope.preset }
        if let preset = try? decoder.decode(GamePreset.self, from: data) { return preset }
        throw ReadError.invalid
    }

    private static func safeName(_ name: String) -> String {
        let cleaned = name.components(separatedBy: CharacterSet(charactersIn: "/\\:?*\"<>|")).joined(separator: "-")
            .trimmingCharacters(in: .whitespaces)
        return cleaned.isEmpty ? "AirMouse 프리셋" : cleaned
    }

    // MARK: 공유 시트

    /// 메뉴에서 바로 쓸 수 있게 UIKit 공유 시트를 맨 위 화면에 띄운다
    @MainActor
    static func share(_ url: URL) {
        guard let root = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)?.rootViewController else { return }
        var top = root
        while let presented = top.presentedViewController { top = presented }

        let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        // 아이패드는 팝오버로 뜨므로 기준 위치가 필요하다 (화면 위쪽 가운데)
        if let popover = sheet.popoverPresentationController {
            popover.sourceView = top.view
            popover.sourceRect = CGRect(x: top.view.bounds.midX, y: top.view.safeAreaInsets.top, width: 1, height: 1)
            popover.permittedArrowDirections = .up
        }
        top.present(sheet, animated: true)
    }
}
