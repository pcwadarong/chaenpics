import CoreLocation
import Foundation

/// 고른 사진을 넣을 폴더와 그 이유. `AGENTS.md`의 "폴더 고르는 순서" 중 사진 정보만으로 알 수 있는 것만 추천한다.
/// 블로그에 쓸지, 오래 간직할지는 앱이 모른다. 집에서 먼지는 설정 탭에서 집 위치를 정했을 때만 보고, 자주 가는 곳도 집처럼 본다.
struct FolderRecommendation: Equatable, Sendable {
    enum Destination: Equatable, Sendable {
        case existing(Folder)
        /// 아직 없는 여행 폴더. 누르면 `parent` 안에 `name`으로 만들고 옮긴다.
        case new(name: String, parent: Folder)
    }

    let destination: Destination
    let reason: String

    /// 이미 있는 폴더일 때만 있다.
    var folder: Folder? {
        guard case .existing(let folder) = destination else { return nil }
        return folder
    }

    /// 한 장이라도 맞지 않거나, 맞는 폴더가 둘 이상이거나, 이미 모두 그 폴더에 있으면 nil이다.
    /// `homes`는 집과 자주 가는 곳이다. 비었으면 집에서 먼 여행은 보지 않는다.
    init?(for photos: [Photo], in tree: FolderTree, homes: [Coordinate] = []) {
        guard !photos.isEmpty else { return nil }
        let found: (destination: Destination, reason: String)?
        if photos.allSatisfy(\.isScreenCapture) {
            found = tree.topFolder(named: "아카이브").map { (.existing($0), photos.captureReason) }
        } else {
            let travel = tree.topFolder(named: "여행")
            let trips = travel.map { tree.children(of: $0.id) } ?? []
            let matches = trips.compactMap { trip in photos.tripReason(for: trip, in: tree).map { (trip, $0) } }
            if matches.count == 1, let match = matches.first {
                found = (.existing(match.0), match.1)
            } else if matches.isEmpty, let travel, !homes.isEmpty {
                found = photos.awayTrip(from: homes, under: travel, in: tree)
            } else {
                found = nil
            }
        }
        guard let found else { return nil }
        if case .existing(let folder) = found.destination {
            // "1일차"에 이미 나눠 넣은 사진을 바깥 폴더로 꺼내라고 하지 않는다.
            guard photos.contains(where: { $0.folderId != folder.id }),
                  Set(tree.descendants(of: folder).map(\.id)).isDisjoint(with: photos.map(\.folderId))
            else { return nil }
        }
        destination = found.destination
        reason = found.reason
    }

    /// 집과 자주 가는 곳 모두에서 이만큼 떨어져야 여행으로 본다. 곧은 거리다.
    static let awayMeters: CLLocationDistance = 100_000
}

extension FolderTree {
    /// 이름을 바꿨으면 찾지 못하고, 그때는 추천하거나 모아 보여주지 않는다.
    func topFolder(named name: String) -> Folder? { children(of: nil).first { $0.name == name } }
}

extension Photo {
    var isScreenCapture: Bool { kind == .screenshot || kind == .screenRecording }
}

private extension Photo {
    /// 찍은 곳 기준의 날짜. "2026-10-02"
    var day: String { localDay(of: takenAt) }

    /// 여행 폴더 이름에 쓰는 장소. 한국이면 시·도("제주"), 외국이면 도시("파리")다.
    /// 나라는 저장하지 않아서, 긴 이름의 뒤쪽이 한국 시·도 이름이면 한국으로 본다.
    /// 외국의 긴 이름은 동네가 없으면 "파리 · 일드프랑스"처럼 뒤쪽이 지방이라, 도시인 짧은 이름을 쓴다.
    var region: String? {
        guard let last = placeDetail?.components(separatedBy: " · ").last, !last.isEmpty else { return nil }
        return PlaceNames.koreanProvinces.contains(last) ? last : placeName
    }
}

