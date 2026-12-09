#if os(iOS)
import UIKit
#else
import AppKit
#endif
import Foundation
import Observation

/// Reads the clipboard and proposes text for the clipboard after confirmation.
@MainActor @Observable
final class ClipboardTool {
    nonisolated static let name = "read_clipboard"
    nonisolated static let writeName = "propose_clipboard"
    nonisolated static let maxReadCharacters = 50_000
    nonisolated static let maxWriteCharacters = 4_000
    private static let readPreference = "clipboardReadToolEnabled"
    private static let writePreference = "clipboardWriteToolEnabled"

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let read: (() throws -> String?)?
    @ObservationIgnored private let write: ((String) throws -> Void)?

    var isReadEnabled: Bool {
        didSet { defaults.set(isReadEnabled, forKey: Self.readPreference) }
    }

    var isWriteEnabled: Bool {
        didSet { defaults.set(isWriteEnabled, forKey: Self.writePreference) }
    }

    init(defaults: UserDefaults, read: (() throws -> String?)? = nil, write: ((String) throws -> Void)? = nil) {
        self.defaults = defaults
        self.read = read
        self.write = write
        isReadEnabled = defaults.bool(forKey: Self.readPreference)
        isWriteEnabled = defaults.bool(forKey: Self.writePreference)
    }

    static var readDisabled: PartnerError { PartnerError("请先在 Partner 的设置中启用读取剪贴板。") }
    static var writeDisabled: PartnerError { PartnerError("请先在 Partner 的设置中启用写入剪贴板。") }

    func run(arguments: String) async throws -> String {
        guard isReadEnabled else { throw Self.readDisabled }
        guard let fields = (try? JSONSerialization.jsonObject(with: Data(arguments.utf8))) as? Item,
              fields.isEmpty else { throw PartnerError("工具参数无效。") }
        try Task.checkCancellation()
        guard isReadEnabled else { throw Self.readDisabled }

        let text: String
        if let read {
            guard let value = try read(), !value.isEmpty else { throw PartnerError("剪贴板中没有文本。") }
            text = value
        } else {
            let value = Self.platformRead()
            guard !value.isEmpty else { throw PartnerError("剪贴板中没有文本。") }
            text = value
        }
        let truncated = text.count > Self.maxReadCharacters
        let payload: Item = [
            "text": String(text.prefix(Self.maxReadCharacters)),
            "truncated": truncated
        ]
        return String(decoding: try JSONSerialization.data(withJSONObject: payload), as: UTF8.self)
    }

    nonisolated static func propose(_ arguments: String) throws -> ActionDraft {
        guard let json = (try? JSONSerialization.jsonObject(with: Data(arguments.utf8))) as? Item,
              Set(json.keys).isSubset(of: ["text"]),
              let text = json["text"] as? String else {
            throw PartnerError("请提供要写入剪贴板的文本。")
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= maxWriteCharacters else {
            throw PartnerError("要写入剪贴板的文本过长或为空。")
        }
        return ActionDraft(kind: .clipboardWrite, title: trimmed)
    }

    func save(_ draft: ActionDraft) throws {
        guard isWriteEnabled else { throw Self.writeDisabled }
        guard draft.kind == .clipboardWrite else { throw PartnerError("剪贴板内容无效。") }
        if let write { try write(draft.title); return }
        Self.platformWrite(draft.title)
    }

    private nonisolated static func platformRead() -> String {
        #if os(iOS)
        UIPasteboard.general.string ?? ""
        #else
        NSPasteboard.general.string(forType: .string) ?? ""
        #endif
    }

    private nonisolated static func platformWrite(_ text: String) {
        #if os(iOS)
        UIPasteboard.general.string = text
        #else
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        #endif
    }
}