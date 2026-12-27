import CoreMedia
import Foundation

/// 동영상 길이 자르기의 범위(docs/PHOTO_EDIT.md 1-2의 `trim`). 서버는 `trim.end_ms ≤ duration_ms`를 DB 값으로 보고,
/// 넘으면 409 `trim_out_of_range`다. 그런데 서버의 `duration_ms`(사진 앱이 알려 준 길이)와 받은 파일의 실제 길이는
/// 몇 ms에서 몇십 ms까지 다를 수 있다. 그래서 끝은 둘 중 짧은 쪽까지만 고르게 해, 어느 쪽으로 어긋나도 409가 나지 않는다.
struct VideoTrim: Equatable, Sendable {
    /// 서버가 받는 가장 짧은 길이.
    static let minimumMs = 1_000

    /// 고를 수 있는 끝. 서버의 길이와 파일의 길이 중 짧은 쪽이다.
    let limitMs: Int
    var startMs: Int
    var endMs: Int

    /// 서버에 길이가 없거나 1초보다 짧은 영상은 자를 수 없어 nil이다. 서버는 `duration_ms`가 없으면 모든 `trim`을 409로 막는다.
    /// `saved`는 지금 저장된 자르기다. 다른 기기가 파일보다 길게 적었어도 이 범위 안으로 줄여 보인다.
    init?(fileMs: Int, serverMs: Int?, saved: PhotoEdit.Trim?) {
        guard let serverMs else { return nil }
        let limit = min(fileMs, serverMs)
        guard limit >= Self.minimumMs else { return nil }
        limitMs = limit
        startMs = 0
        endMs = limit
        if let saved { set(start: saved.startMs, end: saved.endMs) }
    }

    var lengthMs: Int { endMs - startMs }

    /// 영상 전체인지. 전체면 `trim` 키를 빼고 보낸다(1-3: 정규화는 영상 길이를 몰라 전체여도 남긴다).
    var isWhole: Bool { startMs == 0 && endMs == limitMs }

    /// 저장할 값. 전체면 nil이다.
    var trim: PhotoEdit.Trim? { isWhole ? nil : PhotoEdit.Trim(startMs: startMs, endMs: endMs) }

    /// 앞 손잡이를 옮긴다. 끝과 1초 넘게 떨어지지 못하면 거기서 멈춘다.
    mutating func moveStart(to ms: Int) {
        startMs = min(max(0, ms), endMs - Self.minimumMs)
    }

    /// 뒤 손잡이를 옮긴다. 앞과 1초 넘게 떨어지지 못하면 거기서 멈춘다.
    mutating func moveEnd(to ms: Int) {
        endMs = max(min(limitMs, ms), startMs + Self.minimumMs)
    }

    /// 두 끝을 한꺼번에 맞춘다. 범위 밖은 안으로 줄이고, 1초보다 짧으면 앞을 당겨 1초로 만든다.
    mutating func set(start: Int, end: Int) {
        endMs = min(max(end, Self.minimumMs), limitMs)
        startMs = min(max(0, start), endMs - Self.minimumMs)
    }

    /// 재생과 내보내기에 쓰는 시간 범위.
    var timeRange: CMTimeRange { Self.timeRange(startMs: startMs, endMs: endMs) }

    static func timeRange(startMs: Int, endMs: Int) -> CMTimeRange {
        CMTimeRange(
            start: CMTime(value: CMTimeValue(startMs), timescale: 1_000),
            end: CMTime(value: CMTimeValue(endMs), timescale: 1_000)
        )
    }

    /// CMTime을 ms로. 소수점 아래는 버려 파일보다 길게 적지 않는다.
    static func milliseconds(_ time: CMTime) -> Int {
        guard time.isNumeric else { return 0 }
        return Int((time.seconds * 1_000).rounded(.down))
    }
}

extension PhotoEdit.Trim {
    var lengthMs: Int { endMs - startMs }
    var timeRange: CMTimeRange { VideoTrim.timeRange(startMs: startMs, endMs: endMs) }
}

extension Photo {
    /// 화면에 보이는 길이. 길이를 자른 동영상이면 자른 길이다. 내보내기 크기 어림과 정리 화면의 큰 동영상은 원본 길이(`duration`)를 쓴다.
    var shownDuration: Duration? {
        guard let duration else { return nil }
        if case .edited(let edit) = edit, let trim = edit.trim { return .milliseconds(trim.lengthMs) }
        return duration
    }
}
