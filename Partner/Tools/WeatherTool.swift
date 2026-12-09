import CoreLocation
import Foundation
import Observation
import WeatherKit

/// Reads current conditions and a short daily forecast with WeatherKit.
@MainActor @Observable
final class WeatherTool {
    struct Day: Sendable {
        let date: String
        let high: Double
        let low: Double
        let condition: String
        let precipitationChance: Double
    }

    struct Report: Sendable {
        let placeName: String
        let temperature: Double
        let apparent: Double
        let condition: String
        let humidityPercent: Int
        let days: [Day]
    }

    nonisolated static let name = "get_weather"
    nonisolated static let forecastDays = 3
    private static let preference = "weatherToolEnabled"

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let load: ((String?, CLLocationCoordinate2D?) async throws -> Report)?

    var isEnabled: Bool {
        didSet { defaults.set(isEnabled, forKey: Self.preference) }
    }

    init(defaults: UserDefaults, load: ((String?, CLLocationCoordinate2D?) async throws -> Report)? = nil) {
        self.defaults = defaults
        self.load = load
        isEnabled = defaults.bool(forKey: Self.preference)
    }

    static var disabled: PartnerError { PartnerError("请先在 Partner 的设置中启用天气查询。") }

    func run(arguments: String) async throws -> String {
        guard isEnabled else { throw Self.disabled }
        try Task.checkCancellation()
        guard let json = (try? JSONSerialization.jsonObject(with: Data(arguments.utf8))) as? Item,
              Set(json.keys).isSubset(of: ["place", "center"]) else {
            throw PartnerError("工具参数无效。")
        }
        let place = try Self.field(json["place"], limit: 100)
        let center = try PlaceSearchTool.center(json["center"])
        guard place != nil || center != nil else { throw PartnerError("请提供地点名称或「纬度,经度」形式的坐标。") }
        guard isEnabled else { throw Self.disabled }

        let report: Report
        if let load { report = try await load(place, center) }
        else { report = try await Self.resolve(place: place, center: center) }
        try Task.checkCancellation()
        guard isEnabled else { throw Self.disabled }

        let payload: Item = [
            "place": report.placeName,
            "attribution": "Apple WeatherKit",
            "current": ["temperatureC": report.temperature, "apparentC": report.apparent,
                        "condition": report.condition, "humidityPercent": report.humidityPercent] as Item,
            "daily": report.days.map {
                ["date": $0.date, "highC": $0.high, "lowC": $0.low,
                 "condition": $0.condition, "precipitationChance": $0.precipitationChance] as Item
            }
        ]
        return String(decoding: try JSONSerialization.data(withJSONObject: payload), as: UTF8.self)
    }

    private static func resolve(place: String?, center: CLLocationCoordinate2D?) async throws -> Report {
        let coordinate: CLLocationCoordinate2D
        let placeName: String
        if let center {
            coordinate = center
            placeName = place ?? "当前位置"
        } else if let place {
            let resolved = try await forwardGeocode(place)
            coordinate = resolved.coordinate
            placeName = resolved.name
        } else {
            coordinate = try await OneShotLocator().fix()
            placeName = "当前位置"
        }
        let weather: WeatherKit.Weather
        do {
            weather = try await WeatherService.shared.weather(
                for: CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude))
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw PartnerError("天气服务暂时不可用，请稍后重试。")
        }
        let current = weather.currentWeather
        let days = weather.dailyForecast.prefix(forecastDays).map { day in
            Day(date: String(ISO8601DateFormatter().string(from: day.date).prefix(10)),
                high: celsius(day.highTemperature), low: celsius(day.lowTemperature),
                condition: day.condition.rawValue,
                precipitationChance: (day.precipitationChance * 100).rounded() / 100)
        }
        return Report(placeName: placeName, temperature: celsius(current.temperature),
                      apparent: celsius(current.apparentTemperature), condition: current.condition.rawValue,
                      humidityPercent: Int((current.humidity * 100).rounded()), days: Array(days))
    }

    private static func celsius(_ temperature: Measurement<UnitTemperature>) -> Double {
        (temperature.converted(to: .celsius).value * 10).rounded() / 10
    }

    private static func forwardGeocode(_ query: String) async throws -> (name: String, coordinate: CLLocationCoordinate2D) {
        let geocoder = CLGeocoder()
        let placemarks: [CLPlacemark] = try await withCheckedThrowingContinuation { continuation in
            geocoder.geocodeAddressString(query) { placemarks, error in
                if let error { continuation.resume(throwing: error) }
                else if let placemarks, let first = placemarks.first { continuation.resume(returning: [first]) }
                else { continuation.resume(throwing: PartnerError("没有找到「\(query)」这个地点，请换个说法重试。")) }
            }
        }
        guard let mark = placemarks.first, let location = mark.location,
              CLLocationCoordinate2DIsValid(location.coordinate) else {
            throw PartnerError("没有找到「\(query)」这个地点，请换个说法重试。")
        }
        let name = [mark.locality, mark.administrativeArea, mark.country].compactMap { $0 }.first ?? query
        return (name, location.coordinate)
    }

    private nonisolated static func field(_ value: Any?, limit: Int) throws -> String? {
        guard let value else { return nil }
        guard let value = value as? String else { throw PartnerError("工具参数无效。") }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= limit else { throw PartnerError("工具参数无效。") }
        return trimmed
    }
}