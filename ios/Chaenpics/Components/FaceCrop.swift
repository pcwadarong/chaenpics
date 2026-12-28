import CoreGraphics

/// 얼굴 타일에 보일 사진의 범위.
enum FaceCrop {
    /// 얼굴 위아래·양옆에 둘 여유. 얼굴 크기에 대한 비율이다. 0.5배면 둘이 붙어 선 사진에서 옆 얼굴이 통째로 들어와
    /// 어느 얼굴을 묻는지 몰랐다. 이마와 턱이 잘리지 않을 만큼만 남긴다.
    static let margin = 0.25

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

    /// 잘라 보인 칸 안에서 얼굴이 놓인 자리. 칸의 폭과 높이를 1로 친 비율이다.
    /// 가장자리의 얼굴은 잘린 곳이 가운데에서 비켜 있어 얼굴도 칸 가운데에 있지 않다. 칸 밖으로 나간 부분은 자른다.
    static func outline(of box: FaceBox, in imageSize: CGSize, crop: CGRect) -> CGRect? {
        guard crop.width > 0, crop.height > 0 else { return nil }
        let face = CGRect(
            x: (box.x * imageSize.width - crop.minX) / crop.width,
            y: (box.y * imageSize.height - crop.minY) / crop.height,
            width: box.width * imageSize.width / crop.width,
            height: box.height * imageSize.height / crop.height
        )
        .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard !face.isNull, face.width > 0, face.height > 0 else { return nil }
        return face
    }
}
