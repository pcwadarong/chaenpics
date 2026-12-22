import MapKit
import Observation
import SwiftUI

/// 집 위치를 고르는 순서. 검색해서 지도를 옮기거나 지도를 직접 움직이고, 가운데를 집으로 정한다.
@MainActor @Observable
final class HomeLocationForm: Identifiable {
    struct Place: Identifiable, Hashable {
        let id = UUID()
        let title: String
        let subtitle: String?
        let coordinate: Coordinate
    }

    var query = "" {
        didSet { searchMessage = nil }
    }
    /// 지도 가운데. 지도를 다 움직였을 때만 바뀐다.
    var center: Coordinate
    private(set) var results: [Place] = []
    private(set) var isSearching = false
    private(set) var isSaving = false
    private(set) var searchMessage: String?
    /// 검색 결과를 눌러 옮긴 자리. 지도를 다시 움직이면 지운다.
    private(set) var picked: Place?

    private let lookup: any PlaceLookup
    /// 찾을 말과 지금 지도 가운데. 가운데 가까운 곳이 먼저 나온다.
    private let search: (String, Coordinate) async throws -> [Place]

    /// 처음 열 때 지도가 보여 줄 곳. 집이 없으면 한국 전체다.
    let initialRegion: MKCoordinateRegion

    init(
        home: HomeLocation?, lookup: any PlaceLookup = AppleGeocoder(),
        search: @escaping (String, Coordinate) async throws -> [Place] = HomeLocationForm.appleSearch
    ) {
        self.lookup = lookup
        self.search = search
        let start = home?.coordinate ?? Coordinate(lat: 36.4, lng: 127.9)
        center = start
        initialRegion = MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: start.lat, longitude: start.lng),
            span: home == nil ? MKCoordinateSpan(latitudeDelta: 5, longitudeDelta: 5)
                : MKCoordinateSpan(latitudeDelta: 0.02, longitudeDelta: 0.02)
        )
    }

    var canSearch: Bool { !isSearching && !isSaving && !query.trimmingCharacters(in: .whitespaces).isEmpty }

    func runSearch() async {
        guard canSearch else { return }
        isSearching = true
        defer { isSearching = false }
        do {
            results = Array(try await search(query.trimmingCharacters(in: .whitespaces), center).prefix(5))
            searchMessage = results.isEmpty ? "찾는 곳이 없어요" : nil
        } catch is CancellationError {
        } catch {
            results = []
            searchMessage = "찾지 못했어요. 인터넷 연결을 확인해 주세요"
        }
    }

    func pick(_ place: Place) {
        picked = place
        center = place.coordinate
        results = []
    }

    /// 지도를 손으로 움직였을 때. 검색 결과로 옮긴 자리와 다르면 그 이름을 쓰지 않는다.
    func moved(to coordinate: Coordinate) {
        center = coordinate
        if let picked, picked.coordinate.distance(to: coordinate) > 50 { self.picked = nil }
    }

    /// 지도 가운데를 집으로 만든다. 이름은 사진의 긴 장소 이름처럼 주소로 짓고, 주소를 받지 못하면 검색한 이름이나 "고른 위치"다.
    /// 이름을 못 지어도 위치는 정한다. 추천에 쓰는 건 좌표라서다.
    func makeHome() async -> HomeLocation {
        isSaving = true
        defer { isSaving = false }
        let coordinate = center
        let address = try? await lookup.address(at: coordinate)
        let name = address.flatMap(PlaceNames.init)?.detail ?? picked?.title ?? "고른 위치"
        return HomeLocation(coordinate: coordinate, name: name)
    }

    /// 애플 지도 검색. 앱의 위치 권한은 쓰지 않는다.
    /// 범위를 주지 않으면 기기 지역 근처를 먼저 찾아 엉뚱한 나라가 나와서, 지금 지도 가운데 둘레를 먼저 찾게 한다.
    nonisolated static func appleSearch(_ query: String, near center: Coordinate) async throws -> [Place] {
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = query
        request.region = MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: center.lat, longitude: center.lng),
            span: MKCoordinateSpan(latitudeDelta: 5, longitudeDelta: 5)
        )
        let response = try await MKLocalSearch(request: request).start()
        return response.mapItems.map { item in
            let coordinate = item.placemark.coordinate
            return Place(
                title: item.name ?? query, subtitle: item.placemark.title,
                coordinate: Coordinate(lat: coordinate.latitude, lng: coordinate.longitude)
            )
        }
    }
}

