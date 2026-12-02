import Contacts
import XCTest
@testable import Partner

final class ContactToolRegressionTests: XCTestCase {
    @MainActor func testNewContactCardUsesSystemNameOrder() throws {
        let suite = "Partner.ContactToolRegressionTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let tool = ContactsTool(defaults: defaults, authorize: { true }, find: { _ in [] }, write: { _ in })
        tool.isWriteEnabled = true

        let draft = try tool.propose(arguments: #"{"given_name":"明","family_name":"王"}"#, matches: [:])
        let contact = CNMutableContact()
        contact.givenName = "明"
        contact.familyName = "王"
        XCTAssertEqual(draft.title, CNContactFormatter.string(from: contact, style: .fullName))
    }

    @MainActor func testSameNameUpdateIdentifiesTargetByExistingContactDetails() throws {
        let suite = "Partner.ContactToolRegressionTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let tool = ContactsTool(defaults: defaults, authorize: { true }, find: { _ in [] }, write: { _ in })
        tool.isReadEnabled = true
        tool.isWriteEnabled = true

        let target = ContactsTool.Match(id: "A", name: "王明", phones: ["555-0100"], emails: ["one@example.com"])
        let namesake = ContactsTool.Match(id: "B", name: "王明", phones: ["5550100"], emails: ["two@example.com"])
        let args = #"{"contact_id":"selected","given_name":"晓明"}"#
        let draft = try tool.propose(arguments: args, matches: ["selected": target, "other": namesake])
        XCTAssertEqual(draft.contact?.targetID, "A")
        let restored = try JSONDecoder().decode(ActionDraft.self, from: JSONEncoder().encode(draft))
        XCTAssertEqual(restored.targetContactDetail, "one@example.com")

        let repeated = try tool.propose(arguments: args, matches: ["selected": target, "again": target])
        XCTAssertNil(repeated.targetContactDetail)
        let identical = ContactsTool.Match(id: "C", name: "王明", phones: ["5550100"], emails: ["ONE@example.com"])
        XCTAssertThrowsError(try tool.propose(arguments: args, matches: ["selected": target, "other": identical]))

        let phoneOnly = ContactsTool.Match(id: "D", name: "王明", phones: ["5550100"], emails: [])
        let emailOnly = ContactsTool.Match(id: "E", name: "王明", phones: [], emails: ["one@example.com"])
        let combined = try tool.propose(arguments: args, matches: ["selected": target, "phone": phoneOnly, "email": emailOnly])
        XCTAssertEqual(combined.targetContactDetail, "555-0100\none@example.com")
    }

    func testUpdateKeepsOriginalNumberAndLabelWhenOnlyFormattingDiffers() throws {
        let contact = CNMutableContact()
        let original = "+1 (202) 555-0100"
        contact.phoneNumbers = [CNLabeledValue(label: CNLabelHome, value: CNPhoneNumber(stringValue: original))]

        let update = ContactChanges(targetID: contact.identifier, givenName: nil, familyName: nil,
                                    phone: "+12025550100", email: nil)
        update.apply(to: contact)
        XCTAssertEqual(contact.phoneNumbers.map { $0.value.stringValue }, [original])
        XCTAssertEqual(contact.phoneNumbers.first?.label, CNLabelHome)

        let extensionNumber = "+12025550100;42"
        let withExtension = ContactChanges(targetID: contact.identifier, givenName: nil, familyName: nil,
                                           phone: extensionNumber, email: nil)
        withExtension.apply(to: contact)
        XCTAssertEqual(contact.phoneNumbers.map { $0.value.stringValue }, [original, extensionNumber])
    }
}
