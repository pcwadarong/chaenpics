import CoreGraphics

/// 자르기 틀의 비율. 저장하지 않고 편집 화면에서만 쓴다(서버에는 자른 결과만 간다).
enum CropRatio: Hashable, Sendable {
    case free
    /// 사진의 비율. 90도 돌리면 함께 돈다.
    case original
    case square
    /// 가로:세로.
    case fixed(Int, Int)

    /// 사진 앱의 비율 고르기처럼 자주 쓰는 것만 둔다. 가로와 세로를 따로 적어 돌리기 없이 고른다.
    static let choices: [CropRatio] = [
        .free, .original, .square, .fixed(4, 3), .fixed(3, 4), .fixed(3, 2), .fixed(2, 3), .fixed(16, 9), .fixed(9, 16),
    ]

    var title: String {
        switch self {
        case .free: "자유"
        case .original: "원본"
        case .square: "정사각형"
        case .fixed(let width, let height): "\(width):\(height)"
        }
    }

    /// 틀(1-4의 ③, W2×H2) 위에서 자른 그림의 가로/세로 픽셀 비. 자유면 nil이다.
    func aspect(in frame: CGSize) -> Double? {
        switch self {
        case .free: nil
        case .original: frame.height > 0 ? frame.width / frame.height : nil
        case .square: 1
        case .fixed(let width, let height): Double(width) / Double(height)
        }
    }

    /// 90도 돌린 뒤의 비율. 4:3으로 잘랐으면 돌린 뒤 3:4다.
    var turned: CropRatio {
        if case .fixed(let width, let height) = self { return .fixed(height, width) }
        return self
    }
}

/// 자르기 틀에서 끄는 곳. 귀퉁이는 두 변을 함께 옮긴다.
struct CropHandle: Hashable, Sendable {
    var left = false
    var right = false
    var top = false
    var bottom = false

    static let topLeft = CropHandle(left: true, top: true)
    static let topRight = CropHandle(right: true, top: true)
    static let bottomLeft = CropHandle(left: true, bottom: true)
    static let bottomRight = CropHandle(right: true, bottom: true)
    static let leftEdge = CropHandle(left: true)
    static let rightEdge = CropHandle(right: true)
    static let topEdge = CropHandle(top: true)
    static let bottomEdge = CropHandle(bottom: true)

    static let all: [CropHandle] = [.topLeft, .topRight, .bottomLeft, .bottomRight, .leftEdge, .rightEdge, .topEdge, .bottomEdge]

    var isCorner: Bool { (left || right) && (top || bottom) }

    var name: String {
        switch self {
        case .topLeft: "왼쪽 위 귀퉁이"
        case .topRight: "오른쪽 위 귀퉁이"
        case .bottomLeft: "왼쪽 아래 귀퉁이"
        case .bottomRight: "오른쪽 아래 귀퉁이"
        case .leftEdge: "왼쪽 변"
        case .rightEdge: "오른쪽 변"
        case .topEdge: "위쪽 변"
        default: "아래쪽 변"
        }
    }
}

extension PhotoEdit.Crop {
    /// 틀의 한 변에 대한 가장 작은 몫. 4000px 사진이면 200px이다. 더 작으면 손가락으로 틀을 다시 잡기 어렵다.
    static let minimumSide = 0.05

    /// 틀 크기의 픽셀 사각형.
    func rect(in frame: CGSize) -> CGRect {
        CGRect(x: x * frame.width, y: y * frame.height, width: w * frame.width, height: h * frame.height)
    }

    init(_ rect: CGRect, in frame: CGSize) {
        self.init(x: rect.minX / frame.width, y: rect.minY / frame.height, w: rect.width / frame.width, h: rect.height / frame.height)
    }

