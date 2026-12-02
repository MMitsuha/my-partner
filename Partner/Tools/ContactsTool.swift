import Contacts
import Foundation
import Observation

struct ContactChanges: Codable, Equatable, Sendable {
    let targetID: String?
    let givenName: String?
    let familyName: String?
    let phone: String?
    let email: String?

    func apply(to contact: CNMutableContact) {
        if let name = givenName { contact.givenName = name }
        if let name = familyName { contact.familyName = name }
        if let phone {
            let dialString = Self.dialString(phone)
            if !contact.phoneNumbers.contains(where: { Self.dialString($0.value.stringValue) == dialString }) {
                contact.phoneNumbers.append(CNLabeledValue(label: CNLabelOther, value: CNPhoneNumber(stringValue: phone)))
            }
        }
        if let email, !contact.emailAddresses.contains(where: { ($0.value as String).caseInsensitiveCompare(email) == .orderedSame }) {
            contact.emailAddresses.append(CNLabeledValue(label: CNLabelOther, value: email as NSString))
        }
    }

    // Ignore display separators while preserving dialing prefixes, pauses and extensions.
    fileprivate static func dialString(_ phone: String) -> String {
        phone.filter { !$0.isWhitespace && !"().-".contains($0) }
    }
}

@MainActor @Observable
final class ContactsTool {
    struct Match: Sendable {
        let id: String
        let name: String
        let phones: [String]
        let emails: [String]

        private var contactDetails: [(display: String, key: String)] {
            let numbers = phones.map { (display: $0, key: ContactChanges.dialString($0)) }
            let addresses = emails.map { (display: $0, key: $0.lowercased()) }
            return (numbers + addresses).filter { !$0.key.isEmpty }
        }

        func confirmationDetail(among matches: [String: Match]) throws -> String? {
            let namesakes = matches.values.filter { $0.id != id && $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }
            guard !namesakes.isEmpty else { return nil }

            let otherDetails = namesakes.map { Set($0.contactDetails.map(\.key)) }
            let shared = otherDetails.reduce(into: Set<String>()) { $0.formUnion($1) }
            let details = contactDetails
            if let unique = details.first(where: { !shared.contains($0.key) }) {
                return unique.display
            }
            // All individual details are shared. Show the full combination if it identifies this record.
            guard !otherDetails.contains(Set(details.map(\.key))) else {
                throw PartnerError("这些同名联系人无法通过现有的电话或邮箱区分。")
            }
            return details.isEmpty ? "—" : details.map(\.display).joined(separator: "\n")
        }
    }

    nonisolated static let name = "search_contacts"
    nonisolated static let listName = "list_contacts"
    nonisolated static let writeName = "propose_contact"
    nonisolated static let resultLimit = 10
    private static let readPreference = "contactsReadToolEnabled"
    private static let writePreference = "contactsWriteToolEnabled"

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let authorize: () async throws -> Bool
    @ObservationIgnored private let find: (String?) async throws -> [Match]
    @ObservationIgnored private let write: (ContactChanges) async throws -> Void

    var isReadEnabled: Bool {
        didSet { defaults.set(isReadEnabled, forKey: Self.readPreference) }
    }

    var isWriteEnabled: Bool {
        didSet { defaults.set(isWriteEnabled, forKey: Self.writePreference) }
    }

    convenience init(defaults: UserDefaults) {
        let database = ContactsDatabase()
        self.init(defaults: defaults, authorize: { try await database.authorize() },
                  find: { try await database.find($0) }, write: { try await database.write($0) })
    }

    init(defaults: UserDefaults, authorize: @escaping () async throws -> Bool,
         find: @escaping (String?) async throws -> [Match], write: @escaping (ContactChanges) async throws -> Void) {
        self.defaults = defaults
        self.authorize = authorize
        self.find = find
        self.write = write
        isReadEnabled = defaults.bool(forKey: Self.readPreference)
        isWriteEnabled = defaults.bool(forKey: Self.writePreference)
    }

    static var readDisabled: PartnerError { PartnerError("请先在 Partner 的设置中启用读取通讯录。") }
    static var writeDisabled: PartnerError { PartnerError("请先在 Partner 的设置中启用写入通讯录。") }

    func search(arguments: String) async throws -> [Match] {
        guard isReadEnabled else { throw Self.readDisabled }
        guard let json = (try? JSONSerialization.jsonObject(with: Data(arguments.utf8))) as? Item,
              json.count == 1, let name = json["name"] as? String,
              let name = try Self.field(name, limit: 100) else {
            throw PartnerError("请提供要查找的联系人姓名。")
        }
        return try await read(matchingName: name)
    }

    func list(arguments: String) async throws -> [Match] {
        guard isReadEnabled else { throw Self.readDisabled }
        guard let fields = (try? JSONSerialization.jsonObject(with: Data(arguments.utf8))) as? Item,
              fields.isEmpty else { throw PartnerError("工具参数无效。") }
        return try await read(matchingName: nil)
    }

    private func read(matchingName name: String?) async throws -> [Match] {
        try Task.checkCancellation()
        let authorized = try await authorize()
        try Task.checkCancellation()
        guard isReadEnabled else { throw Self.readDisabled }
        guard authorized else { throw PartnerError("请在系统设置中允许 Partner 访问通讯录，然后重试。") }
        let matches = try await find(name)
        try Task.checkCancellation()
        guard isReadEnabled else { throw Self.readDisabled }
        return matches
    }

