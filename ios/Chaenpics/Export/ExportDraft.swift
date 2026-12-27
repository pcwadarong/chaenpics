import Foundation

/// 시트에서 고르는 중인 값. 원본으로 바꿨다 돌아와도 고른 크기가, 각각으로 바꿨다 돌아와도 폴더 설정이 남게 따로 들고 있는다.
struct ExportDraft: Hashable, Sendable {
    enum Edge: Hashable, Sendable {
        case fixed(Int)
        case custom

        static let options = ExportSettings.maxEdges.map(Edge.fixed) + [.custom]
    }

    var isCompressed: Bool
    var edge = Edge.fixed(ExportSettings.maxEdges[0])
    var customEdgeText = ""
    var isZip: Bool
    var keepsFolders = true
    var video: ExportSettings.Video
    var writesChangedDates: Bool
    var removesLocation: Bool
    var naming: ExportSettings.Naming
    /// 원본 화질에서만 쓴다. 압축으로 바꿨다 돌아와도 고른 값이 남는다.
    var editedPhotos: ExportSettings.EditedPhotos

    init(_ settings: ExportSettings = ExportSettings()) {
        switch settings.quality {
        case .original: isCompressed = false
        case .compressed(let maxEdge):
            isCompressed = true
            if ExportSettings.maxEdges.contains(maxEdge) {
                edge = .fixed(maxEdge)
            } else {
                edge = .custom
                customEdgeText = String(maxEdge)
            }
        }
        switch settings.packaging {
        case .each: isZip = false
        case .zip(let keepsFolders): (isZip, self.keepsFolders) = (true, keepsFolders)
        }
        video = settings.video
        writesChangedDates = settings.writesChangedDates
        removesLocation = settings.removesLocation
        naming = settings.naming
        editedPhotos = settings.editedPhotos
    }

    /// 직접 적은 긴 변의 픽셀 수를 읽을 수 없으면 nil이다.
    var maxEdge: Int? {
        switch edge {
        case .fixed(let maxEdge): maxEdge
        case .custom: Int(customEdgeText).flatMap { (1...99_999).contains($0) ? $0 : nil }
        }
    }

    /// 이대로 만들 수 없으면 nil이다.
    var settings: ExportSettings? {
        let quality: ExportSettings.Quality
        if isCompressed {
            guard let maxEdge else { return nil }
            quality = .compressed(maxEdge: maxEdge)
        } else {
            quality = .original
        }
        return ExportSettings(
            quality: quality, video: video, packaging: isZip ? .zip(keepsFolders: keepsFolders) : .each,
            writesChangedDates: writesChangedDates, removesLocation: removesLocation, naming: naming,
            // 압축은 늘 편집한 모습이라, 고른 값을 남기면 같은 설정이 프리셋과 달라 보인다.
            editedPhotos: isCompressed ? .edited : editedPhotos
        )
    }

    /// 이 사진이 받을 이름. 겹쳐서 붙는 번호는 만들어 봐야 안다.
    func exampleName(of photo: Photo) -> String {
        let fileExtension = switch (isCompressed, photo.isVideoFile) {
        case (true, false): "jpg"
        // 줄인 영상은 MP4다. 줄이다 실패하거나 커져서 원본 화질로 넣으면 원래 확장자가 된다.
        case (true, true) where video != .original: "mp4"
        // 편집한 동영상은 "새 동영상으로 저장"처럼 MOV로 다시 쓴다. 압축이면 늘 편집한 모습이다.
        case (_, true) where photo.exportedEdit != nil && (isCompressed || editedPhotos == .edited): "mov"
        // 편집한 모습은 원본이 HEIC면 HEIC, 아니면 JPG로 다시 그린다.
        case (false, false) where editedPhotos == .edited && photo.exportedEdit != nil:
            EditedImageFile.fileExtension(of: EditedImageFile.type(of: photo))
        default: (photo.r2Key as NSString).pathExtension.lowercased()
        }
        switch naming {
        case .takenAt: return "\(ShotTime(of: photo).fileNameText).\(fileExtension)"
        case .original:
            // PhotoExporter와 같이 확장자를 빼고 다듬는다. 함께 다듬으면 " .jpg"의 확장자가 이름이 된다.
            let name = photo.fileName as NSString
            let kept = name.pathExtension.lowercased() == fileExtension ? name.pathExtension : fileExtension
            return "\(ExportNames.safeName(name.deletingPathExtension)).\(kept)"
        }
    }
}