/// 집 위치를 고르는 시트. 검색 칸, 지도, 정하기 버튼 순서다.
struct HomeLocationSheet: View {
    @State var form: HomeLocationForm
    let save: (HomeLocation) -> Void

    @State private var position: MapCameraPosition
    @Environment(\.dismiss) private var dismiss

    init(form: HomeLocationForm, save: @escaping (HomeLocation) -> Void) {
        _form = State(initialValue: form)
        self.save = save
        _position = State(initialValue: .region(form.initialRegion))
    }

    var body: some View {
        SheetScaffold(title: "집 위치", isCloseDisabled: form.isSaving) {
            Text("집에서 멀리 며칠 찍은 사진에 여행 폴더를 추천할 때만 써요. 이 폰에만 저장하고 우리 서버로는 보내지 않아요. 장소 검색과 주소 찾기에는 Apple 지도 서비스를 써요")
                .font(Theme.Fonts.caption)
                .foregroundStyle(Theme.Colors.pencil)
                .fixedSize(horizontal: false, vertical: true)
            searchField
            if !form.results.isEmpty { results }
            if let message = form.searchMessage { ErrorText(message) }
            map
            Text("지도를 움직여 가운데 네모를 집에 맞춰요")
                .font(Theme.Fonts.caption)
                .foregroundStyle(Theme.Colors.pencil)
            Button {
                Task {
                    save(await form.makeHome())
                    dismiss()
                }
            } label: {
                Text(form.isSaving ? "정하는 중" : "이 위치로 정하기").frame(maxWidth: .infinity)
            }
            .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget, prominence: .primary))
            .disabled(form.isSaving)
        }
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            OutlineTextField(label: "장소나 주소 검색", text: $form.query)
                .submitLabel(.search)
                .onSubmit { Task { await form.runSearch() } }
            Button {
                Task { await form.runSearch() }
            } label: {
                Text(form.isSearching ? "찾는 중" : "찾기")
            }
            .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget))
            .disabled(!form.canSearch)
        }
    }

    private var results: some View {
        VStack(spacing: 0) {
            ForEach(form.results) { place in
                if place.id != form.results.first?.id { Theme.Colors.line.frame(height: Theme.Shape.divider) }
                Button {
                    form.pick(place)
                    withAnimation {
                        position = .region(MKCoordinateRegion(
                            center: CLLocationCoordinate2D(latitude: place.coordinate.lat, longitude: place.coordinate.lng),
                            span: MKCoordinateSpan(latitudeDelta: 0.02, longitudeDelta: 0.02)
                        ))
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(place.title).font(Theme.Fonts.body)
                        if let subtitle = place.subtitle {
                            Text(subtitle).font(Theme.Fonts.caption).foregroundStyle(Theme.Colors.pencil)
                        }
                    }
                    .foregroundStyle(Theme.Colors.ink)
                    .frame(maxWidth: .infinity, minHeight: Theme.Spacing.minTouchTarget, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
        }
        .outlined()
    }

    private var map: some View {
        Map(position: $position, interactionModes: [.pan, .zoom])
            .mapStyle(.standard(pointsOfInterest: .excludingAll))
            .mapControlVisibility(.hidden)
            .onMapCameraChange(frequency: .onEnd) { context in
                form.moved(to: Coordinate(lat: context.region.center.latitude, lng: context.region.center.longitude))
            }
            // 가운데 표시. 사진 핀처럼 모서리 없는 네모다.
            .overlay {
                Rectangle()
                    .fill(Theme.Colors.accent)
                    .frame(width: 14, height: 14)
                    .border(Theme.Colors.ink, width: Theme.Shape.outline)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .frame(height: 320)
            .outlined()
            .accessibilityLabel("집 위치를 고르는 지도")
    }
}
