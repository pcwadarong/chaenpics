import SwiftUI

/// 편집 화면의 사진과 자르기 틀. 돌리기, 반전, 각도를 입힌 사진(1-4의 ③까지) 위에 자르기 상자를 놓는다.
///
/// 상자의 귀퉁이와 변을 끌면 사진은 그대로 두고 상자만 바뀌고, 사진을 끌거나 두 손가락으로 벌리면 상자는 그대로 두고 사진이 움직인다.
/// 손을 떼면 자른 곳이 화면 가운데에 꽉 차게 부드럽게 맞춰진다. 움직임 줄이기를 켰으면 바로 맞춰진다.
///
/// 자르기 도구가 아니면(`isCropping`이 거짓) 틀과 손잡이를 숨기고 자른 곳만 보인다. 사진의 자리는 같아 도구를 오가도 사진이 뛰지 않는다.
struct CropCanvas: View {
    let image: UIImage
    let session: PhotoEditSession
    /// 이 각도로 그린다. 90도 돌리기가 270도에서 0도로 돌아갈 때 거꾸로 돌지 않게 화면이 이어 센 값이다(`PhotoEditScreen.rotation`).
    let rotation: Double
    var isCropping = true
    /// 입힐 색 보정. 0이 아닌 값만 있다.
    var color: [String: Int] = [:]

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// 끄는 동안 고정한 자리. 없으면 자른 곳에 맞춘 자리다.
    @State private var held: CropPlacement?
    /// 틀을 끌기 시작할 때의 자르기.
    @State private var resizeStart: PhotoEdit.Crop?
    /// 사진을 움직이는 동안 그대로 두는 상자(화면).
    @State private var movingBox: CGRect?
    @State private var lastShift = CGSize.zero
    @State private var lastZoom: CGFloat = 1
    @State private var isPanning = false
    @State private var isZooming = false

    /// 상자 둘레의 여백. 귀퉁이를 잡을 자리이고, 사진 앱처럼 사진이 화면 끝에 붙지 않게 한다.
    static let margin: CGFloat = 28
    private static let handleSize = Theme.Spacing.minTouchTarget
    private static let cornerLength: CGFloat = 22
    private static let cornerWidth: CGFloat = 3

