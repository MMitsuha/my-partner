import CoreLocation
import XCTest
@testable import Partner

@MainActor
final class GeofenceToolTests: XCTestCase {
    func testGeofenceProposeResolvesPlaceAndValidates() async throws {
        var asked: [String] = []
        let tool = GeofenceTool(defaults: try makeDefaults(), requestPermission: {}, geocode: { place in
            asked.append(place)
            guard place == "公司" else { throw PartnerError("没有找到这个地点。") }
            return ("上海 example road 1", .init(latitude: 31.2, longitude: 121.4))
        })

        do {
            _ = try await tool.propose(arguments: #"{"title":"取快递","place":"公司"}"#)
            XCTFail("A disabled geofence proposal must fail")
        } catch { XCTAssertTrue(error is PartnerError) }
        XCTAssertTrue(asked.isEmpty)

        tool.isEnabled = true
        let draft = try await tool.propose(arguments: #"{"title":"取快递","place":"公司"}"#)
        XCTAssertEqual(draft.kind, .geofence)
        XCTAssertEqual(draft.title, "取快递")
        XCTAssertEqual(draft.geofence?.name, "公司")
        XCTAssertEqual(draft.geofence?.address, "上海 example road 1")
        XCTAssertEqual(draft.geofence?.latitude, 31.2)
        XCTAssertEqual(draft.geofence?.radius, GeofenceTool.defaultRadius)
        XCTAssertEqual(draft.geofence?.event, .enter)

        let named = try await tool.propose(arguments:
            #"{"title":"带伞","place":"公司","name":"office","radius":500,"event":"exit"}"#)
        XCTAssertEqual(named.geofence?.name, "office")
        XCTAssertEqual(named.geofence?.radius, 500)
        XCTAssertEqual(named.geofence?.event, .exit)

        for arguments in ["{}", #"{"title":"x"}"#, #"{"place":"公司"}"#, #"{"title":"x","place":"  "}"#,
                          #"{"title":"x","place":"公司","radius":50}"#,
                          #"{"title":"x","place":"公司","radius":"wide"}"#,
                          #"{"title":"x","place":"公司","event":"sideways"}"#,
                          #"{"title":"","place":"公司"}"#, #"{"title":"x","place":"公司","extra":1}"#] {
            do {
                _ = try await tool.propose(arguments: arguments)
                XCTFail("Expected invalid arguments to fail: \(arguments)")
            } catch { XCTAssertTrue(error is PartnerError) }
        }
        do {
            _ = try await tool.propose(arguments: #"{"title":"x","place":"月球"}"#)
            XCTFail("An unresolvable place must fail")
        } catch { XCTAssertTrue(error is PartnerError) }
    }

    func testToggleMonitorsSavedRegionsAndDeliversMatchingEvents() async throws {
        var monitored: [Geofence] = []
        var stopped: [Geofence] = []
        var permissions = 0
        var scheduled: [(String, String)] = []
        let tool = GeofenceTool(defaults: try makeDefaults(),
                                monitor: { monitored.append($0) },
                                stopMonitoring: { stopped.append($0) },
                                requestPermission: { permissions += 1 },
                                schedule: { title, body in scheduled.append((title, body)) },
                                geocode: { _ in ("", .init(latitude: 0, longitude: 0)) })
        let entering = Geofence(id: UUID(), title: "取快递", name: "公司", address: nil,
                                latitude: 31.2, longitude: 121.4, radius: 200, event: .enter)
        let leaving = Geofence(id: UUID(), title: "关灯", name: "家", address: nil,
                               latitude: 31.3, longitude: 121.5, radius: 300, event: .exit)

        tool.sync([entering])
        XCTAssertTrue(monitored.isEmpty)
        tool.isEnabled = true
        XCTAssertEqual(permissions, 1)
        XCTAssertEqual(monitored, [entering])
        tool.add(leaving)
        XCTAssertEqual(monitored, [entering, leaving])

        tool.isEnabled = false
        XCTAssertEqual(stopped, [entering, leaving])
        tool.isEnabled = true
        XCTAssertEqual(monitored.suffix(2), [entering, leaving])

        let manager = CLLocationManager()
        tool.locationManager(manager, didEnterRegion: Self.region(for: entering))
        tool.locationManager(manager, didExitRegion: Self.region(for: entering))
        tool.locationManager(manager, didExitRegion: Self.region(for: leaving))
        tool.locationManager(manager, didEnterRegion: CLCircularRegion(center: .init(latitude: 0, longitude: 0),
                                                                       radius: 100,
                                                                       identifier: "partner-geofence-unknown"))
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(scheduled.map(\.0), ["取快递", "关灯"])
        XCTAssertEqual(scheduled.map(\.1), ["到达 公司", "离开 家"])
    }

    private static func region(for fence: Geofence) -> CLCircularRegion {
        CLCircularRegion(center: .init(latitude: fence.latitude, longitude: fence.longitude),
                         radius: fence.radius,
                         identifier: "partner-geofence-" + fence.id.uuidString)
    }

    private func makeDefaults() throws -> UserDefaults {
        let suite = "Partner.GeofenceToolTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return defaults
    }
}