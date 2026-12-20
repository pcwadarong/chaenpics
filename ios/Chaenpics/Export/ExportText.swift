/// 내보내기에서 알리는 글. 바뀔 수 있는 문구라 화면에 흩어 두지 않고 여기에 모은다.
extension ExportResult.Notice {
    var message: String {
        switch self {
        case .videoNotCompressed: ExportText.videoKept
        case .dateNotWritten: "바꾼 날짜를 쓸 수 없는 형식이라 파일에는 예전 날짜가 남아 있어요"
        case .onlyFirstImage: "여러 장이 든 파일이라 첫 장만 넣었어요"
        case .hdrBrightnessLost: "위치를 빼면서 HDR 밝기 정보도 빠졌어요. 보통 밝기로 보여요"
        case .livePhotoVideoMissing: "라이브 포토는 사진만 넣었어요. 짧은 영상은 아직 저장하지 않아요"
        }
    }
}

extension ExportResult.Failure.Reason {
    var message: String {
        switch self {
        case .originalUnavailable: "원본을 받지 못했어요"
        case .originalDamaged: "받은 파일이 저장한 원본과 달라요"
        case .locationNotRemovable: "위치를 모두 뺐는지 확인할 수 없어요"
        case .notCompressible: "열 수 없는 사진이라 줄이지 못했어요"
        }
    }
}

enum ExportText {
    static let videoKept = "동영상은 줄일 수 없어 원본 화질 그대로 넣었어요"
    static func videoWillBeKept(_ count: Int) -> String { "동영상 \(count.countText)개는 줄일 수 없어 원본 화질 그대로 넣어요" }
    static let notFound = "그 사이에 휴지통으로 갔거나 지워진 사진이에요"
    static let allGone = "고른 사진이 모두 휴지통에 있거나 지워져서 내보낼 수 없어요"
    static let outOfSpace = "저장 공간이 모자라서 멈추고, 만들던 파일은 모두 지웠어요"
    static let failed = "내보내지 못했어요. 다시 시도해 주세요"
    static let shareFailed = "공유하지 못했어요. 다시 시도해 주세요"
}

extension ExportSize {
    /// 만들어 봐야 아는 크기면 "약"을 붙인다.
    var text: String { (isEstimate ? "약 " : "") + bytes.byteText }
}
