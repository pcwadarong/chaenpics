import Foundation

/// 사진 한 장에서 바꿀 값. 정하지 않은 값은 그대로 둔다. 서버의 `set`과 같은 모양이다.
struct PhotoEdits: Hashable, Sendable {
    /// `nil`은 바꾸지 않는다는 뜻이라, 비우는 것을 따로 적는다.
    enum Override<Value: Hashable & Sendable>: Hashable, Sendable {
        case set(Value)
        /// 바꾼 값을 지워 파일에서 온 값으로 되돌린다.
        case clear
    }

    var favorite: Bool?
    var takenAtOverride: Override<Date>?
}

/// 바꾼 결과.
struct PhotoChange: Identifiable, Hashable, Sendable {
    /// 한 번에 바꾼 사진 전부의 기록. 이 값으로 한꺼번에 되돌린다.
    let id: String
    /// 바꾼 뒤의 사진.
    let photos: [Photo]
    /// 태그를 바꾼 것을 되돌렸을 때만 있다. `photos`에 붙어 있는 태그 전부다.
    var photoTags: [PhotoTag]?
    /// 메모를 바꾼 것을 되돌렸을 때만 있다. `photos`에 딸린 메모 전부다. `links`도 같다.
    var memos: [Memo]?
    var links: [PhotoLink]?
}

extension Photo {
    mutating func apply(_ edits: PhotoEdits) {
        if let favorite = edits.favorite { self.favorite = favorite }
        switch edits.takenAtOverride {
        case .set(let date): takenAtOverride = date
        case .clear: takenAtOverride = nil
        case nil: break
        }
    }

    /// `edits`가 바꾸는 값들의 지금 값. 그대로 다시 적용하면 바꾸기 전으로 돌아간다.
    func currentValues(of edits: PhotoEdits) -> PhotoEdits {
        PhotoEdits(
            favorite: edits.favorite.map { _ in favorite },
            takenAtOverride: edits.takenAtOverride.map { _ in takenAtOverride.map { .set($0) } ?? .clear }
        )
    }
}
