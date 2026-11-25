import CoreLocation
import Foundation

@MainActor
final class LocationService: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private var pending: CheckedContinuation<LocationFix, Error>?
    private var timeout: Task<Void, Never>?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
    }

    func checkAccess() throws {
        guard CLLocationManager.locationServicesEnabled(),
              manager.authorizationStatus == .authorizedWhenInUse || manager.authorizationStatus == .authorizedAlways else {
            throw BirdError.locationPermission
        }
    }

    func locate() async throws -> LocationFix {
        try Task.checkCancellation()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                pending = continuation
                timeout = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(30)) } catch { return }
                    self?.finish(.failure(BirdError.locationUnavailable))
                }
                if manager.authorizationStatus == .notDetermined {
                    manager.requestWhenInUseAuthorization()
                } else {
                    beginUpdates()
                }
            }
        } onCancel: {
            Task { @MainActor in self.cancel() }
        }
    }

    func cancel() {
        finish(.failure(CancellationError()))
    }

    private func beginUpdates() {
        do {
            try checkAccess()
            manager.startUpdatingLocation()
        } catch {
            finish(.failure(error))
        }
    }

    private func finish(_ result: Result<LocationFix, Error>) {
        manager.stopUpdatingLocation()
        timeout?.cancel()
        timeout = nil
        let continuation = pending
        pending = nil
        continuation?.resume(with: result)
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor [weak self] in
            guard let self, pending != nil else { return }
            if self.manager.authorizationStatus != .notDetermined { beginUpdates() }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        let fixes = locations.map {
            LocationFix(latitude: $0.coordinate.latitude, longitude: $0.coordinate.longitude,
                        accuracy: $0.horizontalAccuracy, timestamp: $0.timestamp)
        }
        Task { @MainActor [weak self] in
            guard let self, pending != nil else { return }
            for fix in fixes.reversed() {
                if fix.isUsable(at: Date()) {
                    finish(.success(fix))
                    return
                }
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        if let error = error as? CLError, error.code == .locationUnknown { return }
        Task { @MainActor [weak self] in self?.finish(.failure(error)) }
    }
}