private extension [Photo] {
    /// 모든 사진이 집과 자주 가는 곳 모두에서 멀고, 찍은 날이 이틀 이상 빈 날 없이 이어지고, 같은 시·도(외국이면 도시)에서 찍었을 때만
    /// `여행 / 2026.10 제주`를 준다. 그 이름의 폴더가 이미 있으면 그 폴더다.
    /// 이미 다른 여행 폴더에 든 사진이 있으면 추천하지 않는다. 사람이 정해 넣은 여행을 앱이 다시 나누지 않는다.
    func awayTrip(
        from homes: [Coordinate], under travel: Folder, in tree: FolderTree
    ) -> (destination: FolderRecommendation.Destination, reason: String)? {
        let isAway = { (photo: Photo) in
            photo.location.map { place in homes.allSatisfy { place.distance(to: $0) >= FolderRecommendation.awayMeters } } ?? false
        }
        let regions = Set(map(\.region))
        guard allSatisfy(isAway), regions.count == 1, let region = regions.first ?? nil,
              let first = Set(map(\.day)).sorted().first, isConsecutiveDays
        else { return nil }

        let name = "\(first.prefix(4)).\(first.dropFirst(5).prefix(2)) \(region)"
        let trips = tree.children(of: travel.id)
        let existing = trips.first { $0.name == name }
        // 이 이름의 폴더 안에 든 사진은 바깥 폴더로 꺼내지 않는 규칙이 따로 본다.
        let otherTrips = Set(trips.filter { $0.id != existing?.id }.flatMap { [$0] + tree.descendants(of: $0) }.map(\.id))
        guard otherTrips.isDisjoint(with: map(\.folderId)) else { return nil }
        let reason = "\(dayRangeText), 집에서 먼 \(region)에서 찍은 사진이라서요"
        return (existing.map { .existing($0) } ?? .new(name: name, parent: travel), reason)
    }

    /// 찍은 날이 둘 이상이고 사이에 빈 날이 없는지. 날짜는 찍은 곳 기준이라 기기의 시간대와 상관없다.
    var isConsecutiveDays: Bool {
        let days = Set(map(\.day)).sorted().compactMap(DayText.date(of:))
        guard days.count >= 2 else { return false }
        return zip(days, days.dropFirst()).allSatisfy { $1.timeIntervalSince($0) == 86_400 }
    }

    var captureReason: String {
        let names = [(Photo.Kind.screenshot, "스크린샷"), (.screenRecording, "화면 녹화")]
            .filter { kind, _ in contains { $0.kind == kind } }
            .map(\.1)
        return names.joined(separator: "과 ") + (names.last == "스크린샷" ? "이라서요" : "라서요")
    }

    /// 모든 사진이 이 여행에서 찍은 것이 분명할 때만 이유를 준다.
    /// 장소 이름은 "애월"처럼 짧아서 "2026.10 제주"와 이름만으로 맞지 않을 수 있다. 그때는 같은 날 같은 곳에서 찍은 사진이 이미 있는지 본다.
    func tripReason(for trip: Folder, in tree: FolderTree) -> String? {
        let name = trip.name.wholeMatch(of: /(\d{4})\.(\d{2}) (.+)/)?.output
        let matchesName = { (photo: Photo) in
            guard let name, let place = photo.placeName else { return false }
            return photo.day.hasPrefix("\(name.1)-\(name.2)-") && place == name.3
        }
        let known = Set(tree.allPhotos(in: trip).compactMap(DayAndPlace.init))
        let matchesKnown = { (photo: Photo) in DayAndPlace(photo).map(known.contains) ?? false }

        guard allSatisfy({ matchesName($0) || matchesKnown($0) }) else { return nil }
        let summary = "\(dayRangeText), \(shortPlaceText)에서 찍은 사진"
        // 이름으로 맞은 사진이 섞였으면, 모든 장소의 사진이 이미 있다고 말할 수 없다.
        return contains(where: matchesName) ? "\(summary)이라서요" : "\(summary)이 이미 있는 폴더라서요"
    }

    /// "10.01–10.03". 해가 다르면 연도까지 적는다.
    var dayRangeText: String {
        let days = map(\.day).sorted()
        guard let first = days.first, let last = days.last else { return "" }
        let isSameYear = first.prefix(4) == last.prefix(4)
        let texts = (first == last ? [first] : [first, last]).map { DayText.dotted(isSameYear ? String($0.dropFirst(5)) : $0) }
        return texts.joined(separator: "–")
    }

    /// "애월", "애월 외 2곳"
    var shortPlaceText: String {
        let places = Set(compactMap(\.placeName)).sorted()
        guard let first = places.first else { return "" }
        return places.count == 1 ? first : "\(first) 외 \(places.count - 1)곳"
    }
}

private struct DayAndPlace: Hashable {
    let day: String
    let place: String

    init?(_ photo: Photo) {
        guard let place = photo.placeName else { return nil }
        day = photo.day
        self.place = place
    }
}