    func propose(arguments: String, matches: [String: Match]) throws -> ActionDraft {
        guard isWriteEnabled else { throw Self.writeDisabled }
        let keys: Set<String> = ["contact_id", "given_name", "family_name", "phone", "email"]
        guard let json = (try? JSONSerialization.jsonObject(with: Data(arguments.utf8))) as? Item,
              Set(json.keys).isSubset(of: keys) else { throw PartnerError("工具参数无效。") }
        let target: Match?
        if let token = try Self.field(json["contact_id"], limit: 100) {
            guard isReadEnabled else { throw Self.readDisabled }
            guard let match = matches[token] else { throw PartnerError("请先搜索并选定要修改的联系人。") }
            target = match
        } else {
            target = nil
        }

        let givenName = try Self.field(json["given_name"], limit: 100)
        let familyName = try Self.field(json["family_name"], limit: 100)
        let phone = try Self.field(json["phone"], limit: 64)
        let email = try Self.field(json["email"], limit: 254)
        if let phone, !phone.contains(where: \.isNumber) {
            throw PartnerError("请提供有效的电话号码。")
        }
        if let email {
            let parts = email.split(separator: "@", omittingEmptySubsequences: false)
            guard parts.count == 2, parts.allSatisfy({ !$0.isEmpty }), !email.contains(where: \.isWhitespace) else {
                throw PartnerError("请提供有效的电子邮件地址。")
            }
        }
        let changes = ContactChanges(targetID: target?.id, givenName: givenName, familyName: familyName, phone: phone, email: email)
        if let target {
            guard [givenName, familyName, phone, email].contains(where: { $0 != nil }) else {
                throw PartnerError("请提供要修改的联系人信息。")
            }
            return try ActionDraft(kind: .updateContact, title: target.name, contact: changes,
                                   targetContactDetail: target.confirmationDetail(among: matches))
        }
        guard givenName != nil || familyName != nil else { throw PartnerError("请提供新联系人的姓名。") }
        let preview = CNMutableContact()
        changes.apply(to: preview)
        guard let title = CNContactFormatter.string(from: preview, style: .fullName) else {
            throw PartnerError("请提供新联系人的姓名。")
        }
        return ActionDraft(kind: .newContact, title: title, contact: changes)
    }

    func save(_ draft: ActionDraft) async throws {
        guard isWriteEnabled else { throw Self.writeDisabled }
        guard let changes = draft.contact, draft.kind == .newContact || draft.kind == .updateContact,
              (changes.targetID != nil) == (draft.kind == .updateContact) else {
            throw PartnerError("联系人信息无效。")
        }
        try Task.checkCancellation()
        let authorized = try await authorize()
        try Task.checkCancellation()
        guard isWriteEnabled else { throw Self.writeDisabled }
        guard authorized else { throw PartnerError("请在系统设置中允许 Partner 访问通讯录，然后重试。") }
        try await write(changes)
    }

    private static func field(_ value: Any?, limit: Int) throws -> String? {
        guard let value else { return nil }
        guard let value = value as? String else { throw PartnerError("工具参数无效。") }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= limit,
              !trimmed.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
            throw PartnerError("工具参数无效。")
        }
        return trimmed
    }
}

private actor ContactsDatabase {
    private let store = CNContactStore()

    func authorize() async throws -> Bool {
        let status = CNContactStore.authorizationStatus(for: .contacts)
        if status == .authorized { return true }
        #if os(iOS)
        if #available(iOS 18, *), status == .limited { return true }
        #endif
        guard status == .notDetermined else { return false }
        return try await store.requestAccess(for: .contacts)
    }

    func find(_ name: String?) throws -> [ContactsTool.Match] {
        let keys: [CNKeyDescriptor] = [
            CNContactFormatter.descriptorForRequiredKeys(for: .fullName),
            CNContactPhoneNumbersKey as CNKeyDescriptor,
            CNContactEmailAddressesKey as CNKeyDescriptor
        ]
        let request = CNContactFetchRequest(keysToFetch: keys)
        if let name { request.predicate = CNContact.predicateForContacts(matchingName: name) }
        request.sortOrder = .userDefault
        var matches: [ContactsTool.Match] = []
        try store.enumerateContacts(with: request) { contact, stop in
            if Task.isCancelled {
                stop.pointee = true
                return
            }
            matches.append(.init(id: contact.identifier,
                                 name: CNContactFormatter.string(from: contact, style: .fullName) ?? "",
                                 phones: contact.phoneNumbers.map { $0.value.stringValue },
                                 emails: contact.emailAddresses.map { $0.value as String }))
            if name != nil && matches.count > ContactsTool.resultLimit { stop.pointee = true }
        }
        return matches
    }

    func write(_ changes: ContactChanges) throws {
        try Task.checkCancellation()
        let request = CNSaveRequest()
        let contact: CNMutableContact
        if let id = changes.targetID {
            let keys = [CNContactGivenNameKey, CNContactFamilyNameKey, CNContactPhoneNumbersKey, CNContactEmailAddressesKey]
            let existing = try store.unifiedContact(withIdentifier: id, keysToFetch: keys as [CNKeyDescriptor])
            guard let mutable = existing.mutableCopy() as? CNMutableContact else {
                throw PartnerError("联系人信息无效。")
            }
            contact = mutable
        } else {
            contact = CNMutableContact()
        }

        changes.apply(to: contact)

        if changes.targetID != nil {
            request.update(contact)
        } else {
            request.add(contact, toContainerWithIdentifier: nil)
        }
        try Task.checkCancellation()
        try store.execute(request)
    }
}
