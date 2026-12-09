#if os(macOS)
import AppKit
#else
import UIKit
#endif
import Foundation

/// Opens a prefilled mailto: draft after the user confirms the card.
@MainActor
struct MailTool {
    nonisolated static let writeName = "propose_mail"
    nonisolated static let maxBodyCharacters = 1_500

    private let open: ((URL) -> Void)?

    init(open: ((URL) -> Void)? = nil) {
        self.open = open
    }

    nonisolated static func propose(_ arguments: String) throws -> ActionDraft {
        guard let json = (try? JSONSerialization.jsonObject(with: Data(arguments.utf8))) as? Item,
              Set(json.keys).isSubset(of: ["to", "subject", "body"]) else {
            throw PartnerError("工具参数无效。")
        }
        let to = try field(json["to"], limit: 254)
        if let to {
            let parts = to.split(separator: "@", omittingEmptySubsequences: false)
            guard parts.count == 2, parts.allSatisfy({ !$0.isEmpty }), !to.contains(where: \.isWhitespace) else {
                throw PartnerError("请提供有效的收件人地址。")
            }
        }
        let subject = try field(json["subject"], limit: 500)
        let body = try field(json["body"], limit: maxBodyCharacters)
        guard to != nil || subject != nil || body != nil else {
            throw PartnerError("请提供收件人、主题或正文中的至少一项。")
        }
        return ActionDraft(kind: .mailDraft, title: subject ?? to ?? String(localized: "邮件草稿"),
                           mail: MailChanges(to: to, subject: subject, body: body))
    }

    func save(_ draft: ActionDraft) throws {
        guard draft.kind == .mailDraft, let mail = draft.mail else { throw PartnerError("邮件内容无效。") }
        guard let url = Self.mailtoURL(mail) else { throw PartnerError("邮件地址无效。") }
        if let open { open(url); return }
        #if os(macOS)
        NSWorkspace.shared.open(url)
        #else
        UIApplication.shared.open(url)
        #endif
    }

    nonisolated static func mailtoURL(_ mail: MailChanges) -> URL? {
        var components = URLComponents()
        components.scheme = "mailto"
        components.path = mail.to ?? ""
        var items: [URLQueryItem] = []
        if let subject = mail.subject { items.append(URLQueryItem(name: "subject", value: subject)) }
        if let body = mail.body { items.append(URLQueryItem(name: "body", value: body)) }
        if !items.isEmpty { components.queryItems = items }
        return components.url
    }

    private nonisolated static func field(_ value: Any?, limit: Int) throws -> String? {
        guard let value else { return nil }
        guard let value = value as? String else { throw PartnerError("工具参数无效。") }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= limit else { throw PartnerError("工具参数无效。") }
        return trimmed
    }
}