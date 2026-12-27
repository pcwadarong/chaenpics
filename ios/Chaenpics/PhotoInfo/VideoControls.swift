import SwiftUI

/// 사진 화면의 동영상 장 위에 놓는 재생 컨트롤. 아이폰 사진 앱처럼 가운데 재생 버튼, 아래에 지난 시간, 진행 막대, 남은 시간, 소리 켜고 끄기를 둔다.
/// 막대는 시스템 `UISlider`, 아이콘은 SF Symbol, 바탕은 iOS 26의 유리다(그 아래는 반투명 재료). 새 모양은 만들지 않는다.
/// 재생하는 동안 3초 손대지 않으면 숨고, 화면을 누르면 다시 나온다. VoiceOver를 켰으면 숨기지 않는다.
struct VideoControls: View {
    let photo: Photo
    let videos: PhotoVideos

    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    /// 재생 중 이만큼 손대지 않으면 컨트롤을 숨긴다(초).
    static let hideDelay = Duration.seconds(3)

    var body: some View {
        let isActive = videos.isActive(photo)
        ZStack {
            if isActive, videos.phase == .failed {
                failure
            } else if !isActive || videos.showsControls {
                centerButton(isActive: isActive)
            }
            if isActive, videos.phase == .ready, videos.showsControls {
                bar
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 12)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: videos.showsControls)
        .task(id: HideClock(touches: videos.touches, isPlaying: videos.isPlaying(photo), isScrubbing: videos.isScrubbing)) {
            guard !voiceOver, videos.isPlaying(photo), !videos.isScrubbing else { return }
            try? await Task.sleep(for: Self.hideDelay)
            guard !Task.isCancelled else { return }
            videos.hideControlsIfPlaying()
        }
    }

    private struct HideClock: Equatable {
        let touches: Int
        let isPlaying: Bool
        let isScrubbing: Bool
    }

    private func centerButton(isActive: Bool) -> some View {
        let isPlaying = videos.isPlaying(photo)
        let isWaiting = isActive && (videos.phase == .preparing || videos.player?.isWaiting == true)
        return Button {
            videos.toggle(photo)
        } label: {
            ZStack {
                if isWaiting {
                    ProgressView().tint(Theme.Colors.ink)
                } else {
                    Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 26, weight: .semibold))
                        .foregroundStyle(Theme.Colors.ink)
                }
            }
            .frame(width: 64, height: 64)
            .contentShape(.circle)
            .modifier(Glass(shape: Circle()))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isPlaying ? "일시 정지" : "재생")
        .accessibilityIdentifier("동영상 재생")
    }

    private var bar: some View {
        HStack(spacing: 10) {
            Text(Duration.milliseconds(videos.elapsedMs).clockText)
                .accessibilityHidden(true)
            ScrubSlider(
                value: Double(videos.elapsedMs), maximum: Double(max(1, videos.lengthMs)),
                began: videos.beginScrub, changed: { videos.scrub(to: Int($0)) }, ended: videos.endScrub
            )
            .frame(height: Theme.Spacing.minTouchTarget)
            .accessibilityLabel("재생 위치")
            .accessibilityValue(
                "\(Duration.milliseconds(videos.elapsedMs).spokenText), 전체 \(Duration.milliseconds(videos.lengthMs).spokenText)"
            )
            .accessibilityIdentifier("동영상 진행 막대")
            Text("-" + Duration.milliseconds(videos.remainingMs).clockText)
                .accessibilityHidden(true)
            Button {
                videos.isMuted.toggle()
            } label: {
                Image(systemName: videos.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .font(.system(size: 15, weight: .medium))
                    .frame(width: Theme.Spacing.minTouchTarget, height: Theme.Spacing.minTouchTarget)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(videos.isMuted ? "소리 켜기" : "소리 끄기")
        }
        .font(Theme.Fonts.meta(.small))
        .monospacedDigit()
        .foregroundStyle(Theme.Colors.ink)
        .padding(.leading, 14)
        .padding(.trailing, 2)
        .modifier(Glass(shape: Capsule()))
    }

    private var failure: some View {
        VStack(spacing: 8) {
            Text("동영상을 틀지 못했어요")
                .font(Theme.Fonts.body)
                .foregroundStyle(Theme.Colors.ink)
            Button("다시 시도") { videos.toggle(photo) }
                .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget))
        }
        .padding(12)
        .card()
    }
}

/// 사진 위에 뜨는 컨트롤의 바탕. 아래 막대와 같은 유리이고, iOS 26 아래에서는 반투명 재료다.
private struct Glass<S: Shape>: ViewModifier {
    let shape: S

    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content.glassEffect(.regular.interactive(), in: shape)
        } else {
            content.background(.ultraThinMaterial, in: shape)
        }
    }
}

/// 진행 막대. SwiftUI `Slider`는 장 넘기기 스크롤 안에서 끌기 끝을 알리지 않을 때가 있어(막대를 놓아도 장이 잠긴 채 남았다),
/// 손가락이 닿고 떨어지고 취소되는 것을 늘 알리는 `UISlider`를 쓴다. 닿자마자 알려 장이 넘어가기 전에 잠근다.
private struct ScrubSlider: UIViewRepresentable {
    let value: Double
    let maximum: Double
    let began: () -> Void
    let changed: (Double) -> Void
    let ended: () -> Void

    func makeUIView(context: Context) -> UISlider {
        let slider = UISlider()
        slider.minimumTrackTintColor = UIColor(Theme.Colors.ink)
        let coordinator = context.coordinator
        slider.addTarget(coordinator, action: #selector(Coordinator.began), for: .touchDown)
        slider.addTarget(coordinator, action: #selector(Coordinator.changed(_:)), for: .valueChanged)
        slider.addTarget(coordinator, action: #selector(Coordinator.ended), for: [.touchUpInside, .touchUpOutside, .touchCancel])
        return slider
    }

    func updateUIView(_ slider: UISlider, context: Context) {
        context.coordinator.parent = self
        slider.maximumValue = Float(maximum)
        // 끄는 동안은 손가락 자리를 따른다. 재생 위치로 되돌리면 막대가 떨린다.
        if !slider.isTracking { slider.value = Float(value) }
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    @MainActor
    final class Coordinator: NSObject {
        var parent: ScrubSlider

        init(parent: ScrubSlider) { self.parent = parent }

        @objc func began() { parent.began() }
        @objc func changed(_ slider: UISlider) { parent.changed(Double(slider.value)) }
        @objc func ended() { parent.ended() }
    }
}
