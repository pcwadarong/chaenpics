import Foundation

struct Memo: Identifiable, Hashable, Sendable, Codable {
    enum TargetKind: String, Sendable, Codable {
        case photo, day
    }

    let id: String
    let targetKind: TargetKind
    /// `photo`면 사진 id, `day`면 "2026-10-02" 형식의 날짜.
    let targetId: String
    let body: String
    let updatedAt: Date
}
