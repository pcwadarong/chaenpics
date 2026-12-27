import Foundation

/// 휴지통 화면에 보여줄 값. 최근에 버린 사진이 먼저다.
struct TrashContents: Sendable, PhotoEditable {
    private(set) var photos: [TrashedPhoto]
    private(set) var sections: [PhotoGridSection]
    private let readAt: Date

    init(photos: [TrashedPhoto], readAt: Date) {
        self.photos = photos.sorted { ($0.deletedAt, $0.id) > ($1.deletedAt, $1.id) }
        self.readAt = readAt
        sections = Self.sections(of: self.photos, at: readAt)
    }

    var totalBytes: Int { photos.reduce(0) { $0 + $1.photo.bytes } }

    /// "모두 선택"의 대상. 지우는 중인 사진이 섞이면 복구가 전부 거절된다.
    var selectableCells: [PhotoGridCell] {
        photos.filter { !$0.isPurging }.map { PhotoGridCell(photo: $0.photo) }
    }

    /// 복구한 사진만 뺀다. 새로 들어온 사진은 비우기 상태를 모르므로 다시 읽어서 보여준다.
    mutating func apply(_ savedEdits: [SavedEdit]) {
        var restoredIds: Set<Photo.ID> = []
        for saved in savedEdits {
            switch saved {
            case .restored(let photos): restoredIds.formUnion(photos.map(\.id))
            case .trashed(let photoIds): restoredIds.subtract(photoIds)
            case .photo, .tags, .newTag, .removedTag, .memos, .links: break
            }
        }
        guard !restoredIds.isEmpty else { return }
        self = TrashContents(photos: photos.filter { !restoredIds.contains($0.id) }, readAt: readAt)
    }

    private static func sections(of photos: [TrashedPhoto], at now: Date) -> [PhotoGridSection] {
        Dictionary(grouping: photos) { $0.status(at: now) }
            .sorted { $0.key.order < $1.key.order }
            .map { status, photos in
                PhotoGridSection(
                    id: status.title, header: .init(day: status.title, places: status.note),
                    cells: photos.map { PhotoGridCell(photo: $0.photo) }
                )
            }
    }
}

extension TrashedPhoto {
    enum Status: Hashable {
        case daysLeft(Int)
        /// 30일이 지났고 서버가 아직 지우지 않았다.
        case overdue
        case originalMissing
        /// "지금 비우기"를 눌렀고 아직 24시간이 지나지 않았다. 남은 시간(올림)이다.
        case purgeWaiting(hours: Int)
        /// "지금 비우기"를 누른 지 24시간이 지났는데 남아 있다.
        case purgeRequested
        case purging
    }

    func status(at now: Date) -> Status {
        if isPurging { return .purging }
        if purgeError == .originalMissing { return .originalMissing }
        if let purgeAfter, purgeAfter > now {
            return .purgeWaiting(hours: max(1, Int((purgeAfter.timeIntervalSince(now) / 3600).rounded(.up))))
        }
        if purgeRequestedAt != nil { return .purgeRequested }
        let day: TimeInterval = 24 * 60 * 60
        let daysLeft = Int((30 - now.timeIntervalSince(deletedAt) / day).rounded(.up))
        return daysLeft > 0 ? .daysLeft(min(daysLeft, 30)) : .overdue
    }
}

private extension TrashedPhoto.Status {
    /// 오래 남은 사진부터, 그냥 두면 되는 사진은 아래에 둔다.
    var order: Double {
        switch self {
        case .daysLeft(let days): Double(-days)
        case .overdue: 1
        case .originalMissing: 2
        // 곧 지워질 사진이 위에 온다. 남은 시간은 24를 넘지 않는다.
        case .purgeWaiting(let hours): 3 + Double(min(hours, 24)) / 100
        case .purgeRequested: 4
        case .purging: 5
        }
    }

    var title: String {
        switch self {
        case .daysLeft(let days): "\(days)일 남음"
        case .overdue: "30일이 지남"
        case .originalMissing: "원본을 찾지 못함"
        case .purgeWaiting(let hours): "\(hours)시간 뒤 완전히 지워짐"
        case .purgeRequested: "비우기를 기다리는 중"
        case .purging: "완전히 지우는 중"
        }
    }

    var note: String {
        switch self {
        case .daysLeft: ""
        case .overdue: "곧 완전히 지워져요"
        case .originalMissing: "복구해도 사진 정보만 돌아와요"
        case .purgeWaiting, .purgeRequested: "복구하면 취소돼요"
        case .purging: "복구할 수 없어요"
        }
    }
}
