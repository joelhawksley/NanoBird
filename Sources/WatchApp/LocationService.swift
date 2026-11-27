import CoreLocation
import Foundation

@MainActor
final class LocationService: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private var pending: CheckedContinuation<LocationFix, Error>?
    private var timeout: Task<Void, Never>?
    private var isTracking = false
    private(set) var latestFix: LocationFix?
    var onFix: ((LocationFix) -> Void)?
    var onFailure: ((Error) -> Void)?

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
        latestFix = nil
        isTracking = true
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
        endUpdates()
        completeRequest(.failure(CancellationError()))
        onFix = nil
        onFailure = nil
    }

    private func beginUpdates() {
        do {
            try checkAccess()
            manager.allowsBackgroundLocationUpdates = true
            manager.startUpdatingLocation()
        } catch {
            finish(.failure(error))
        }
    }

    private func finish(_ result: Result<LocationFix, Error>) {
        let wasWaiting = pending != nil
        if case .failure = result {
            endUpdates()
        }
        completeRequest(result)
        if !wasWaiting, case .failure(let error) = result { onFailure?(error) }
    }

    private func endUpdates() {
        isTracking = false
        manager.stopUpdatingLocation()
        manager.allowsBackgroundLocationUpdates = false
        latestFix = nil
    }

    private func completeRequest(_ result: Result<LocationFix, Error>) {
        timeout?.cancel()
        timeout = nil
        let continuation = pending
        pending = nil
        continuation?.resume(with: result)
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor [weak self] in
            guard let self, isTracking else { return }
            if self.manager.authorizationStatus != .notDetermined { beginUpdates() }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        let fixes = locations.map {
            LocationFix(latitude: $0.coordinate.latitude, longitude: $0.coordinate.longitude,
                        accuracy: $0.horizontalAccuracy, timestamp: $0.timestamp)
        }
        Task { @MainActor [weak self] in
            guard let self, isTracking else { return }
            for fix in fixes.reversed() {
                if fix.isUsable(at: Date()) {
                    latestFix = fix
                    onFix?(fix)
                    if pending != nil { finish(.success(fix)) }
                    return
                }
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        if let error = error as? CLError, error.code == .locationUnknown { return }
        Task { @MainActor [weak self] in
            guard let self, isTracking else { return }
            finish(.failure(error))
        }
    }
}
