import SwiftUI
import VisionKit

/// 사진 화면에서 보고 있는 한 장의 글자를 읽는다(사진 앱의 "텍스트 인식 표시"). 폰 안의 VisionKit만 쓰고 사진을 밖으로 보내지 않는다.
/// 읽은 결과는 들고 있는 동안만 쓰고 저장하지 않는다. 넘기면 앞 장의 결과는 버린다.
@MainActor @Observable
final class LiveTextReader<Analysis: AnyObject> {
    /// 무엇을 읽었는지. 같은 사진이라도 편집을 바꾸거나 원본으로 바꿔 그리면 그림이 달라 다시 읽는다.
    struct Key: Equatable {
        let photoId: Photo.ID
        let image: ObjectIdentifier
    }

    private(set) var current: (key: Key, analysis: Analysis)?

    private let analyze: @MainActor (UIImage) async throws -> Analysis
    /// 장이 멈춘 뒤 이만큼 더 기다렸다 읽는다. 빠르게 여러 장을 넘길 때 지나가는 장을 읽지 않는다.
    private let settleDelay: Duration

    init(settleDelay: Duration = .milliseconds(300), analyze: @escaping @MainActor (UIImage) async throws -> Analysis) {
        self.settleDelay = settleDelay
        self.analyze = analyze
    }

    /// 지금 읽을 것. 넘어가는 중이거나, 그림을 아직 받지 못했거나, 동영상이거나, 글자를 읽지 못하는 기기면 nil이다.
    static func key(photo: Photo?, image: UIImage?, isTurning: Bool, isSupported: Bool) -> Key? {
        guard isSupported, !isTurning, let photo, let image else { return nil }
        guard photo.kind != .video, photo.kind != .screenRecording else { return nil }
        return Key(photoId: photo.id, image: ObjectIdentifier(image))
    }

    /// `key`의 결과. 다른 그림의 결과는 주지 않는다.
    func analysis(for key: Key?) -> Analysis? {
        guard let key, let current, current.key == key else { return nil }
        return current.analysis
    }

    /// `key`가 바뀔 때마다 부른다(`task(id:)`). 바뀌면 앞의 읽기는 취소되어 그 결과를 쓰지 않는다.
    /// nil(넘어가는 중)이면 들고 있는 결과를 두어, 넘기다 말고 돌아오면 다시 읽지 않는다.
    func read(_ key: Key?, image: UIImage?) async {
        guard let key, let image, current?.key != key else { return }
        current = nil
        try? await Task.sleep(for: settleDelay)
        guard !Task.isCancelled else { return }
        guard let analysis = try? await analyze(image), !Task.isCancelled else { return }
        current = (key, analysis)
    }
}

extension LiveTextReader where Analysis == ImageAnalysis {
    /// 기기가 글자 읽기를 지원하는지. 지원하지 않으면 읽지 않고 글자 버튼도 나오지 않는다.
    static var isSupported: Bool { ImageAnalyzer.isSupported }

    static func device() -> LiveTextReader<ImageAnalysis> {
        let analyzer = ImageAnalyzer()
        return LiveTextReader { image in
            var configuration = ImageAnalyzer.Configuration([.text])
            // 기기 언어와 상관없이 한국어와 영어를 읽는다.
            configuration.locales = ["ko-KR", "en-US"]
            return try await analyzer.analyze(image, configuration: configuration)
        }
    }
}

/// 그림이 글자 고르기 판 안의 어디에 그려졌는지. 판은 장 하나를 덮고, 그림은 `FittedImage`처럼 맞춘 뒤 확대만큼 키우고 옮긴다.
/// VisionKit은 판의 크기를 1로 본 비율로 받는다.
enum LiveTextLayout {
    static func contentsRect(image: CGSize, bounds: CGSize, fill: CGFloat, zoom: PhotoZoom) -> CGRect {
        guard image.width > 0, image.height > 0, bounds.width > 0, bounds.height > 0 else { return CGRect(x: 0, y: 0, width: 1, height: 1) }
        let fit = min(bounds.width / image.width, bounds.height / image.height)
        let cover = max(bounds.width / image.width, bounds.height / image.height)
        let scale = (fit + (cover - fit) * min(max(fill, 0), 1)) * zoom.scale
        let size = CGSize(width: image.width * scale, height: image.height * scale)
        let center = CGPoint(x: bounds.width / 2 + zoom.offset.width, y: bounds.height / 2 + zoom.offset.height)
        return CGRect(
            x: (center.x - size.width / 2) / bounds.width, y: (center.y - size.height / 2) / bounds.height,
            width: size.width / bounds.width, height: size.height / bounds.height
        )
    }
}

