import Foundation

/// 고른 사진을 넣을 폴더와 그 이유. `AGENTS.md`의 "폴더 고르는 순서" 중 사진 정보만으로 알 수 있는 것만 추천한다.
/// 블로그에 쓸지, 오래 간직할지, 집에서 먼지는 앱이 모른다.
struct FolderRecommendation: Equatable, Sendable {
    let folder: Folder
    let reason: String

    /// 한 장이라도 맞지 않거나, 맞는 폴더가 둘 이상이거나, 이미 모두 그 폴더에 있으면 nil이다.
    init?(for photos: [Photo], in tree: FolderTree) {
        guard !photos.isEmpty else { return nil }
        let found: (folder: Folder, reason: String)?
        if photos.allSatisfy(\.isScreenCapture) {
            found = tree.topFolder(named: "아카이브").map { ($0, photos.captureReason) }
        } else {
            let trips = tree.topFolder(named: "여행").map { tree.children(of: $0.id) } ?? []
            let matches = trips.compactMap { trip in photos.tripReason(for: trip, in: tree).map { (trip, $0) } }
            found = matches.count == 1 ? matches.first : nil
        }
        // "1일차"에 이미 나눠 넣은 사진을 바깥 폴더로 꺼내라고 하지 않는다.
        guard let found, photos.contains(where: { $0.folderId != found.folder.id }),
              Set(tree.descendants(of: found.folder).map(\.id)).isDisjoint(with: photos.map(\.folderId))
        else { return nil }
        folder = found.folder
        reason = found.reason
    }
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
}

private extension [Photo] {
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
