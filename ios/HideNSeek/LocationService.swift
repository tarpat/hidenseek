import CoreLocation

/// Wraps CoreLocation with background updates enabled.
@MainActor
final class LocationService: NSObject, @preconcurrency CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private var wantsUpdates = false
    private var askedPrecise = false
    private var fixRequest: (id: UUID, manager: CLLocationManager, result: CheckedContinuation<CLLocation?, Never>)?
    var onLocation: ((CLLocation) -> Void)?
    var onAuthChange: ((CLAuthorizationStatus) -> Void)?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
        manager.distanceFilter = 10
        manager.activityType = .fitness
        manager.pausesLocationUpdatesAutomatically = false
    }

    /// Key in `NSLocationTemporaryUsageDescriptionDictionary` (project.yml) explaining why a game needs precise location.
    static let precisePurposeKey = "HideNSeekGame"

    var status: CLAuthorizationStatus { manager.authorizationStatus }
    /// False when the player has turned Precise Location off: fixes are then off by kilometres.
    var isPrecise: Bool { manager.accuracyAuthorization == .fullAccuracy }

    /// Asks for precise location for this session. iOS only shows the prompt while the app is in the foreground,
    /// and the answer arrives through `locationManagerDidChangeAuthorization`. With `once`, only the first ask
    /// since `resetPreciseAsk()` (called when leaving a game) shows the prompt.
    func requestPrecise(once: Bool = false) {
        guard manager.authorizationStatus == .authorizedWhenInUse || manager.authorizationStatus == .authorizedAlways, !isPrecise,
            !(once && askedPrecise)
        else { return }
        askedPrecise = true
        manager.requestTemporaryFullAccuracyAuthorization(withPurposeKey: Self.precisePurposeKey)
    }

    func resetPreciseAsk() { askedPrecise = false }

    func requestPermission() {
        switch manager.authorizationStatus {
        case .notDetermined: manager.requestWhenInUseAuthorization()
        case .authorizedWhenInUse: manager.requestAlwaysAuthorization()
        default: break
        }
    }

    func start() {
        guard !wantsUpdates else { return }
        wantsUpdates = true
        // Requires the "location" background mode (set in Info.plist via project.yml).
        manager.allowsBackgroundLocationUpdates = true
        manager.showsBackgroundLocationIndicator = true
        manager.startUpdatingLocation()
    }

    /// Changes GPS accuracy only when it differs, since every change makes CoreLocation reconfigure.
    func setAccuracy(_ accuracy: CLLocationAccuracy) {
        guard manager.desiredAccuracy != accuracy else { return }
        manager.desiredAccuracy = accuracy
    }

    func stop() {
        guard wantsUpdates else { return }
        wantsUpdates = false
        manager.stopUpdatingLocation()
        manager.allowsBackgroundLocationUpdates = false
    }

    func requestFix() async -> CLLocation? {
        let id = UUID()
        return await withTaskCancellationHandler {
            guard !Task.isCancelled else { return nil }
            finishFix(nil)
            return await withCheckedContinuation { continuation in
                let fixManager = CLLocationManager()
                fixManager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
                fixRequest = (id, fixManager, continuation)
                fixManager.delegate = self
                if fixManager.authorizationStatus == .notDetermined { fixManager.requestWhenInUseAuthorization() } else { requestFixIfAuthorized(fixManager) }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                if self?.fixRequest?.id == id { self?.finishFix(nil) }
            }
        }
    }

    private func requestFixIfAuthorized(_ manager: CLLocationManager) {
        switch manager.authorizationStatus {
        case .authorizedWhenInUse, .authorizedAlways: manager.requestLocation()
        case .denied, .restricted: finishFix(nil)
        default: break
        }
    }

    private func finishFix(_ location: CLLocation?) {
        guard let request = fixRequest else { return }
        fixRequest = nil
        request.manager.delegate = nil
        request.manager.stopUpdatingLocation()
        request.result.resume(returning: location)
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        if manager === fixRequest?.manager {
            requestFixIfAuthorized(manager)
            return
        }
        guard manager === self.manager else { return }
        onAuthChange?(manager.authorizationStatus)
        let s = manager.authorizationStatus
        if s == .authorizedWhenInUse { manager.requestAlwaysAuthorization() }
        // If start() ran before permission was granted, begin updates now.
        if wantsUpdates && (s == .authorizedWhenInUse || s == .authorizedAlways) { manager.startUpdatingLocation() }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        if manager === fixRequest?.manager {
            finishFix(locations.last { $0.horizontalAccuracy >= 0 })
            return
        }
        guard manager === self.manager, wantsUpdates else { return }
        for l in locations { onLocation?(l) }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        if manager === fixRequest?.manager { finishFix(nil) }
    }
}
