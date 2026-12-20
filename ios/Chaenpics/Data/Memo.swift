import Foundation

struct Memo: Identifiable, Hashable, Sendable, Codable {
    enum TargetKind: String, Sendable, Codable {
        case photo, day
    }

    /// 서버가 받는 길이. 서버처럼 UTF-16으로 센다.
    static let maxLength = 20_000

    let id: String
    let targetKind: TargetKind
    /// `photo`면 사진 id, `day`면 "2026-10-02" 형식의 날짜.
    let targetId: String
    let body: String
    let updatedAt: Date
}

extension Memo: PhotoAttachment {
    var attachedPhotoId: Photo.ID? { targetKind == .photo ? targetId : nil }

    func isMade(from content: String) -> Bool { body == content }
}

extension [Memo] {
    var photoIds: Set<Photo.ID> { Set(compactMap(\.attachedPhotoId)) }

    var newestFirst: [Memo] { sorted { ($0.updatedAt, $0.id) > ($1.updatedAt, $1.id) } }

    mutating func apply(_ savedEdits: [SavedEdit]) {
        for case .memos(let photoId, let memos) in savedEdits {
            removeAll { $0.attachedPhotoId == photoId }
            append(contentsOf: memos)
        }
    }
}
