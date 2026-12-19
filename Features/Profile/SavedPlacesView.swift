import CoreLocation
import MapKit
import SwiftUI

/// Lets the user pin their private on-device Home and Office geofences using either
/// current GPS or Apple MapKit address search. Coordinates never leave the iPhone.
struct SavedPlacesView: View {
    @EnvironmentObject private var container: AppContainer
    @State private var places: [SavedPlace] = []
    @State private var isLocatingLabel: String?
    @State private var statusMessage: String?
    @State private var searchSheetTarget: PlaceSlot?

    enum PlaceSlot: String, Identifiable {
        case home
        case office

        var id: String { rawValue }
        var displayName: String { self == .home ? "Home" : "Office" }
        var defaultContext: MealContext { self == .home ? .homeCooked : .officeCafeteria }
        var defaultRadius: Double {
            self == .home ? AppConfig.Location.defaultHomeRadiusMeters : AppConfig.Location.defaultOfficeRadiusMeters
        }
    }

    var body: some View {
        List {
            Section {
                Text("Used strictly on-device to automatically detect whether a meal photo or log was taken at Home, your Office Cafeteria, or a Restaurant. Coordinates are never uploaded or synced to Git.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            placeSection(for: .home)
            placeSection(for: .office)

            if let statusMessage {
                Section {
                    Text(statusMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("Saved Places")
        .onAppear { reloadPlaces() }
        .sheet(item: $searchSheetTarget) { slot in
            PlaceSearchSheet(slot: slot) { name, coord in
                savePlace(slot: slot, name: name, coordinate: coord)
            }
        }
    }

    @ViewBuilder
    private func placeSection(for slot: PlaceSlot) -> some View {
        let existing = places.first(where: { $0.label == slot.rawValue })
        Section(slot.displayName) {
            if let place = existing {
                LabeledContent("Location", value: place.name)
                LabeledContent("Auto Context", value: place.defaultMealContext.displayName)
                Stepper(
                    "Geofence Radius: \(Int(place.radiusMeters.rounded())) m",
                    value: Binding(
                        get: { place.radiusMeters },
                        set: { newRadius in
                            var updated = place
                            updated.radiusMeters = newRadius
                            try? container.database.upsertSavedPlace(updated)
                            reloadPlaces()
                        }
                    ),
                    in: 50...400,
                    step: 25
                )
            } else {
                Text("Not configured yet.")
                    .foregroundStyle(.secondary)
            }

            Button {
                Task { await setToCurrentLocation(slot: slot) }
            } label: {
                HStack {
                    Label("Use Current GPS Location", systemImage: "location.fill")
                    Spacer()
                    if isLocatingLabel == slot.rawValue { ProgressView() }
                }
            }
            .disabled(isLocatingLabel != nil)

            Button {
                searchSheetTarget = slot
            } label: {
                Label("Search Address via Apple Maps", systemImage: "magnifyingglass")
            }

            if let place = existing {
                Button("Remove \(slot.displayName) Pin", role: .destructive) {
                    try? container.database.deleteSavedPlace(id: place.id)
                    reloadPlaces()
                    statusMessage = "Removed \(slot.displayName) pin."
                }
            }
        }
    }

    private func reloadPlaces() {
        places = (try? container.database.fetchSavedPlaces()) ?? []
    }

    private func setToCurrentLocation(slot: PlaceSlot) async {
        isLocatingLabel = slot.rawValue
        statusMessage = nil
        defer { isLocatingLabel = nil }

        guard let coord = await container.locationService.requestCurrentCoordinate() else {
            statusMessage = "Could not obtain GPS location. Check Location Services permission in iOS Settings or use Address Search."
            return
        }
        savePlace(slot: slot, name: slot.displayName, coordinate: coord)
    }

    private func savePlace(slot: PlaceSlot, name: String, coordinate: CLLocationCoordinate2D) {
        let existing = places.first(where: { $0.label == slot.rawValue })
        let place = SavedPlace(
            id: existing?.id ?? "place_\(slot.rawValue)",
            label: slot.rawValue,
            name: name,
            latitude: coordinate.latitude,
            longitude: coordinate.longitude,
            radiusMeters: existing?.radiusMeters ?? slot.defaultRadius,
            defaultMealContext: slot.defaultContext
        )
        try? container.database.upsertSavedPlace(place)
        reloadPlaces()
        statusMessage = "Saved \(slot.displayName) geofence (\(Int(place.radiusMeters)) m radius)."
    }
}

private struct PlaceSearchSheet: View {
    let slot: SavedPlacesView.PlaceSlot
    let onSelect: (String, CLLocationCoordinate2D) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var results: [MKMapItem] = []
    @State private var isSearching = false

    var body: some View {
        NavigationStack {
            List {
                if results.isEmpty && !query.isEmpty && !isSearching {
                    Text("No matches found. Try entering a street, neighborhood, or landmark.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                ForEach(results, id: \.self) { item in
                    Button {
                        let title = item.name ?? slot.displayName
                        onSelect(title, item.placemark.coordinate)
                        dismiss()
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.name ?? "Unnamed Place")
                                .foregroundStyle(.primary)
                            if let subtitle = item.placemark.title {
                                Text(subtitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Set \(slot.displayName)")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, prompt: "Search address or office building...")
            .onSubmit(of: .search) {
                Task { await runSearch() }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Search") {
                        Task { await runSearch() }
                    }
                    .disabled(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }

    private func runSearch() async {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        isSearching = true
        defer { isSearching = false }

        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = trimmed
        let search = MKLocalSearch(request: request)
        if let response = try? await search.start() {
            results = Array(response.mapItems.prefix(10))
        }
    }
}
