import UIKit
import Vision

/// 위젯 썸네일을 어디서 자를지 정한다. 사진은 위젯에 꽉 차게 잘려서, 가운데만 자르면 세로 사진의 얼굴이 중간 위젯 밖으로 나간다.
enum WidgetCrop {
    /// 얼굴들을 감싸는 상자. 좌표는 이미지 픽셀, 왼쪽 위가 원점이다. 얼굴이 없거나 찾지 못하면 nil이라 가운데를 자른다.
    /// 얼굴 탭과 같은 Vision 얼굴 사각형(`FaceDetectAnalyzer`)을 쓴다. 저장된 얼굴 위치는 원본 기준이라 편집해 돌리거나 자른
    /// 사진과 맞지 않아, 위젯에 그릴 이미지에서 다시 찾는다.
    /// 돌려 둔 이미지(`imageOrientation`이 `.up`이 아닌 것)는 좌표를 맞추지 않고 nil을 돌려준다. 앱이 그리는 썸네일은 모두 `.up`이다.
    static func focus(in image: UIImage) -> CGRect? {
        guard image.imageOrientation == .up, let cgImage = image.cgImage else { return nil }
        let request = VNDetectFaceRectanglesRequest()
        request.revision = FaceDetectAnalyzer.revision
        #if targetEnvironment(simulator)
        // 시뮬레이터의 GPU로는 얼굴 모델을 열지 못한다(`FaceDetectAnalyzer`와 같다). 폰에서는 iOS가 고르게 둔다.
        let cpu = try? request.supportedComputeStageDevices[.main]?.first { if case .cpu = $0 { true } else { false } }
        request.setComputeDevice(cpu ?? nil, for: .main)
        #endif
        guard (try? VNImageRequestHandler(cgImage: cgImage, orientation: .up).perform([request])) != nil else { return nil }
        let width = CGFloat(cgImage.width), height = CGFloat(cgImage.height)
        return FaceDetectAnalyzer.boxes(fromVision: (request.results ?? []).map(\.boundingBox))
            .map { CGRect(x: $0.x * width, y: $0.y * height, width: $0.width * width, height: $0.height * height) }
            .reduce(nil) { $0?.union($1) ?? $1 }
    }

    /// `size`에서 가로/세로가 `aspect`인 가장 큰 상자. `focus`의 가운데에 맞추되 이미지 밖으로 나가지 않게 민다.
    static func rect(in size: CGSize, aspect: CGFloat, focus: CGRect?) -> CGRect {
        let cropSize = size.width / size.height > aspect
            ? CGSize(width: size.height * aspect, height: size.height)
            : CGSize(width: size.width, height: size.width / aspect)
        let center = focus.map { CGPoint(x: $0.midX, y: $0.midY) } ?? CGPoint(x: size.width / 2, y: size.height / 2)
        let x = min(max(center.x - cropSize.width / 2, 0), size.width - cropSize.width)
        let y = min(max(center.y - cropSize.height / 2, 0), size.height - cropSize.height)
        return CGRect(origin: CGPoint(x: x, y: y), size: cropSize)
    }

    /// `image`에서 `crop`(픽셀) 부분을 `output` 픽셀 크기로 그린 JPEG.
    static func jpeg(_ image: UIImage, crop: CGRect, output: CGSize) -> Data? {
        guard crop.width > 0, crop.height > 0 else { return nil }
        let scale = output.width / crop.width
        let drawn = CGSize(width: image.size.width * image.scale * scale, height: image.size.height * image.scale * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: output, format: format).jpegData(withCompressionQuality: 0.8) { _ in
            image.draw(in: CGRect(origin: CGPoint(x: -crop.minX * scale, y: -crop.minY * scale), size: drawn))
        }
    }
}
