import CoreLocation
import Foundation
import MapKit
import Observation

/// Searches public places and points of interest with MapKit.
@MainActor @Observable
final class PlaceSearchTool {
    struct Place: Sendable {
        let name: String?
        let street: String?
        let locality: String?
        let region: String?
        let country: String?
        let phone: String?
        let latitude: Double
        let longitude: Double
    }

    nonisolated static let name = "search_places"
    nonisolated static let resultLimit = 10
    private static let preference = "placeSearchToolEnabled"
    /// How far around the center a query searches, in meters.
    nonisolated static let searchRadius: CLLocationDistance = 20_000

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let search: ((String, CLLocationCoordinate2D) async throws -> [Place])?
    @ObservationIgnored private let locate: (() async throws -> CLLocationCoordinate2D)?

    var isEnabled: Bool {
        didSet { defaults.set(isEnabled, forKey: Self.preference) }
    }

    init(defaults: UserDefaults,
         search: ((String, CLLocationCoordinate2D) async throws -> [Place])? = nil,
         locate: (() async throws -> CLLocationCoordinate2D)? = nil) {
        self.defaults = defaults
        self.search = search
        self.locate = locate
        isEnabled = defaults.bool(forKey: Self.preference)
    }

    static var disabled: PartnerError { PartnerError("请先在 Partner 的设置中启用地点搜索。") }

    func run(arguments: String) async throws -> String {
        guard isEnabled else { throw Self.disabled }
        try Task.checkCancellation()
        guard let json = (try? JSONSerialization.jsonObject(with: Data(arguments.utf8))) as? Item,
              Set(json.keys).isSubset(of: ["query", "center"]),
              let query = try Self.field(json["query"], limit: 100) else {
            throw PartnerError("请提供要搜索的地点名称或关键词。")
        }
        let center = try Self.center(json["center"])
        let target: CLLocationCoordinate2D
        if let center { target = center }
        else if let locate { target = try await locate() }
        else { target = try await OneShotLocator().fix() }
        try Task.checkCancellation()
        guard isEnabled else { throw Self.disabled }

        let found: [Place]
        if let search { found = try await search(query, target) }
        else { found = try await Self.localSearch(query: query, near: target) }
        let places = Array(found.prefix(Self.resultLimit))
        let payload: Item = [
            "places": places.map {
                ["name": $0.name as Any? ?? NSNull(), "street": $0.street as Any? ?? NSNull(),
                 "locality": $0.locality as Any? ?? NSNull(), "region": $0.region as Any? ?? NSNull(),
                 "country": $0.country as Any? ?? NSNull(), "phone": $0.phone as Any? ?? NSNull(),
                 "latitude": $0.latitude, "longitude": $0.longitude] as Item
            },
            "truncated": found.count > Self.resultLimit
        ]
        return String(decoding: try JSONSerialization.data(withJSONObject: payload), as: UTF8.self)
    }

    nonisolated static func center(_ value: Any?) throws -> CLLocationCoordinate2D? {
        guard let value else { return nil }
        guard let raw = value as? String else { throw PartnerError("工具参数无效。") }
        let parts = raw.split(separator: ",", omittingEmptySubsequences: false).map { String($0).trimmingCharacters(in: .whitespaces) }
        guard parts.count == 2, let latitude = Double(parts[0]), let longitude = Double(parts[1]),
              (-90...90).contains(latitude), (-180...180).contains(longitude) else {
            throw PartnerError("center 需要是「纬度,经度」形式的坐标。")
        }
        return CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }

    private nonisolated static func field(_ value: Any?, limit: Int) throws -> String? {
        guard let value = value as? String else { throw PartnerError("工具参数无效。") }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= limit else { throw PartnerError("工具参数无效。") }
        return trimmed
    }

    private nonisolated static func localSearch(query: String, near center: CLLocationCoordinate2D) async throws -> [Place] {
        let region = MKCoordinateRegion(center: center, latitudinalMeters: searchRadius, longitudinalMeters: searchRadius)
        let request = MKLocalSearch.Request(naturalLanguageQuery: query, region: region)
        let search = MKLocalSearch(request: request)
        let response: MKLocalSearch.Response = try await withCheckedThrowingContinuation { continuation in
            search.start { response, error in
                if let error { continuation.resume(throwing: error) }
                else if let response { continuation.resume(returning: response) }
                else { continuation.resume(throwing: PartnerError("地点搜索没有返回结果，请重试。")) }
            }
        }
        return response.mapItems.compactMap { item in
            let placemark = item.placemark
            guard let coordinate = placemark.location?.coordinate, CLLocationCoordinate2DIsValid(coordinate) else { return nil }
            let street = [placemark.subThoroughfare, placemark.thoroughfare].compactMap { $0 }.joined(separator: " ")
            return Place(name: item.name, street: street.isEmpty ? nil : street,
                         locality: placemark.locality, region: placemark.administrativeArea, country: placemark.country,
                         phone: item.phoneNumber,
                         latitude: coordinate.latitude, longitude: coordinate.longitude)
        }
    }
}