/// 장 위에 얹는 글자 고르기 판. 글자 위를 꾹 누르면 고르고 복사하며, 전화번호와 링크도 VisionKit의 동작 그대로다.
/// 글자가 없는 곳의 손가락은 받지 않아 아래 사진(누르기, 라이브 포토 길게 누르기)이 그대로 받는다.
/// 사진 앱처럼 라이브 포토도 글자 위를 누르면 글자를 고르고, 다른 곳을 누르면 재생한다.
struct LiveTextOverlay: UIViewRepresentable {
    let analysis: ImageAnalysis
    let imageSize: CGSize
    let fill: CGFloat
    let zoom: PhotoZoom
    /// 정보가 올라와 있거나 라이브 영상이 재생되는 동안은 글자 버튼을 숨기고 손가락도 받지 않는다.
    let isActive: Bool
    /// 아래 오른쪽에 LIVE, RAW 같은 표시가 있으면 글자 버튼을 그 위로 올린다.
    let hasBadge: Bool

    func makeUIView(context: Context) -> LiveTextView { LiveTextView() }

    func updateUIView(_ view: LiveTextView, context: Context) {
        view.update(
            analysis: analysis, isActive: isActive, hasBadge: hasBadge,
            layout: .init(image: imageSize, fill: fill, zoom: zoom)
        )
    }
}

final class LiveTextView: UIView, ImageAnalysisInteractionDelegate {
    struct Layout: Equatable {
        let image: CGSize
        let fill: CGFloat
        let zoom: PhotoZoom
    }

    private let interaction = ImageAnalysisInteraction()
    private var layout = Layout(image: .zero, fill: 0, zoom: PhotoZoom())
    private var isActive = false

    /// 표시(`MetaBadge`)는 사진 끝에서 12pt 안쪽에 한 줄 높이로 놓인다. 글자 버튼을 그 위로 띄울 만큼 올린다.
    private static let badgeClearance: CGFloat = 40
    private static let margin: CGFloat = 12

    init() {
        super.init(frame: .zero)
        backgroundColor = .clear
        interaction.delegate = self
        interaction.preferredInteractionTypes = []
        addInteraction(interaction)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("스토리보드를 쓰지 않는다") }

    func update(analysis: ImageAnalysis, isActive: Bool, hasBadge: Bool, layout: Layout) {
        // 같은 결과를 다시 넣으면 고른 글자가 풀린다.
        if interaction.analysis !== analysis { interaction.analysis = analysis }
        if self.layout != layout {
            self.layout = layout
            interaction.setContentsRectNeedsUpdate()
        }
        if self.isActive != isActive {
            self.isActive = isActive
            if !isActive {
                interaction.resetTextSelection()
                interaction.selectableItemsHighlighted = false
            }
            interaction.preferredInteractionTypes = isActive ? .automatic : []
            interaction.setSupplementaryInterfaceHidden(!isActive, animated: true)
        }
        // 그대로 두면 사진 끝에 붙는다. 표시처럼 끝에서 12pt 들인다.
        interaction.supplementaryInterfaceContentInsets = UIEdgeInsets(
            top: 0, left: 0, bottom: hasBadge ? Self.badgeClearance : Self.margin, right: Self.margin
        )
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        interaction.setContentsRectNeedsUpdate()
    }

    func contentsRect(for interaction: ImageAnalysisInteraction) -> CGRect {
        LiveTextLayout.contentsRect(image: layout.image, bounds: bounds.size, fill: layout.fill, zoom: layout.zoom)
    }

    /// 글자, 고른 글자, 글자 버튼 위의 손가락만 받는다. 나머지는 아래 사진으로 보낸다.
    /// 판을 덮는 손가락(넘기기, 벌리기, 두 번 누르기, 위아래 끌기)은 장 바깥(`Pager`)에 달려 있어 여기서 받아도 그대로 들어간다.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        // VisionKit은 판 전체를 덮는 뷰를 안에 깔아, 그 뷰가 걸렸는지로는 글자 위인지 알 수 없다.
        guard isActive else { return nil }
        let takes = interaction.hasActiveTextSelection || interaction.selectableItemsHighlighted
            || interaction.hasInteractiveItem(at: point) || interaction.hasSupplementaryInterface(at: point)
        return takes ? super.hitTest(point, with: event) : nil
    }
}
