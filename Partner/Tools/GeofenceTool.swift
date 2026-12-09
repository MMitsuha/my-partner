import CoreLocation
import Foundation
import Observation
import UserNotifications

/// Watches confirmed places with region monitoring and fires a local notification
/// when the user enters or leaves. Background delivery needs Always authorization.
@MainActor @Observable
final class GeofenceTool: NSObject, @preconcurrency CLLocationManagerDelegate {
    nonisolated static let writeName = "propose_geofence"
    nonisolated static let defaultRadius = 200.0
    nonisolated static let minRadius = 100.0
    nonisolated static let maxRadius = 5000.0
    private static let preference = "geofenceToolEnabled"

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let manager = CLLocationManager()
    @ObservationIgnored private let monitor: ((Geofence) -> Void)?
    @ObservationIgnored private let stopMonitoring: ((Geofence) -> Void)?
    @ObservationIgnored private let requestPermission: (() -> Void)?
    @ObservationIgnored private let schedule: ((String, String) async throws -> Void)?
    @ObservationIgnored private let geocode: ((String) async throws -> (address: String, coordinate: CLLocationCoordinate2D))?
    @ObservationIgnored private var regions: [Geofence] = []

    var isEnabled: Bool {
        didSet {
            defaults.set(isEnabled, forKey: Self.preference)
            if isEnabled {
                (requestPermission ?? { self.manager.requestAlwaysAuthorization() })()
                regions.forEach(monitorRegion)
            } else {
                regions.forEach(stopRegion)
            }
        }
    }

    init(defaults: UserDefaults, monitor: ((Geofence) -> Void)? = nil, stopMonitoring: ((Geofence) -> Void)? = nil,
         requestPermission: (() -> Void)? = nil,
         schedule: ((String, String) async throws -> Void)? = nil,
         geocode: ((String) async throws -> (address: String, coordinate: CLLocationCoordinate2D))? = nil) {
        self.defaults = defaults
        self.monitor = monitor
        self.stopMonitoring = stopMonitoring
        self.requestPermission = requestPermission
        self.schedule = schedule
        self.geocode = geocode
        isEnabled = defaults.bool(forKey: Self.preference)
        super.init()
    }

    static var disabled: PartnerError { PartnerError("请先在 Partner 的设置中启用地理围栏提醒。") }

    /// Restores the saved fences, monitoring them again when the tool is enabled.
    func sync(_ saved: [Geofence]) {
        regions = saved
        if isEnabled { saved.forEach(monitorRegion) }
    }

    func add(_ fence: Geofence) {
        regions.append(fence)
        if isEnabled { monitorRegion(fence) }
    }

    func propose(arguments: String) async throws -> ActionDraft {
        guard isEnabled else { throw Self.disabled }
        guard let json = (try? JSONSerialization.jsonObject(with: Data(arguments.utf8))) as? Item,
              Set(json.keys).isSubset(of: ["title", "place", "name", "radius", "event"]) else {
            throw PartnerError("工具参数无效。")
        }
        guard let rawTitle = json["title"] as? String else { throw PartnerError("请提供提醒内容。") }
        let title = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title.count <= 500 else { throw PartnerError("请提供简短的提醒内容。") }
        guard let rawPlace = json["place"] as? String else {
            throw PartnerError("请提供要监测的地点名称或地址。")
        }
        let place = rawPlace.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !place.isEmpty, place.count <= 200 else {
            throw PartnerError("请提供要监测的地点名称或地址。")
        }
        let name: String
        if let rawName = json["name"] as? String {
            let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed.count <= 100 else { throw PartnerError("工具参数无效。") }
            name = trimmed
        } else { name = place }
        var radius = Self.defaultRadius
        if let rawRadius = json["radius"] {
            guard let value = rawRadius as? Double ?? (rawRadius as? Int).flatMap({ Double($0) }),
                  Self.minRadius...Self.maxRadius ~= value else {
                throw PartnerError("围栏范围需要是 100 到 5000 米之间的数字。")
            }
            radius = value
        }
        var event = GeofenceEvent.enter
        if let rawEvent = json["event"] as? String {
            guard let parsed = GeofenceEvent(rawValue: rawEvent) else { throw PartnerError("event 需要是 enter 或 exit。") }
            event = parsed
        }
        try Task.checkCancellation()
        let resolved: (address: String, coordinate: CLLocationCoordinate2D)
        if let geocode { resolved = try await geocode(place) }
        else { resolved = try await Self.forwardGeocode(place) }
        try Task.checkCancellation()
        guard isEnabled else { throw Self.disabled }
        return ActionDraft(kind: .geofence, title: title,
                           geofence: GeofenceChanges(name: name, address: resolved.address.isEmpty ? nil : resolved.address,
                                                     latitude: resolved.coordinate.latitude,
                                                     longitude: resolved.coordinate.longitude,
                                                     radius: radius, event: event))
    }