    private var imageSize: CGSize { CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale) }
    private var frame: CGSize { session.edit.turnedSize(of: imageSize) }
    private var isAdjusting: Bool { held != nil }
    private var cropText: String {
        let crop = session.edit.crop
        return "가로 \(Int((crop.w * 100).rounded()))%, 세로 \(Int((crop.h * 100).rounded()))%"
    }

    var body: some View {
        GeometryReader { geometry in
            let area = CGRect(origin: .zero, size: geometry.size).insetBy(dx: Self.margin, dy: Self.margin)
            let placement = held ?? CropPlacement.fitting(session.edit.crop, frame: frame, in: area)
            let frameRect = placement.screenRect(CGRect(origin: .zero, size: frame))
            let box = placement.screenRect(session.edit.crop.rect(in: frame))
            ZStack(alignment: .topLeading) {
                photo(in: frameRect, scale: placement.scale)
                dimming(outside: box, size: geometry.size)
                if isCropping {
                    outline(box)
                    // 손으로 끄는 틀을 화면 낭독에서도 찾을 수 있게, 자른 크기를 읽어 준다.
                    Rectangle()
                        .fill(.clear)
                        .frame(width: box.width, height: box.height)
                        .accessibilityElement()
                        .accessibilityLabel("자르는 틀")
                        .accessibilityValue(cropText)
                        .offset(x: box.minX, y: box.minY)
                        .allowsHitTesting(false)
                    ForEach(CropHandle.all, id: \.self) { handle in
                        handleArea(handle, in: box, placement: placement)
                    }
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .contentShape(.rect)
            .gesture(pan(placement: placement, box: box))
            .simultaneousGesture(zoom(placement: placement, box: box))
            .allowsHitTesting(isCropping)
        }
        .clipped()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(isCropping ? "자르기" : "편집한 사진")
    }

    /// 돌리고 뒤집고 기울여 키운 사진을 틀 크기로 잘라 보인다. 반전은 맨 바깥에 두어 누를 때 뒤집히는 움직임으로 보인다.
    private func photo(in frameRect: CGRect, scale: CGFloat) -> some View {
        let edit = session.edit
        return ColorPhotoView(image: image, color: color)
            .frame(width: imageSize.width * scale, height: imageSize.height * scale)
            .rotationEffect(.degrees(rotation))
            .scaleEffect(edit.flip ? CGSize(width: -1, height: 1) : CGSize(width: 1, height: 1))
            .scaleEffect(edit.angleScale(in: frame))
            .position(x: frameRect.midX, y: frameRect.midY)
            .mask {
                Rectangle()
                    .frame(width: frameRect.width, height: frameRect.height)
                    .position(x: frameRect.midX, y: frameRect.midY)
            }
            .accessibilityHidden(true)
    }

    /// 상자 밖은 어둡게. 끄는 동안은 덜 어둡게 해서 잘려 나갈 곳도 보인다. 자르기 도구가 아니면 가려서 자른 곳만 보인다.
    private func dimming(outside box: CGRect, size: CGSize) -> some View {
        Path { path in
            path.addRect(CGRect(origin: .zero, size: size))
            path.addRect(box)
        }
        .fill(Color.black.opacity(isCropping ? (isAdjusting ? 0.45 : 0.7) : 1), style: FillStyle(eoFill: true))
        .allowsHitTesting(false)
    }

    private func outline(_ box: CGRect) -> some View {
        ZStack(alignment: .topLeading) {
            Rectangle()
                .stroke(.white.opacity(0.9), lineWidth: 1)
                .frame(width: box.width, height: box.height)
                .offset(x: box.minX, y: box.minY)
            if isAdjusting {
                // 3등분 선. 수평과 구도를 맞출 때 쓴다.
                Path { path in
                    for third in [1.0 / 3, 2.0 / 3] {
                        path.move(to: CGPoint(x: box.minX + box.width * third, y: box.minY))
                        path.addLine(to: CGPoint(x: box.minX + box.width * third, y: box.maxY))
                        path.move(to: CGPoint(x: box.minX, y: box.minY + box.height * third))
                        path.addLine(to: CGPoint(x: box.maxX, y: box.minY + box.height * third))
                    }
                }
                .stroke(.white.opacity(0.5), lineWidth: 0.5)
            }
            Path { path in
                let length = min(Self.cornerLength, box.width / 2, box.height / 2)
                for (corner, x, y) in [
                    (CGPoint(x: box.minX, y: box.minY), 1.0, 1.0), (CGPoint(x: box.maxX, y: box.minY), -1.0, 1.0),
                    (CGPoint(x: box.minX, y: box.maxY), 1.0, -1.0), (CGPoint(x: box.maxX, y: box.maxY), -1.0, -1.0),
                ] {
                    path.move(to: CGPoint(x: corner.x + length * x, y: corner.y))
                    path.addLine(to: corner)
                    path.addLine(to: CGPoint(x: corner.x, y: corner.y + length * y))
                }
            }
            .stroke(.white, style: StrokeStyle(lineWidth: Self.cornerWidth, lineCap: .square))
        }
        .allowsHitTesting(false)
    }

    /// 손가락이 잡는 자리. 귀퉁이는 44pt 네모, 변은 귀퉁이 사이의 44pt 띠다.
    private func handleArea(_ handle: CropHandle, in box: CGRect, placement: CropPlacement) -> some View {
        let size = Self.handleSize
        let along = (handle.left || handle.right) ? max(box.height - size, 0) : max(box.width - size, 0)
        let area = if handle.isCorner {
            CGSize(width: size, height: size)
        } else if handle.left || handle.right {
            CGSize(width: size, height: along)
        } else {
            CGSize(width: along, height: size)
        }
        let center = CGPoint(
            x: handle.left ? box.minX : handle.right ? box.maxX : box.midX,
            y: handle.top ? box.minY : handle.bottom ? box.maxY : box.midY
        )
        return Color.clear
            .contentShape(.rect)
            .frame(width: area.width, height: area.height)
            .position(center)
            .gesture(resize(handle, placement: placement))
            .accessibilityHidden(true)
    }

    private func resize(_ handle: CropHandle, placement: CropPlacement) -> some Gesture {
        DragGesture(minimumDistance: 1)
            .onChanged { value in
                let start = resizeStart ?? session.edit.crop
                if resizeStart == nil {
                    resizeStart = start
                    held = placement
                }
                let scale = (held ?? placement).scale
                let delta = CGSize(width: value.translation.width / scale, height: value.translation.height / scale)
                session.edit.crop = start.resized(handle, by: delta, aspect: session.ratio.aspect(in: frame), in: frame)
            }
            .onEnded { _ in
                resizeStart = nil
                settle()
            }
    }

    /// 한 손가락으로 끌면 사진이 따라온다. 두 손가락 벌리기와 함께 쓴다.
    private func pan(placement: CropPlacement, box: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 1)
            .onChanged { value in
                beginMoving(placement: placement, box: box)
                isPanning = true
                let step = CGSize(width: value.translation.width - lastShift.width, height: value.translation.height - lastShift.height)
                lastShift = value.translation
                move(zoom: 1, around: .zero, shift: step)
            }
            .onEnded { _ in
                isPanning = false
                lastShift = .zero
                if !isZooming { settle() }
            }
    }

    private func zoom(placement: CropPlacement, box: CGRect) -> some Gesture {
        MagnifyGesture()
            .onChanged { value in
                beginMoving(placement: placement, box: box)
                isZooming = true
                let step = value.magnification / lastZoom
                lastZoom = value.magnification
                move(zoom: step, around: value.startLocation, shift: .zero)
            }
            .onEnded { _ in
                isZooming = false
                lastZoom = 1
                if !isPanning { settle() }
            }
    }

    private func beginMoving(placement: CropPlacement, box: CGRect) {
        guard movingBox == nil else { return }
        held = placement
        movingBox = box
    }

    /// 상자는 그대로 두고 사진의 자리를 바꾼 뒤, 상자가 가리키는 곳을 자르기로 적는다.
    private func move(zoom: CGFloat, around anchor: CGPoint, shift: CGSize) {
        guard let current = held, let box = movingBox else { return }
        let next = current.moved(zoom: zoom, around: anchor, shift: shift, keeping: box, frame: frame)
        held = next
        session.edit.crop = next.crop(for: box, frame: frame)
    }

    /// 손을 떼면 자른 곳에 맞춘 자리로 돌아간다.
    private func settle() {
        movingBox = nil
        withAnimation(reduceMotion ? nil : .spring(duration: 0.35, bounce: 0)) { held = nil }
    }
}
