import Foundation

/// 필름 스캔을 가져올 때 미리 채워 두는 롤 번호, 필름 종류, 폴더. 휴지통에 있는 사진은 보지 않는다.
enum FilmScanDefaults {
    /// 롤을 한 번도 넣지 않았을 때의 번호.
    static let firstRollNo = "01"

    /// 마지막으로 가져온 롤의 번호 + 1. "07" 다음은 "08", "09" 다음은 "10"처럼 자릿수를 지킨다.
    /// 번호가 숫자로 끝나지 않으면 짐작하지 않고 nil이다.
    static func nextRollNo(after photos: [Photo]) -> String? {
        let latest = FilmRoll.grouped(photos).max {
            ($0.photos.last?.importedAt ?? .distantPast, $0.rollNo) < ($1.photos.last?.importedAt ?? .distantPast, $1.rollNo)
        }
        guard let latest else { return firstRollNo }
        return incremented(latest.rollNo)
    }

    /// 끝의 숫자에 1을 더한다. "A07"은 "A08"이다.
    static func incremented(_ rollNo: String) -> String? {
        let digitCount = rollNo.reversed().prefix { $0.isASCII && $0.isNumber }.count
        guard digitCount > 0, let number = Int(rollNo.suffix(digitCount)), number < Int.max else { return nil }
        let next = String(number + 1)
        let padding = String(repeating: "0", count: max(0, digitCount - next.count))
        return String(rollNo.dropLast(digitCount)) + padding + next
    }

    /// 이 앱에서 입력한 필름 종류. 가장 최근에 가져온 것이 앞이다.
    /// 대소문자와 앞뒤 공백만 다른 이름은 하나로 보고, 가장 최근에 쓴 모양으로 보여준다.
    static func recentFilmStocks(in photos: [Photo]) -> [String] {
        var latestByKey: [String: (name: String, importedAt: Date)] = [:]
        for photo in photos where photo.deletedAt == nil {
            guard let name = photo.filmStock?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { continue }
            let key = name.precomposedStringWithCanonicalMapping.lowercased()
            if let latest = latestByKey[key], latest.importedAt >= photo.importedAt { continue }
            latestByKey[key] = (name, photo.importedAt)
        }
        return latestByKey.values
            .sorted { ($1.importedAt, $0.name) < ($0.importedAt, $1.name) }
            .map(\.name)
    }

    /// 고른 날짜에 찍은 사진이 많은 폴더부터. 받은 편지함은 아직 정하지 않은 사진이 모이는 곳이라 추천하지 않는다.
    /// `days`는 "2026-10-01"처럼 찍은 곳 기준의 날짜다.
    static func suggestedFolderIds(
        for days: ClosedRange<String>, in photos: [Photo], inboxId: Folder.ID?
    ) -> [Folder.ID] {
        var countByFolder: [Folder.ID: Int] = [:]
        for photo in photos where photo.deletedAt == nil && photo.folderId != inboxId {
            guard days.contains(photo.localDay(of: photo.takenAt)) else { continue }
            countByFolder[photo.folderId, default: 0] += 1
        }
        return countByFolder
            .sorted { ($1.value, $0.key) < ($0.value, $1.key) }
            .map(\.key)
    }
}