    /// 비율을 골랐을 때의 틀. 그 비율로 사진에 들어가는 가장 큰 틀을 지금 틀의 가운데에 두고, 넘치면 안으로 민다.
    func fitting(aspect: Double, in frame: CGSize) -> PhotoEdit.Crop {
        var size = CGSize(width: frame.width, height: frame.width / aspect)
        if size.height > frame.height { size = CGSize(width: frame.height * aspect, height: frame.height) }
        let center = CGPoint(x: (x + w / 2) * frame.width, y: (y + h / 2) * frame.height)
        let origin = CGPoint(
            x: min(max(center.x - size.width / 2, 0), frame.width - size.width),
            y: min(max(center.y - size.height / 2, 0), frame.height - size.height)
        )
        return PhotoEdit.Crop(CGRect(origin: origin, size: size), in: frame)
    }

    /// 끈 만큼 틀을 바꾼다. `delta`는 틀 크기(`frame`)의 픽셀이다. 반대쪽 변이나 귀퉁이는 그대로 두고,
    /// 사진 밖으로 나가거나 `minimumSide`보다 작아지지 않는다. 비율을 고정했으면 그 비율을 지킨다.
    func resized(_ handle: CropHandle, by delta: CGSize, aspect: Double?, in frame: CGSize) -> PhotoEdit.Crop {
        let start = rect(in: frame)
        let minimum = CGSize(width: Self.minimumSide * frame.width, height: Self.minimumSide * frame.height)
        guard let aspect else {
            var left = start.minX, right = start.maxX, top = start.minY, bottom = start.maxY
            if handle.left { left = min(max(start.minX + delta.width, 0), start.maxX - minimum.width) }
            if handle.right { right = max(min(start.maxX + delta.width, frame.width), start.minX + minimum.width) }
            if handle.top { top = min(max(start.minY + delta.height, 0), start.maxY - minimum.height) }
            if handle.bottom { bottom = max(min(start.maxY + delta.height, frame.height), start.minY + minimum.height) }
            return PhotoEdit.Crop(CGRect(x: left, y: top, width: right - left, height: bottom - top), in: frame)
        }
        // 너비로 정하고 높이는 비율로 따른다. 작아도 두 변이 모두 최소보다 크게, 커도 사진 안에 들게 너비를 자른다.
        let smallest = max(minimum.width, minimum.height * aspect)
        func clampedWidth(_ width: CGFloat, upTo largest: CGFloat) -> CGFloat {
            min(max(width, min(smallest, largest)), largest)
        }
        if handle.isCorner {
            let anchor = CGPoint(x: handle.left ? start.maxX : start.minX, y: handle.top ? start.maxY : start.minY)
            let width = handle.left ? anchor.x - (start.minX + delta.width) : start.maxX + delta.width - anchor.x
            let height = handle.top ? anchor.y - (start.minY + delta.height) : start.maxY + delta.height - anchor.y
            let roomX = handle.left ? anchor.x : frame.width - anchor.x
            let roomY = handle.top ? anchor.y : frame.height - anchor.y
            // 손가락이 더 많이 민 쪽을 따른다.
            let w = clampedWidth(max(width, height * aspect), upTo: min(roomX, roomY * aspect))
            let h = w / aspect
            return PhotoEdit.Crop(
                CGRect(x: handle.left ? anchor.x - w : anchor.x, y: handle.top ? anchor.y - h : anchor.y, width: w, height: h), in: frame
            )
        }
        if handle.left || handle.right {
            let anchorX = handle.left ? start.maxX : start.minX
            let width = handle.left ? anchorX - (start.minX + delta.width) : start.maxX + delta.width - anchorX
            let roomX = handle.left ? anchorX : frame.width - anchorX
            let roomY = 2 * min(start.midY, frame.height - start.midY)
            let w = clampedWidth(width, upTo: min(roomX, roomY * aspect))
            let h = w / aspect
            return PhotoEdit.Crop(CGRect(x: handle.left ? anchorX - w : anchorX, y: start.midY - h / 2, width: w, height: h), in: frame)
        }
        let anchorY = handle.top ? start.maxY : start.minY
        let height = handle.top ? anchorY - (start.minY + delta.height) : start.maxY + delta.height - anchorY
        let roomY = handle.top ? anchorY : frame.height - anchorY
        let roomX = 2 * min(start.midX, frame.width - start.midX)
        let w = clampedWidth(height * aspect, upTo: min(roomX, roomY * aspect))
        let h = w / aspect
        return PhotoEdit.Crop(CGRect(x: start.midX - w / 2, y: handle.top ? anchorY - h : anchorY, width: w, height: h), in: frame)
    }
}

