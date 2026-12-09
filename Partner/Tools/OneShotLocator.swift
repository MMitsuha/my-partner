import CoreLocation
import Foundation

/// A single "when in use" location fix, shared by the place and weather tools.
@MainActor
final class OneShotLocator: NSObject, @preconcurrency CLLocationManagerDelegate {
    // Core Location delivers delegate callbacks on the run loop that creates the manager.
    private let manager = CLLocationManager()
    private var continuation: CheckedContinuation<CLLocationCoordinate2D, Error>?
    private var timeout: Task<Void, Never>?
    private var requesting = false

    func fix() async throws -> CLLocationCoordinate2D {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                self.continuation = continuation
                manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
                manager.delegate = self
                timeout = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(30)) } catch { return }
                    self?.finish(.failure(PartnerError("定位超时，请重试。")))
                }
                switch manager.authorizationStatus {
                case .notDetermined: manager.requestWhenInUseAuthorization()
                case .authorizedWhenInUse, .authorizedAlways: begin()
                default: finish(.failure(Self.denied))
                }
            }
        } onCancel: {
            Task { @MainActor in self.finish(.failure(CancellationError())) }
        }
    }

    private func begin() {
        guard continuation != nil, !requesting else { return }
        requesting = true
        manager.requestLocation()
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        switch manager.authorizationStatus {
        case .authorizedWhenInUse, .authorizedAlways: begin()
        case .notDetermined: break
        default: finish(.failure(Self.denied))
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last, location.horizontalAccuracy >= 0,
              CLLocationCoordinate2DIsValid(location.coordinate) else {
            finish(.failure(PartnerError("暂时无法获取当前位置，请重试。")))
            return
        }
        finish(.success(location.coordinate))
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        if (error as? CLError)?.code == .denied { finish(.failure(Self.denied)) }
        else { finish(.failure(PartnerError("暂时无法获取当前位置，请重试。"))) }
    }

    private static var denied: PartnerError {
        PartnerError("请在系统设置中允许 Partner 在使用期间访问位置，或提供具体坐标。")
    }

    private func finish(_ result: Result<CLLocationCoordinate2D, Error>) {
        guard let continuation else { return }
        self.continuation = nil
        timeout?.cancel()
        timeout = nil
        manager.delegate = nil
        continuation.resume(with: result)
    }
}