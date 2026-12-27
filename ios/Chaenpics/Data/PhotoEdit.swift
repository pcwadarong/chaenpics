import CoreGraphics
import Foundation
import UIKit

/// `photos.edit_json`을 푼 값(docs/PHOTO_EDIT.md 1-2). 원본 파일은 그대로 두고 그릴 때만 입힌다.
///
/// 사진(`Photo.editJson`)과 캐시는 서버가 정규화한 글자를 그대로 들고, 그릴 때 `read(_:)`로 푼다.
/// `Photo`를 엄격한 타입으로 바로 풀면 한 장의 모르는 값 때문에 목록 한 페이지와 캐시 읽기가 통째로 실패한다(1-6).
struct PhotoEdit: Equatable, Sendable {
    /// 이 앱이 그릴 줄 아는 버전. 더 큰 버전은 그 사진만 원본으로 보인다.
    static let version = 1

    /// 화면 시계 방향 90도 몇 번(0~3).
    var turns = 0
    /// 좌우 반전.
    var flip = false
    /// 도. 화면 시계 방향이 +다(-45~45).
    var angle: Double = 0
    var crop = Crop.whole
    /// 0이 아닌 색 값만 있다. 그리는 일은 조각 4에서 더한다.
    var color: [String: Int] = [:]
    var trim: Trim?

    /// 돌리고 각도를 준 틀(1-4의 ③)에 대한 비율. 모두 0~1이다.
    struct Crop: Equatable, Sendable {
        var x: Double
        var y: Double
        var w: Double
        var h: Double

        static let whole = Crop(x: 0, y: 0, w: 1, h: 1)
    }

    struct Trim: Equatable, Sendable {
        var startMs: Int
        var endMs: Int
    }

    enum Reading: Equatable, Sendable {
        /// 편집이 없다.
        case original
        case edited(PhotoEdit)
        /// 앱이 모르는 버전이거나 풀리지 않는 값. 그 사진만 원본으로 보이고, 받은 글자는 그대로 둔다.
        case unreadable
    }

    static let colorKeys = ["brightness", "contrast", "saturation", "highlights", "shadows", "warmth"]

    /// 돌리기, 반전, 각도, 자르기 중 하나라도 있는지. 없으면 원본 썸네일을 그대로 쓴다.
    var changesGeometry: Bool { turns != 0 || flip || angle != 0 || crop != .whole }
}

// MARK: - 풀기

extension PhotoEdit {
    /// 서버가 준 글자를 푼다. 서버의 검사(1-2 표)와 같은 범위를 보고, 하나라도 어긋나면 `unreadable`이다.
    /// 모르는 키도 `unreadable`이다. 그 키가 그림을 바꾸는 값일 수 있어서 아는 것만 입혀 그리지 않는다.
    static func read(_ json: String?) -> Reading {
        guard let json else { return .original }
        guard let object = try? JSONSerialization.jsonObject(with: Data(json.utf8)),
              let root = object as? [String: Any],
              let version = integer(root["v"]), version == Self.version
        else { return .unreadable }
        return parse(root).map { .edited($0) } ?? .unreadable
    }

    private static func parse(_ root: [String: Any]) -> PhotoEdit? {
        let known: Set = ["v", "turns", "flip", "angle", "crop", "color", "trim"]
        guard Set(root.keys).isSubset(of: known) else { return nil }
        var edit = PhotoEdit()
        if let value = root["turns"] {
            guard let turns = integer(value), (0...3).contains(turns) else { return nil }
            edit.turns = turns
        }
        if let value = root["flip"] {
            guard let flip = boolean(value) else { return nil }
            edit.flip = flip
        }
        if let value = root["angle"] {
            guard let angle = number(value), (-45...45).contains(angle) else { return nil }
            edit.angle = angle
        }
        if let value = root["crop"] {
            guard let crop = parseCrop(value) else { return nil }
            edit.crop = crop
        }
        if let value = root["color"] {
            guard let color = value as? [String: Any], Set(color.keys).isSubset(of: colorKeys) else { return nil }
            for (key, value) in color {
                guard let amount = integer(value), (-100...100).contains(amount) else { return nil }
                if amount != 0 { edit.color[key] = amount }
            }
        }
        if let value = root["trim"] {
            guard let trim = value as? [String: Any], Set(trim.keys) == ["start_ms", "end_ms"],
                  let start = integer(trim["start_ms"]), let end = integer(trim["end_ms"]),
                  start >= 0, end - start >= 1000
            else { return nil }
            edit.trim = Trim(startMs: start, endMs: end)
        }
        return edit
    }

    private static func parseCrop(_ value: Any) -> Crop? {
        guard let crop = value as? [String: Any], Set(crop.keys) == ["x", "y", "w", "h"],
              let x = number(crop["x"]), let y = number(crop["y"]), let w = number(crop["w"]), let h = number(crop["h"])
        else { return nil }
        let unit = 0.0...1.0
        // 서버와 같은 여유(1-3의 1단계). 정규화한 값이라 실제로는 1을 넘지 않는다.
        let slack = 0.000001
        guard unit.contains(x), unit.contains(y), unit.contains(w), unit.contains(h), w > 0, h > 0,
              x + w <= 1 + slack, y + h <= 1 + slack
        else { return nil }
        return Crop(x: x, y: y, w: w, h: h)
    }

