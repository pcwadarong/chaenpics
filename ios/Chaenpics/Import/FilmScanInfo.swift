import Foundation

/// 필름 스캔으로 가져올 사진 한 장의 롤 정보. 가져오기를 누를 때 정해 업로드 큐에 남는다.
/// 찍은 시각 대신 날과 그날의 순서만 남긴다. 시차(`tz_offset`)는 사진 앱에서 꺼낼 때 정해져서, 그때 시각으로 바꾼다.
struct FilmScanInfo: Hashable, Sendable, Codable {
    var rollNo: String?
    var filmStock: String?
    /// 찍은 곳 기준의 날("2026-10-01"). 고르지 않았으면 nil이고, 파일의 날짜를 그대로 둔다.
    var takenDay: String?
    /// 같은 날 사진끼리의 파일 순서(`FilmScanDates.framesInDay`).
    var frameInDay = 0
    /// nil이면 받은 편지함.
    var folderId: Folder.ID?
}

extension NewPhoto {
    /// 필름 스캔으로 기록할 값. 파일과 사진 앱의 정보(해시, 크기, 파일 날짜)는 그대로 두고 롤 정보만 더한다.
    func filmScan(_ info: FilmScanInfo) -> NewPhoto {
        var photo = self
        photo.kind = .filmScan
        photo.source = .filmScan
        photo.rollNo = info.rollNo
        photo.filmStock = info.filmStock
        photo.folderId = info.folderId
        photo.takenAtOverride = info.takenDay.flatMap {
            FilmScanDates.takenAt(day: $0, frameInDay: info.frameInDay, tzOffset: tzOffset)
        }
        return photo
    }
}
