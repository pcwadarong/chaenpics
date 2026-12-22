import Foundation

/// 촬영 정보 없이 한꺼번에 사진 앱에 들어온 사진. 필름 스캔으로 보고 롤 하나로 가져올지 묻는다.
/// 잘못 묶인 사진은 묻는 화면에서 한 장씩 뺀다(`removing(_:)`).
struct FilmScanBatch: Hashable, Sendable {
    /// 사진 앱에서 새로 읽은 사진 한 장. PhotoKit에서 읽는 쪽이 채운다.
    struct Item: Identifiable, Hashable, Sendable {
        /// 사진 앱의 사진 id. 저장하면 `source_asset_id`가 된다.
        let id: String
        /// 원본을 가져올 때의 이름. 스캔은 `roll07_14.jpg`처럼 프레임 순서대로 이름이 붙는다.
        let fileName: String
        /// 사진 앱에 들어온 시각.
        let addedAt: Date
        /// EXIF의 찍은 시각. 필름 스캔에는 없다.
        let exifTakenAt: Date?
        let isScreenshot: Bool
        let isVideo: Bool
    }

    /// 이보다 적게 들어오면 묻지 않는다. 가장 짧은 롤인 120 필름 6x9가 8장이다.
    static let minimumCount = 8
    /// 앞 사진과 이만큼 안에 들어오면 같이 들어온 것으로 본다. 한 롤을 에어드롭으로 보내면 몇 분 안에 다 들어오고,
    /// 이보다 오래 쉬었다 들어온 사진은 따로 보낸 것이다.
    static let arrivalGap: TimeInterval = 10 * 60
    /// 첫 사진부터 이만큼 지나 들어온 사진은 다른 묶음이다. 이웃 간격만 재면 10분 안쪽으로 조금씩 들어오는 사진이
    /// 끝없이 이어 붙는다. 한 롤을 보내는 데 1시간은 넉넉하고, 다른 롤이 섞이느니 나뉘는 쪽이 낫다(`FilmRoll`과 같은 원칙).
    static let maximumSpan: TimeInterval = 60 * 60

    /// 파일 이름 순서. 날짜를 나눠 넣는 순서이기도 하다.
    let items: [Item]

    var itemIds: [Item.ID] { items.map(\.id) }

    /// 한꺼번에 들어온 촬영 정보 없는 사진을 묶는다. 스크린샷, 메신저에서 받은 사진, 동영상은 들어오지 않는다.
    static func detected(in items: [Item]) -> [FilmScanBatch] {
        let candidates = items
            .filter { $0.exifTakenAt == nil && !$0.isScreenshot && !$0.isVideo && !$0.isFromMessenger }
            .sorted { ($0.addedAt, $0.id) < ($1.addedAt, $1.id) }
        var arrivals: [[Item]] = []
        for item in candidates {
            if let first = arrivals.last?.first, let last = arrivals.last?.last,
               item.addedAt.timeIntervalSince(last.addedAt) <= arrivalGap,
               item.addedAt.timeIntervalSince(first.addedAt) <= maximumSpan {
                arrivals[arrivals.count - 1].append(item)
            } else {
                arrivals.append([item])
            }
        }
        return arrivals
            .flatMap(splitByRoll)
            .filter { $0.count >= minimumCount }
            .map { FilmScanBatch(items: $0.sorted(by: Item.fileOrder)) }
    }

    /// 들어온 시각만 보고 묶음에 들 수 있는 사진을 고른다. 파일 이름과 EXIF는 사진마다 파일을 열어야 해서, 그 전에 줄인다.
    /// 묶음은 첫 장부터 `maximumSpan` 안에 `minimumCount`장 이상이라, 앞뒤 그만큼 안에 다른 사진이 모자란 사진은 들 수 없다.
    /// 여기서 고른 사진만 읽어 `detected(in:)`에 넘겨도 묶음이 빠지지 않는다.
    static func possibleIds(_ arrivals: [(id: Item.ID, addedAt: Date)]) -> Set<Item.ID> {
        let sorted = arrivals.sorted { $0.addedAt < $1.addedAt }
        var possible: Set<Item.ID> = []
        var lower = 0
        var upper = 0
        for (index, arrival) in sorted.enumerated() {
            while arrival.addedAt.timeIntervalSince(sorted[lower].addedAt) > maximumSpan { lower += 1 }
            upper = max(upper, index)
            while upper + 1 < sorted.count, sorted[upper + 1].addedAt.timeIntervalSince(arrival.addedAt) <= maximumSpan { upper += 1 }
            if upper - lower + 1 >= minimumCount { possible.insert(arrival.id) }
        }
        return possible
    }

    /// 이어 보낸 두 롤(`roll07_36.jpg` 다음 `roll08_1.jpg`)을 가른다. 끝 번호 앞부분이 다르면 다른 롤이다. 들어온 순서다.
    private static func splitByRoll(_ items: [Item]) -> [[Item]] {
        var keys: [String] = []
        var itemsByKey: [String: [Item]] = [:]
        for item in items {
            let key = item.rollKey
            if itemsByKey[key] == nil { keys.append(key) }
            itemsByKey[key, default: []].append(item)
        }
        return keys.compactMap { itemsByKey[$0] }
    }

    /// `id`를 뺀 묶음. 묶음에 없는 사진이면 그대로다.
    func removing(_ id: Item.ID) -> FilmScanBatch {
        FilmScanBatch(items: items.filter { $0.id != id })
    }
}

extension FilmScanBatch.Item {
    /// 메신저가 사진 앱에 저장할 때 붙이는 이름의 앞부분. 메신저는 EXIF를 지워서 스캔처럼 보인다.
    /// 이름으로만 알 수 있어 놓치는 것도 있고, 그건 묻는 화면에서 뺀다.
    static let messengerPrefixes = ["kakaotalk_", "line_", "telegram-", "received_", "whatsapp image"]

    var isFromMessenger: Bool {
        let name = fileName.lowercased()
        return Self.messengerPrefixes.contains { name.hasPrefix($0) }
    }

    /// 확장자와 끝 번호를 뗀 이름. `Roll07_14.JPG`는 `roll07_`이다.
    var rollKey: String {
        let stem = (fileName as NSString).deletingPathExtension
        return String(stem.reversed().drop { $0.isASCII && $0.isNumber }.reversed()).lowercased()
    }

    /// `roll07_2.jpg`가 `roll07_10.jpg`보다 앞이다. 이름이 같으면 들어온 순서다.
    static func fileOrder(_ lhs: Self, _ rhs: Self) -> Bool {
        switch lhs.fileName.compare(rhs.fileName, options: [.numeric, .caseInsensitive]) {
        case .orderedAscending: true
        case .orderedDescending: false
        case .orderedSame: (lhs.addedAt, lhs.id) < (rhs.addedAt, rhs.id)
        }
    }
}
