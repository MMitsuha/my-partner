import CoreLocation
import XCTest
@testable import Partner

@MainActor
final class DiscoveryToolTests: XCTestCase {
    func testPlaceSearchReturnsCappedPlacesAndLocatesWhenCenterIsMissing() async throws {
        let defaults = try makeDefaults()
        var asked: [(query: String, latitude: Double, longitude: Double)] = []
        let tool = PlaceSearchTool(defaults: defaults, search: { query, center in
            asked.append((query, center.latitude, center.longitude))
            return (1...12).map { index in
                .init(name: "Place \(index)", street: index == 1 ? "1 Example Road" : nil,
                      locality: "Shanghai", region: nil, country: "China", phone: nil,
                      latitude: 31.23, longitude: 121.47)
            }
        }, locate: { .init(latitude: 31.20, longitude: 121.40) })

        XCTAssertFalse(tool.isEnabled)
        do {
            _ = try await tool.run(arguments: #"{"query":"coffee"}"#)
            XCTFail("A disabled search must fail")
        } catch { XCTAssertTrue(error is PartnerError) }

        tool.isEnabled = true
        let locatedResult = try await tool.run(arguments: #"{"query":"coffee"}"#)
        let located = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(locatedResult.utf8)) as? Item)
        let places = try XCTUnwrap(located["places"] as? [Item])
        XCTAssertEqual(places.count, PlaceSearchTool.resultLimit)
        XCTAssertEqual(places.first?["name"] as? String, "Place 1")
        XCTAssertEqual(places.first?["street"] as? String, "1 Example Road")
        XCTAssertTrue(places.last?["street"] is NSNull)
        XCTAssertEqual(located["truncated"] as? Bool, true)
        XCTAssertEqual(asked.last?.query, "coffee")
        XCTAssertEqual(asked.last?.latitude, 31.20)

        _ = try await tool.run(arguments: #"{"query":"tea","center":"31.23, 121.47"}"#)
        XCTAssertEqual(asked.last?.latitude, 31.23)
        XCTAssertEqual(asked.last?.longitude, 121.47)

        for arguments in ["{}", #"{"query":"coffee","center":"north"}"#, #"{"query":5}"#,
                          #"{"query":"coffee","extra":1}"#] {
            do {
                _ = try await tool.run(arguments: arguments)
                XCTFail("Expected invalid arguments to fail: \(arguments)")
            } catch { XCTAssertTrue(error is PartnerError) }
        }
    }

    func testWeatherReportsCurrentAndDailySummary() async throws {
        let tool = WeatherTool(defaults: try makeDefaults(), load: { place, center in
            XCTAssertEqual(place, "上海")
            XCTAssertNil(center)
            return .init(placeName: place ?? "当前位置", temperature: 12.3, apparent: 10.1,
                         condition: "clear", humidityPercent: 60,
                         days: [.init(date: "2026-12-09", high: 15, low: 8, condition: "clear",
                                      precipitationChance: 0.2)])
        })
        do {
            _ = try await tool.run(arguments: #"{"place":"上海"}"#)
            XCTFail("A disabled weather read must fail")
        } catch { XCTAssertTrue(error is PartnerError) }

        tool.isEnabled = true
        let weatherResult = try await tool.run(arguments: #"{"place":"上海"}"#)
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(weatherResult.utf8)) as? Item)
        XCTAssertEqual(payload["place"] as? String, "上海")
        XCTAssertEqual(payload["attribution"] as? String, "Apple WeatherKit")
        let current = try XCTUnwrap(payload["current"] as? Item)
        XCTAssertEqual(current["temperatureC"] as? Double, 12.3)
        XCTAssertEqual(current["apparentC"] as? Double, 10.1)
        XCTAssertEqual(current["condition"] as? String, "clear")
        XCTAssertEqual(current["humidityPercent"] as? Int, 60)
        let daily = try XCTUnwrap(payload["daily"] as? [Item])
        XCTAssertEqual(daily.first?["date"] as? String, "2026-12-09")
        XCTAssertEqual(daily.first?["highC"] as? Double, 15)
        XCTAssertEqual(daily.first?["precipitationChance"] as? Double, 0.2)

        for arguments in ["{}", #"{"place":"","center":"31.23,121.47"}"#, #"{"center":"31.23"}"#,
                          #"{"place":"上海","extra":1}"#] {
            do {
                _ = try await tool.run(arguments: arguments)
                XCTFail("Expected invalid arguments to fail: \(arguments)")
            } catch { XCTAssertTrue(error is PartnerError) }
        }
    }

    func testLocationFixCarriesTheBestEffortAddress() async throws {
        let defaults = try makeDefaults()
        let located = LocationTool(defaults: defaults) {
            .init(latitude: 31.23, longitude: 121.47, horizontalAccuracy: 250, address: "中国上海市")
        }
        located.isEnabled = true
        let fixResult = try await located.run(arguments: "{}")
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(fixResult.utf8)) as? Item)
        XCTAssertEqual(payload["latitude"] as? Double, 31.23)
        XCTAssertEqual(payload["address"] as? String, "中国上海市")