/// 편집 화면에서 틀(1-4의 ③)이 화면의 어디에 얼마만 하게 놓였는지. 틀의 픽셀 p는 화면의 `origin + p × scale`이다.
struct CropPlacement: Equatable, Sendable {
    /// 틀 1픽셀이 화면의 몇 pt인지.
    var scale: CGFloat
    /// 틀의 왼쪽 위가 놓인 화면 자리.
    var origin: CGPoint

    /// 자른 곳이 `area`의 가운데에 꽉 차게 놓는다. 손을 떼면 이 자리로 맞춰진다.
    static func fitting(_ crop: PhotoEdit.Crop, frame: CGSize, in area: CGRect) -> CropPlacement {
        let cropped = crop.rect(in: frame)
        guard cropped.width > 0, cropped.height > 0 else { return CropPlacement(scale: 1, origin: area.origin) }
        let scale = min(area.width / cropped.width, area.height / cropped.height)
        return CropPlacement(
            scale: scale, origin: CGPoint(x: area.midX - cropped.midX * scale, y: area.midY - cropped.midY * scale)
        )
    }

    /// 틀의 픽셀 사각형이 놓인 화면 사각형.
    func screenRect(_ rect: CGRect) -> CGRect {
        CGRect(x: origin.x + rect.minX * scale, y: origin.y + rect.minY * scale, width: rect.width * scale, height: rect.height * scale)
    }

    /// 화면 사각형이 가리키는 틀의 픽셀 사각형.
    func frameRect(_ rect: CGRect) -> CGRect {
        CGRect(
            x: (rect.minX - origin.x) / scale, y: (rect.minY - origin.y) / scale, width: rect.width / scale, height: rect.height / scale
        )
    }

    /// 두 손가락으로 사진을 키우고(`zoom`배, `anchor`를 중심으로) 옮긴다(`shift`). 자르기 상자(`box`, 화면)는 그대로다.
    /// 상자가 사진 밖으로 나가지 않게, 상자 안의 사진이 `minimumSide`보다 작아지지 않게 막는다.
    func moved(zoom: CGFloat, around anchor: CGPoint, shift: CGSize, keeping box: CGRect, frame: CGSize) -> CropPlacement {
        let fewest = max(box.width / frame.width, box.height / frame.height)
        let most = min(box.width / (PhotoEdit.Crop.minimumSide * frame.width), box.height / (PhotoEdit.Crop.minimumSide * frame.height))
        let newScale = min(max(scale * zoom, fewest), max(most, fewest))
        let ratio = newScale / scale
        var origin = CGPoint(
            x: anchor.x - (anchor.x - self.origin.x) * ratio + shift.width,
            y: anchor.y - (anchor.y - self.origin.y) * ratio + shift.height
        )
        origin.x = min(max(origin.x, box.maxX - frame.width * newScale), box.minX)
        origin.y = min(max(origin.y, box.maxY - frame.height * newScale), box.minY)
        return CropPlacement(scale: newScale, origin: origin)
    }

    /// 상자가 가리키는 자르기. 사진 밖으로 조금 나간 것은 안으로 자른다.
    func crop(for box: CGRect, frame: CGSize) -> PhotoEdit.Crop {
        let inside = frameRect(box).intersection(CGRect(origin: .zero, size: frame))
        guard !inside.isNull, inside.width > 0, inside.height > 0 else { return .whole }
        return PhotoEdit.Crop(inside, in: frame)
    }
}