    /// JSON의 true/false만. `JSONSerialization`은 숫자와 참거짓을 모두 `NSNumber`로 줘서 종류를 따로 본다.
    private static func boolean(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
    }

    private static func number(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let double = number.doubleValue
        return double.isFinite ? double : nil
    }

    private static func integer(_ value: Any?) -> Int? {
        guard let double = number(value), double.rounded() == double, abs(double) < 1e15 else { return nil }
        return Int(double)
    }
}

extension Photo {
    /// 화면에 그릴 편집. 편집이 없으면 `original`이다.
    var edit: PhotoEdit.Reading { PhotoEdit.read(editJson) }

    /// 편집을 입혀 그리는지. 편집이 없거나, 앱이 모르는 편집이거나, 기하가 없는 편집이면 원본 그림 그대로다.
    var drawsEdit: Bool {
        guard case .edited(let edit) = edit else { return false }
        return edit.changesGeometry
    }
}

// MARK: - 기하 (docs/PHOTO_EDIT.md 1-4)

extension PhotoEdit {
    /// ② 90도를 돌린 뒤의 크기(W2×H2). ③의 틀도 이 크기다.
    func turnedSize(of size: CGSize) -> CGSize {
        turns % 2 == 1 ? CGSize(width: size.height, height: size.width) : size
    }

    /// ③에서 틀에 빈 귀퉁이가 없게 그림을 키우는 배율 `s`.
    func angleScale(in frame: CGSize) -> Double {
        guard frame.width > 0, frame.height > 0 else { return 1 }
        let theta = abs(angle) * .pi / 180
        return cos(theta) + sin(theta) * max(frame.width / frame.height, frame.height / frame.width)
    }

    /// ④까지 마친 그림의 크기. `size`와 같은 단위다(원본이면 원본 픽셀, 썸네일이면 썸네일 픽셀).
    func croppedSize(of size: CGSize) -> CGSize {
        let frame = turnedSize(of: size)
        return CGSize(width: crop.w * frame.width, height: crop.h * frame.height)
    }

    /// 방향을 적용한 원본의 점을 편집한 그림의 점으로 옮긴다. 화면 좌표(왼쪽 위 원점, y는 아래로)다.
    /// `CGAffineTransform(rotationAngle:)`은 y가 아래인 좌표에서 화면 시계 방향이라 `angle`을 그대로 넣는다.
    /// Core Image(y가 위)로 옮길 때는 부호가 바뀐다(1-4의 함정).
    func transform(for size: CGSize) -> CGAffineTransform {
        var transform = CGAffineTransform.identity
        // ① 좌우 반전: (x, y) → (W0 - x, y)
        if flip { transform = transform.concatenating(CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: size.width, ty: 0)) }
        // ② 90도 한 번: W×H의 (x, y) → H×W의 (H - y, x)
        var current = size
        for _ in 0..<turns {
            transform = transform.concatenating(CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: current.height, ty: 0))
            current = CGSize(width: current.height, height: current.width)
        }
        // ③ 틀 가운데 C를 중심으로 돌리고 s배 키운다: p = C + s·R(θ)·(q - C)
        if angle != 0 {
            let scale = angleScale(in: current)
            let center = CGPoint(x: current.width / 2, y: current.height / 2)
            transform = transform
                .concatenating(CGAffineTransform(translationX: -center.x, y: -center.y))
                .concatenating(CGAffineTransform(rotationAngle: angle * .pi / 180))
                .concatenating(CGAffineTransform(scaleX: scale, y: scale))
                .concatenating(CGAffineTransform(translationX: center.x, y: center.y))
        }
        // ④ 자르기: 틀의 (x·W2, y·H2)가 새 원점이다.
        return transform.concatenating(CGAffineTransform(translationX: -crop.x * current.width, y: -crop.y * current.height))
    }

    /// 편집한 그림의 네 꼭짓점이 원본의 어디인지. 왼쪽 위부터 시계 방향이다.
    func corners(in size: CGSize) -> [CGPoint] {
        let output = croppedSize(of: size)
        let back = transform(for: size).inverted()
        return [
            CGPoint.zero, CGPoint(x: output.width, y: 0), CGPoint(x: output.width, y: output.height), CGPoint(x: 0, y: output.height),
        ].map { $0.applying(back) }
    }
}

// MARK: - 그리기

extension PhotoEdit {
    /// 방향을 적용한 썸네일에 돌리기, 반전, 각도, 자르기를 입힌다. 색은 아직 입히지 않는다(조각 4).
    /// 기하가 없으면 그리지 않고 nil이다. 쓰는 쪽은 원본 썸네일을 그대로 쓴다.
    func rendered(_ image: UIImage) -> UIImage? {
        guard changesGeometry else { return nil }
        let size = CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
        guard size.width > 0, size.height > 0 else { return nil }
        let output = croppedSize(of: size)
        let pixels = CGSize(width: max(1, output.width.rounded()), height: max(1, output.height.rounded()))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let transform = transform(for: size)
        return UIGraphicsImageRenderer(size: pixels, format: format).image { context in
            context.cgContext.interpolationQuality = .high
            // 반올림한 크기에 맞춰 조금 늘인다. 1픽셀이 안 되는 차이라 비율은 그대로 보인다.
            context.cgContext.scaleBy(x: pixels.width / output.width, y: pixels.height / output.height)
            context.cgContext.concatenate(transform)
            image.draw(in: CGRect(origin: .zero, size: size))
        }
    }
}
