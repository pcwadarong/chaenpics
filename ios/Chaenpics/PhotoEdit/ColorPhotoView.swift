import CoreImage
import MetalKit
import SwiftUI

/// 편집 화면의 사진. 색 보정을 GPU에서 바로 화면에 그린다.
///
/// 눈금자를 미는 동안 값이 바뀔 때마다 그린다. 그림을 비트맵으로 받아 오지 않고(1600px 한 장에 시뮬레이터에서 70~90ms)
/// 화면의 버퍼에 바로 그려, 메인 스레드는 그릴 일을 GPU에 넘기기만 한다. 식과 필터는 목록, 크게 보기와 같은
/// `PhotoColor.applied(_:to:)`라 저장한 뒤의 모습과 같다.
///
/// 그리는 버퍼는 사진의 픽셀 크기로 두고 화면 크기에는 Core Animation이 맞춘다. 자르기 틀을 움직여 사진의
/// 화면 크기가 바뀌어도 다시 그리지 않는다.
struct ColorPhotoView: UIViewRepresentable {
    let image: UIImage
    let color: [String: Int]

    func makeCoordinator() -> Renderer { Renderer() }

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: context.coordinator.device)
        view.delegate = context.coordinator
        // CIRenderDestination이 버퍼에 쓴다.
        view.framebufferOnly = false
        view.isPaused = true
        view.enableSetNeedsDisplay = true
        view.autoResizeDrawable = false
        view.colorPixelFormat = .bgra8Unorm
        view.isOpaque = false
        view.backgroundColor = .clear
        view.layer.contentsGravity = .resize
        (view.layer as? CAMetalLayer)?.colorspace = PhotoColor.sRGB
        view.isUserInteractionEnabled = false
        view.accessibilityElementsHidden = true
        return view
    }

    func updateUIView(_ view: MTKView, context: Context) {
        guard context.coordinator.update(image: image, color: color) else { return }
        view.drawableSize = context.coordinator.pixelSize
        view.setNeedsDisplay()
    }

    final class Renderer: NSObject, MTKViewDelegate {
        let device = MTLCreateSystemDefaultDevice()
        private lazy var queue = device?.makeCommandQueue()
        private lazy var context = queue.map { CIContext(mtlCommandQueue: $0, options: [.cacheIntermediates: false]) }
        private var image: UIImage?
        private var source: CIImage?
        private var color: [String: Int] = [:]

        var pixelSize: CGSize { source?.extent.size ?? CGSize(width: 1, height: 1) }

        /// 그릴 것이 바뀌었으면 true다.
        func update(image: UIImage, color: [String: Int]) -> Bool {
            if self.image !== image {
                self.image = image
                source = PhotoEdit.upright(image).map { $0.transformed(by: CGAffineTransform(translationX: -$0.extent.minX, y: -$0.extent.minY)) }
            } else if self.color == color {
                return false
            }
            self.color = color
            return true
        }

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

        func draw(in view: MTKView) {
            guard let source, let context, let drawable = view.currentDrawable, let buffer = queue?.makeCommandBuffer() else { return }
            let output = color.values.contains { $0 != 0 } ? PhotoColor.applied(color, to: source) : source
            let size = view.drawableSize
            let destination = CIRenderDestination(
                width: Int(size.width), height: Int(size.height), pixelFormat: view.colorPixelFormat, commandBuffer: buffer
            ) { drawable.texture }
            destination.colorSpace = PhotoColor.sRGB
            // Metal 버퍼는 위가 원점이고 Core Image는 아래가 원점이다.
            destination.isFlipped = true
            _ = try? context.startTask(toRender: output.cropped(to: source.extent), to: destination)
            buffer.present(drawable)
            buffer.commit()
        }
    }
}
