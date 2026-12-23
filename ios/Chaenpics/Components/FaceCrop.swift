import CoreGraphics

/// 얼굴 타일에 보일 사진의 범위.
enum FaceCrop {
    /// 얼굴 위아래·양옆에 둘 여유. 얼굴 크기에 대한 비율이라, 얼굴이 타일의 절반쯤을 차지한다.
    static let margin = 0.5

    /// 사진(`imageSize`) 안에서 잘라 보일 사각형. 폭과 높이의 비율은 타일의 비율(`aspect`, 폭 ÷ 높이)이고 사진 밖으로 나가지 않는다.
    /// 얼굴 위치를 모르거나 사진과 겹치는 넓이가 없으면 nil이고, 그때는 사진 전체를 보여준다.
    static func rect(of box: FaceBox?, in imageSize: CGSize, aspect: CGFloat) -> CGRect? {
        guard let box, [box.x, box.y, box.width, box.height].allSatisfy(\.isFinite),
              imageSize.width > 0, imageSize.height > 0, aspect.isFinite, aspect > 0 else { return nil }
        let bounds = CGRect(origin: .zero, size: imageSize)
        let face = CGRect(
            x: box.x * imageSize.width, y: box.y * imageSize.height,
            width: box.width * imageSize.width, height: box.height * imageSize.height
        )
        .intersection(bounds)
        guard !face.isNull, face.width > 0, face.height > 0 else { return nil }

        var width = face.width * (1 + 2 * margin)
        var height = face.height * (1 + 2 * margin)
        if width / height < aspect { width = height * aspect } else { height = width / aspect }
        // 얼굴이 사진에 비해 크면 여유를 줄여서라도 사진 안에 둔다.
        let shrink = min(1, imageSize.width / width, imageSize.height / height)
        width *= shrink
        height *= shrink
        // 가장자리의 얼굴은 가운데에서 비켜도 사진 밖의 빈 곳을 보이지 않게 안으로 민다.
        let x = min(max(face.midX - width / 2, 0), imageSize.width - width)
        let y = min(max(face.midY - height / 2, 0), imageSize.height - height)
        return CGRect(x: x, y: y, width: width, height: height)
    }
}
