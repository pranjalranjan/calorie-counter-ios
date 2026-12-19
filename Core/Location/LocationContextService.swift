import CoreLocation
import Foundation
import MapKit

public enum LocationResolutionSource: String, Codable, Sendable {
    case savedPlace = "saved_place"
    case photoExifPOI = "photo_exif_poi"
    case liveGPSPOI = "live_gps_poi"
    case profileDefault = "profile_default"
}

public struct ResolvedMealLocation: Equatable, Sendable {
    public var mealContext: MealContext
    public var countryCode: String
    public var venueName: String?
    public var placeLabel: String?
    public var capturedAt: Date
    public var source: LocationResolutionSource

    public init(
        mealContext: MealContext,
        countryCode: String = AppConfig.Defaults.country,
        venueName: String? = nil,
        placeLabel: String? = nil,
        capturedAt: Date = Date(),
        source: LocationResolutionSource = .profileDefault
    ) {
        self.mealContext = mealContext
        self.countryCode = countryCode
        self.venueName = venueName
        self.placeLabel = placeLabel
        self.capturedAt = capturedAt
        self.source = source
    }
}

public struct NearbyPlaceResult: Equatable, Sendable {
    public let name: String
    public let categoryLabel: String?
    public let distanceMeters: Double

    public init(name: String, categoryLabel: String? = nil, distanceMeters: Double) {
        self.name = name
        self.categoryLabel = categoryLabel
        self.distanceMeters = distanceMeters
    }
}

public protocol ReverseGeocodeProviding: Sendable {
    func resolveCountryCode(for coordinate: CLLocationCoordinate2D) async -> String?
    func findNearestFoodVenue(near coordinate: CLLocationCoordinate2D, radiusMeters: Double) async -> NearbyPlaceResult?
}

/// Default Apple MapKit + CLGeocoder implementation ($0 free on iOS).
public final class AppleMapKitPlaceProvider: ReverseGeocodeProviding, @unchecked Sendable {
    public init() {}

    public func resolveCountryCode(for coordinate: CLLocationCoordinate2D) async -> String? {
        let geocoder = CLGeocoder()
        let location = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        let placemarks = try? await geocoder.reverseGeocodeLocation(location)
        return placemarks?.first?.isoCountryCode?.uppercased()
    }

    public func findNearestFoodVenue(near coordinate: CLLocationCoordinate2D, radiusMeters: Double) async -> NearbyPlaceResult? {
        let request = MKLocalPointsOfInterestRequest(center: coordinate, radius: radiusMeters)
        request.pointOfInterestFilter = MKPointOfInterestFilter(including: [
            .restaurant,
            .cafe,
            .bakery,
            .foodMarket
        ])
        let search = MKLocalSearch(request: request)
        guard let response = try? await search.start() else { return nil }

        let origin = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        let ranked: [NearbyPlaceResult] = response.mapItems.compactMap { item in
            guard let name = item.name, !name.isEmpty else { return nil }
            let itemCoord = item.placemark.coordinate
            let dist = origin.distance(from: CLLocation(latitude: itemCoord.latitude, longitude: itemCoord.longitude))
            guard dist <= radiusMeters else { return nil }
            return NearbyPlaceResult(
                name: name,
                categoryLabel: item.pointOfInterestCategory?.rawValue,
                distanceMeters: dist
            )
        }
        return ranked.min(by: { $0.distanceMeters < $1.distanceMeters })
    }
}

/// Automatically infers `Home-cooked`, `Office Cafeteria`, or `Restaurant` + Country (`CH`/`IN`/etc.)
/// using photo EXIF GPS first (so photos logged later still match where you ate), then live CoreLocation,
/// then saved on-device Home/Office geofences, and finally Apple MapKit POI lookup when outside saved places.
public final class LocationContextService: NSObject, CLLocationManagerDelegate, @unchecked Sendable {
    private let placeProvider: ReverseGeocodeProviding
    private let lock = NSLock()
    private var locationManager: CLLocationManager?
    private var pendingContinuation: CheckedContinuation<CLLocationCoordinate2D?, Never>?

    public init(placeProvider: ReverseGeocodeProviding = AppleMapKitPlaceProvider()) {
        self.placeProvider = placeProvider
        super.init()
    }

    /// Pure deterministic geofence matcher: checks if `coordinate` falls inside any saved Home/Office radius.
    public static func matchSavedPlace(
        coordinate: CLLocationCoordinate2D,
        savedPlaces: [SavedPlace]
    ) -> SavedPlace? {
        let target = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        var bestMatch: (place: SavedPlace, distance: Double)?
        for place in savedPlaces {
            let pin = CLLocation(latitude: place.latitude, longitude: place.longitude)
            let dist = target.distance(from: pin)
            if dist <= place.radiusMeters {
                if bestMatch == nil || dist < bestMatch!.distance {
                    bestMatch = (place, dist)
                }
            }
        }
        return bestMatch?.place
    }