    private nonisolated static func forwardGeocode(_ query: String) async throws -> (address: String, coordinate: CLLocationCoordinate2D) {
        let geocoder = CLGeocoder()
        let mark: CLPlacemark = try await withCheckedThrowingContinuation { continuation in
            geocoder.geocodeAddressString(query) { placemarks, error in
                if let error { continuation.resume(throwing: error) }
                else if let placemarks, let first = placemarks.first { continuation.resume(returning: first) }
                else { continuation.resume(throwing: PartnerError("没有找到这个地点，请提供更具体的地址。")) }
            }
        }
        guard let location = mark.location, CLLocationCoordinate2DIsValid(location.coordinate) else {
            throw PartnerError("没有找到这个地点，请提供更具体的地址。")
        }
        let address = [mark.locality, mark.thoroughfare, mark.subThoroughfare]
            .compactMap { $0?.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined()
        return (address, location.coordinate)
    }

    private func monitorRegion(_ fence: Geofence) {
        if let monitor { monitor(fence); return }
        manager.delegate = self
        manager.startMonitoring(for: Self.region(fence))
    }

    private func stopRegion(_ fence: Geofence) {
        if let stopMonitoring { stopMonitoring(fence); return }
        manager.stopMonitoring(for: Self.region(fence))
    }

    private nonisolated static func region(_ fence: Geofence) -> CLCircularRegion {
        let region = CLCircularRegion(center: .init(latitude: fence.latitude, longitude: fence.longitude),
                                      radius: fence.radius,
                                      identifier: "partner-geofence-" + fence.id.uuidString)
        region.notifyOnEntry = fence.event == .enter
        region.notifyOnExit = fence.event == .exit
        return region
    }

    func locationManager(_ manager: CLLocationManager, didEnterRegion region: CLRegion) {
        fire(region.identifier, event: .enter)
    }

    func locationManager(_ manager: CLLocationManager, didExitRegion region: CLRegion) {
        fire(region.identifier, event: .exit)
    }

    private func fire(_ identifier: String, event: GeofenceEvent) {
        guard let fence = regions.first(where: { $0.id.uuidString == identifier.dropFirst("partner-geofence-".count) }),
              fence.event == event else { return }
        let body = event == .enter ? "到达 \(fence.name)" : "离开 \(fence.name)"
        let title = fence.title
        // A wake-up has no UI to show errors; a failed notification is best effort.
        Task { [weak self] in
            guard let self else { return }
            do { try await self.deliver(title, body) } catch { return }
        }
    }

    private func deliver(_ title: String, _ body: String) async throws {
        if let schedule { try await schedule(title, body); return }
        let center = UNUserNotificationCenter.current()
        let granted: Bool = try await withCheckedThrowingContinuation { continuation in
            center.requestAuthorization(options: [.alert, .sound]) { success, error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume(returning: success) }
            }
        }
        guard granted else { throw PartnerError("请在系统设置中允许 Partner 发送通知，然后重试。") }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            center.add(request) { error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume(returning: ()) }
            }
        }
    }
}