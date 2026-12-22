import Foundation
import UniformTypeIdentifiers

/// RAW와 JPEG처럼 함께 찍어 같은 묶음 번호(`Photo.bundleId`)를 가진 사진들.
/// 묶음은 보이는 방식일 뿐이다. 서버에서는 한 장씩 휴지통에 가고 되살아나서, 지금 목록에 남은 것끼리만 묶는다.
extension Photo {
    /// 저장 형식이나 이름으로 본다. 카메라마다 다른 RAW는 형식이 `application/octet-stream`으로 올 수 있다.
    var isRaw: Bool {
        if let type = UTType(mimeType: mime), type.conforms(to: .rawImage) { return true }
        let fileExtension = (fileName as NSString).pathExtension
        return UTType(filenameExtension: fileExtension)?.conforms(to: .rawImage) == true
    }

    /// 묶음에서 이 파일을 가리키는 이름. "JPEG", "HEIC", "RAW"
    var formatTitle: String {
        if isRaw { return "RAW" }
        let fileExtension = (fileName as NSString).pathExtension.uppercased()
        return fileExtension == "JPG" || fileExtension.isEmpty ? "JPEG" : fileExtension
    }
}

extension [Photo] {
    /// 같은 묶음 번호끼리 모은다. 처음 나온 자리에 두고, 표지(RAW가 아닌 사진)를 맨 앞에 둔다.
    /// 묶음 번호가 없거나 목록에 한 장만 남은 사진은 혼자다.
    var bundleGroups: [[Photo]] {
        var groups: [[Photo]] = []
        var indexByBundle: [String: Int] = [:]
        for photo in self {
            if let bundleId = photo.bundleId, let index = indexByBundle[bundleId] {
                groups[index].append(photo)
            } else {
                if let bundleId = photo.bundleId { indexByBundle[bundleId] = groups.count }
                groups.append([photo])
            }
        }
        return groups.map { group in
            guard group.count > 1, let cover = group.firstIndex(where: { !$0.isRaw }) else { return group }
            var group = group
            group.insert(group.remove(at: cover), at: 0)
            return group
        }
    }

    /// 압축해 내보낼 때 넣을 사진. 표지가 함께 있는 묶음의 RAW는 뺀다(소유자 결정 2026-12-22, 블로그용이라 JPEG만).
    /// 표지 없이 혼자 남은 RAW는 그대로 둔다. 빼면 고른 사진이 아무것도 나가지 않는다.
    var withoutBundledRaws: [Photo] {
        bundleGroups.flatMap { group in group.count > 1 ? group.filter { !$0.isRaw || $0.id == group[0].id } : group }
    }
}