    /// Resolves location context for a meal using:
    ///   1. Photo EXIF GPS coordinate & capture timestamp (if present)
    ///   2. Live device GPS (if authorized and EXIF has no GPS)
    ///   3. Saved Home/Office geofences -> MapKit Restaurant/Café POI -> Profile default fallback
    public func resolveContext(
        forPhotoData photoData: Data?,
        fallbackCountry: String = AppConfig.Defaults.country,
        savedPlaces: [SavedPlace],
        useLiveGPSIfNoEXIF: Bool = true
    ) async -> ResolvedMealLocation {
        let metadata = photoData.map { PhotoMetadataExtractor.extractMetadata(from: $0) }
        let capturedAt = metadata?.capturedAt ?? Date()

        var resolvedCoordinate: CLLocationCoordinate2D? = metadata?.coordinate
        let fromEXIF = (resolvedCoordinate != nil)

        if resolvedCoordinate == nil && useLiveGPSIfNoEXIF {
            resolvedCoordinate = await requestCurrentCoordinate()
        }

        guard let coordinate = resolvedCoordinate else {
            return ResolvedMealLocation(
                mealContext: .homeCooked,
                countryCode: fallbackCountry.uppercased(),
                venueName: nil,
                placeLabel: nil,
                capturedAt: capturedAt,
                source: .profileDefault
            )
        }

        return await resolveContext(
            forCoordinate: coordinate,
            capturedAt: capturedAt,
            fromEXIF: fromEXIF,
            fallbackCountry: fallbackCountry,
            savedPlaces: savedPlaces
        )
    }

    /// Testable coordinate-based resolver (decoupled from hardware GPS).
    public func resolveContext(
        forCoordinate coordinate: CLLocationCoordinate2D,
        capturedAt: Date = Date(),
        fromEXIF: Bool = false,
        fallbackCountry: String = AppConfig.Defaults.country,
        savedPlaces: [SavedPlace]
    ) async -> ResolvedMealLocation {
        let country = await placeProvider.resolveCountryCode(for: coordinate) ?? fallbackCountry.uppercased()

        if let matchedPlace = Self.matchSavedPlace(coordinate: coordinate, savedPlaces: savedPlaces) {
            return ResolvedMealLocation(
                mealContext: matchedPlace.defaultMealContext,
                countryCode: country,
                venueName: matchedPlace.defaultMealContext == .officeCafeteria ? matchedPlace.name : nil,
                placeLabel: matchedPlace.name,
                capturedAt: capturedAt,
                source: .savedPlace
            )
        }

        let nearbyVenue = await placeProvider.findNearestFoodVenue(
            near: coordinate,
            radiusMeters: AppConfig.Location.poiSearchRadiusMeters
        )
        return ResolvedMealLocation(
            mealContext: .restaurant,
            countryCode: country,
            venueName: nearbyVenue?.name,
            placeLabel: nearbyVenue?.name ?? "Outside Home & Office",
            capturedAt: capturedAt,
            source: fromEXIF ? .photoExifPOI : .liveGPSPOI
        )
    }

    /// Requests a single on-device GPS coordinate with a bounded timeout; returns nil if denied or timed out.
    public func requestCurrentCoordinate() async -> CLLocationCoordinate2D? {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { [weak self] in
                guard let self else {
                    continuation.resume(returning: nil)
                    return
                }
                let manager = self.locationManager ?? CLLocationManager()
                manager.delegate = self
                manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
                self.locationManager = manager

                let status = manager.authorizationStatus
                if status == .denied || status == .restricted {
                    continuation.resume(returning: nil)
                    return
                }

                self.lock.lock()
                if let existing = self.pendingContinuation {
                    existing.resume(returning: nil)
                }
                self.pendingContinuation = continuation
                self.lock.unlock()

                if status == .notDetermined {
                    manager.requestWhenInUseAuthorization()
                } else {
                    manager.requestLocation()
                }

                DispatchQueue.main.asyncAfter(deadline: .now() + AppConfig.Location.gpsTimeoutSeconds) { [weak self] in
                    self?.completePending(with: nil)
                }
            }
        }
    }

    private func completePending(with coordinate: CLLocationCoordinate2D?) {
        lock.lock()
        let cont = pendingContinuation
        pendingContinuation = nil
        lock.unlock()
        cont?.resume(returning: coordinate)
    }

    // MARK: - CLLocationManagerDelegate

    public func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        if status == .authorizedWhenInUse || status == .authorizedAlways {
            lock.lock()
            let hasPending = (pendingContinuation != nil)
            lock.unlock()
            if hasPending {
                manager.requestLocation()
            }
        } else if status == .denied || status == .restricted {
            completePending(with: nil)
        }
    }

    public func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        completePending(with: locations.last?.coordinate)
    }

    public func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        completePending(with: nil)
    }
}
