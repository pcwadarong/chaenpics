/// 내보내기에서 알리는 글. 바뀔 수 있는 문구라 화면에 흩어 두지 않고 여기에 모은다.
extension ExportResult.Notice {
    var message: String {
        switch self {
        case .videoNotCompressed: "영상을 줄이지 못해 원본 화질로 넣었어요"
        case .videoLargerWhenCompressed: "줄이면 오히려 커져서 원본 화질로 넣었어요"
        case .dateNotWritten: "바꾼 날짜를 쓰지 못해 파일에는 예전 날짜가 남아 있어요"
        case .onlyFirstImage: "여러 장이 든 파일이라 첫 장만 넣었어요"
        case .hdrBrightnessLost: "위치를 빼면서 HDR 밝기 정보도 빠졌어요. 보통 밝기로 보여요"
        case .liveVideoUnavailable: "라이브 포토의 짧은 영상을 받지 못해 사진만 넣었어요"
        case .liveVideoLocationNotRemovable: "짧은 영상의 위치를 모두 뺐는지 확인할 수 없어 사진만 넣었어요"
        case .liveVideoLeftOutForEdit: "편집한 라이브 포토라 사진만 넣었어요"
        case .hdrDroppedByColor: "색을 보정해서 HDR 밝기 정보가 빠졌어요. 보통 밝기로 보여요"
        case .hdrNotWritten: "HDR 밝기 정보를 옮기지 못해 보통 밝기로 보여요"
        case .editNotReadable: "새 버전 앱에서 고친 사진이라 편집 전 모습으로 넣었어요"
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
        case .cancelled: "취소해서 줄이지 않았어요"
        case .editNotApplied: "편집한 모습을 만들지 못했어요"
        }
    }
}

enum ExportText {
    /// 압축에서 영상을 줄일 때, 영상 줄 아래에 늘 보인다.
    static let videosAfterPhotos = "사진을 먼저 주고, 영상은 하나씩 줄여서 따로 줘요. HDR 영상은 보통 밝기(SDR)로 바뀌어요"
    /// 압축을 골랐고 라이브 포토가 있을 때, 화질 줄 아래에 늘 보인다. 파일마다 따로 멈춰 알리지 않는다.
    static let livePhotosAsStills = "라이브 포토는 사진만 넣어요"
    static let bundledRawsLeftOut = "RAW와 함께 찍은 사진은 JPEG만 넣어요"
    static let videoRestarting = "앱을 벗어나서 이 영상은 처음부터 다시 줄여요"
    static let videoStopped = "앱을 벗어나 두 번 멈춰서 기다리고 있어요"
    static let notFound = "그 사이에 휴지통으로 갔거나 지워진 사진이에요"
    static let allGone = "고른 사진이 모두 휴지통에 있거나 지워져서 내보낼 수 없어요"
    static let outOfSpace = "저장 공간이 모자라서 멈추고, 만들던 파일은 모두 지웠어요"
    static let failed = "내보내지 못했어요. 다시 시도해 주세요"
    static let shareFailed = "공유하지 못했어요. 다시 시도해 주세요"
    static let copying = "원본을 받아 복사하는 중"
    static let copied = "사진을 복사했어요"
    static let copyUnavailable = "원본을 받지 못해 복사하지 않았어요"
    static let copyDamaged = "받은 파일이 저장한 원본과 달라 복사하지 않았어요"
    static let copyNotMade = "사진을 만들지 못해 복사하지 않았어요"
    static let copyOutOfSpace = "저장 공간이 모자라 복사하지 않았어요"
}

extension ExportSize {
    /// 만들어 봐야 아는 크기면 "약"을 붙인다.
    var text: String { (isEstimate ? "약 " : "") + bytes.byteText }
}