        let bare = LocationTool(defaults: defaults) {
            .init(latitude: 1, longitude: 2, horizontalAccuracy: 3)
        }
        bare.isEnabled = true
        let bareResult = try await bare.run(arguments: "{}")
        let missing = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(bareResult.utf8)) as? Item)
        XCTAssertNil(missing["address"])
    }

    func testHealthSummariesShapePerMetricAndValidateInput() async throws {
        let tool = HealthTool(defaults: try makeDefaults(), summary: { metric, days in
            switch metric {
            case "steps":
                return .init(metric: metric, days: [.init(date: "2026-12-09", value: 8432)],
                             total: 8432, workouts: [])
            case "sleep":
                return .init(metric: metric, days: [.init(date: "2026-12-09", value: 7.5)],
                             total: nil, workouts: [])
            default:
                XCTAssertEqual(days, 14)
                return .init(metric: metric, days: [], total: nil,
                             workouts: [.init(type: "running", start: "2026-12-09T07:00:00Z",
                                              end: "2026-12-09T07:42:00Z", minutes: 42.5)])
            }
        })
        do {
            _ = try await tool.run(arguments: #"{"metric":"steps"}"#)
            XCTFail("A disabled health read must fail")
        } catch { XCTAssertTrue(error is PartnerError) }

        tool.isEnabled = true
        let stepsResult = try await tool.run(arguments: #"{"metric":"steps"}"#)
        let steps = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(stepsResult.utf8)) as? Item)
        XCTAssertEqual(steps["total"] as? Double, 8432)
        let rows = try XCTUnwrap(steps["days"] as? [Item])
        XCTAssertEqual(rows.first?["value"] as? Double, 8432)
        XCTAssertEqual(rows.first?["date"] as? String, "2026-12-09")

        let workoutResult = try await tool.run(arguments: #"{"metric":"workouts","days":14}"#)
        let workouts = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(workoutResult.utf8)) as? Item)
        let items = try XCTUnwrap(workouts["workouts"] as? [Item])
        XCTAssertEqual(items.first?["type"] as? String, "running")
        XCTAssertEqual(items.first?["minutes"] as? Double, 42.5)

        for arguments in [#"{"metric":"mood"}"#, #"{"metric":"steps","days":"99"}"#,
                          #"{"metric":"steps","days":0}"#, #"{"metric":"steps","extra":1}"#] {
            do {
                _ = try await tool.run(arguments: arguments)
                XCTFail("Expected invalid arguments to fail: \(arguments)")
            } catch { XCTAssertTrue(error is PartnerError) }
        }
    }

    func testCenterParsingIsSharedAndStrict() throws {
        XCTAssertNil(try PlaceSearchTool.center(nil))
        let parsed = try PlaceSearchTool.center("31.23,121.47")
        XCTAssertEqual(parsed?.latitude, 31.23)
        XCTAssertEqual(parsed?.longitude, 121.47)
        XCTAssertThrowsError(try PlaceSearchTool.center("31.23"))
        XCTAssertThrowsError(try PlaceSearchTool.center("north"))
    }

    private func makeDefaults() throws -> UserDefaults {
        let suite = "Partner.DiscoveryToolTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return defaults
    }
}