import CoreLocation
import Foundation
import Observation

@MainActor @Observable
final class LocationTool {
    struct Fix: Encodable {
        let latitude: Double
        let longitude: Double
        let horizontalAccuracy: Double
        var address: String? = nil
    }

    nonisolated static let name = "get_current_location"
    private static let preference = "locationToolEnabled"

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let read: (() async throws -> Fix)?
    @ObservationIgnored private var request: LocationRequest?

    var isEnabled: Bool {
        didSet {
            defaults.set(isEnabled, forKey: Self.preference)
            if !isEnabled { request?.finish(.failure(Self.disabled)) }
        }
    }

    init(defaults: UserDefaults, read: (() async throws -> Fix)? = nil) {
        self.defaults = defaults
        self.read = read
        isEnabled = defaults.bool(forKey: Self.preference)
    }

    static var disabled: PartnerError { PartnerError("请先在 Partner 的设置中启用读取位置。") }

    func run(arguments: String) async throws -> String {
        guard isEnabled else { throw Self.disabled }
        guard let fields = (try? JSONSerialization.jsonObject(with: Data(arguments.utf8))) as? Item,
              fields.isEmpty else { throw PartnerError("工具参数无效。") }
        try Task.checkCancellation()

        let fix: Fix
        if let read {
            fix = try await read()
        } else {
            let request = LocationRequest()
            self.request = request
            defer { self.request = nil }
            let located = try await request.locate()
            fix = await Self.reverseGeocode(located)
        }
        try Task.checkCancellation()
        guard isEnabled else { throw Self.disabled }
        return String(decoding: try JSONEncoder().encode(fix), as: UTF8.self)
    }

    /// Best effort: a failed or slow geocode simply leaves the fix without an address.
    private nonisolated static func reverseGeocode(_ fix: Fix) async -> Fix {
        await withCheckedContinuation { (continuation: CheckedContinuation<Fix, Never>) in
            let geocoder = CLGeocoder()
            geocoder.reverseGeocodeLocation(CLLocation(latitude: fix.latitude, longitude: fix.longitude)) { marks, error in
                guard error == nil, let mark = marks?.first else { continuation.resume(returning: fix); return }
                let parts = [mark.country, mark.administrativeArea, mark.locality, mark.subThoroughfare, mark.thoroughfare]
                    .compactMap { $0?.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
                continuation.resume(returning: Fix(latitude: fix.latitude, longitude: fix.longitude,
                                                   horizontalAccuracy: fix.horizontalAccuracy,
                                                   address: parts.isEmpty ? nil : parts.joined()))
            }
        }
    }
}

@MainActor
private final class LocationRequest: NSObject, @preconcurrency CLLocationManagerDelegate {
    // Core Location delivers delegate callbacks on the run loop that creates the manager.
    private let manager = CLLocationManager()
    private var continuation: CheckedContinuation<LocationTool.Fix, Error>?
    private var timeout: Task<Void, Never>?
    private var locating = false

    func locate() async throws -> LocationTool.Fix {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                self.continuation = continuation
                manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
                manager.delegate = self
                timeout = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(45)) } catch { return }
                    self?.finish(.failure(PartnerError("定位超时，请重试。")))
                }
                switch manager.authorizationStatus {
                case .notDetermined: manager.requestWhenInUseAuthorization()
                default: locationManagerDidChangeAuthorization(manager)
                }
            }
        } onCancel: {
            Task { @MainActor in self.finish(.failure(CancellationError())) }
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        guard continuation != nil else { return }
        switch manager.authorizationStatus {
        case .authorizedAlways, .authorizedWhenInUse:
            guard !locating else { return }
            locating = true
            manager.requestLocation()
        case .notDetermined:
            break
        default:
            finish(.failure(PartnerError("请在系统设置中允许 Partner 在使用期间访问位置，然后重试。")))
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last, location.horizontalAccuracy >= 0,
              CLLocationCoordinate2DIsValid(location.coordinate) else {
            finish(.failure(PartnerError("暂时无法获取当前位置，请重试。")))
            return
        }
        finish(.success(.init(latitude: location.coordinate.latitude, longitude: location.coordinate.longitude,
                              horizontalAccuracy: location.horizontalAccuracy)))
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        if (error as? CLError)?.code == .denied {
            finish(.failure(PartnerError("请在系统设置中允许 Partner 在使用期间访问位置，然后重试。")))
        } else {
            finish(.failure(PartnerError("暂时无法获取当前位置，请重试。")))
        }
    }

    func finish(_ result: Result<LocationTool.Fix, Error>) {
        guard let continuation else { return }
        self.continuation = nil
        timeout?.cancel()
        timeout = nil
        manager.delegate = nil
        if locating { manager.stopUpdatingLocation() }
        continuation.resume(with: result)
    }
}
