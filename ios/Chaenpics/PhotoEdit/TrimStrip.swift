import SwiftUI

/// 동영상 길이를 고르는 필름 줄. 아이폰 사진 앱의 동영상 편집처럼 양 끝의 손잡이를 끌어 앞뒤를 자르고,
/// 끄는 동안 그 순간의 화면을 위에 보인다. 손잡이 사이를 끌면 그 안에서 재생 위치를 옮긴다(docs/PHOTO_EDIT.md 6절 "동영상").
struct TrimStrip: View {
    @Binding var trim: VideoTrim
    let player: VideoEditPlayer

    /// 끌기 시작할 때의 값.
    @State private var dragStart: Int?

    static let height: CGFloat = 52
    static let handleWidth: CGFloat = 16

    var body: some View {
        HStack(spacing: 12) {
            Button {
                if player.isPlaying { player.pause() } else { player.play(trim) }
            } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.title3)
                    .frame(width: Theme.Spacing.minTouchTarget, height: Theme.Spacing.minTouchTarget)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.white)
            .accessibilityLabel(player.isPlaying ? "일시 정지" : "재생")
            VStack(spacing: 6) {
                Text(Duration.milliseconds(trim.lengthMs).clockText)
                    .font(Theme.Fonts.meta(.small))
                    .monospacedDigit()
                    .foregroundStyle(trim.isWhole ? .white : Theme.Colors.Fixed.accent)
                    .accessibilityHidden(true)
                GeometryReader { proxy in
                    strip(width: proxy.size.width)
                }
                .frame(height: Self.height)
            }
        }
    }

    private func strip(width: CGFloat) -> some View {
        let inner = max(1, width - Self.handleWidth * 2)
        let x = { (ms: Int) in Self.handleWidth + inner * CGFloat(ms) / CGFloat(trim.limitMs) }
        let startX = x(trim.startMs), endX = x(trim.endMs)
        return ZStack(alignment: .topLeading) {
            frames
                .frame(width: inner, height: Self.height)
                .clipped()
                .offset(x: Self.handleWidth)
                .accessibilityHidden(true)
            // 고르지 않은 앞뒤는 어둡게.
            Color.black.opacity(0.6)
                .frame(width: max(0, startX - Self.handleWidth), height: Self.height)
                .offset(x: Self.handleWidth)
            Color.black.opacity(0.6)
                .frame(width: max(0, Self.handleWidth + inner - endX), height: Self.height)
                .offset(x: endX)
            // 고른 범위의 위아래 테두리. 시스템 동영상 편집의 노란 틀 자리를 mint로 둔다.
            Rectangle()
                .strokeBorder(Theme.Colors.Fixed.accent, lineWidth: 3)
                .frame(width: endX - startX + Self.handleWidth * 2, height: Self.height)
                .offset(x: startX - Self.handleWidth)
                .allowsHitTesting(false)
            playhead(x: x(player.currentMs))
            handle(isStart: true, x: startX - Self.handleWidth, inner: inner)
            handle(isStart: false, x: endX, inner: inner)
        }
        .frame(width: width, height: Self.height, alignment: .topLeading)
        .contentShape(.rect)
        // 손잡이 사이를 끌면 그 안에서 재생 위치를 옮긴다.
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    let ms = Int(Double(value.location.x - Self.handleWidth) / Double(inner) * Double(trim.limitMs))
                    player.seek(to: min(max(ms, trim.startMs), trim.endMs))
                }
        )
    }

    private var frames: some View {
        HStack(spacing: 0) {
            ForEach(Array(player.frames.enumerated()), id: \.offset) { _, frame in
                Image(decorative: frame, scale: 1)
                    .resizable()
                    .scaledToFill()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
            }
        }
        .background(Color.white.opacity(0.12))
    }

    private func playhead(x: CGFloat) -> some View {
        Rectangle()
            .fill(.white)
            .frame(width: 2, height: Self.height + 8)
            .offset(x: x - 1, y: -4)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    /// 손잡이 하나. 잡는 자리는 44pt로 넓히되 그림은 16pt다.
    private func handle(isStart: Bool, x: CGFloat, inner: CGFloat) -> some View {
        Rectangle()
            .fill(Theme.Colors.Fixed.accent)
            .overlay {
                Image(systemName: isStart ? "chevron.compact.left" : "chevron.compact.right")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(Theme.Colors.Fixed.ink)
            }
            .frame(width: Self.handleWidth, height: Self.height)
            .frame(width: Theme.Spacing.minTouchTarget, height: Self.height + 16)
            .contentShape(.rect)
            .offset(x: x - (Theme.Spacing.minTouchTarget - Self.handleWidth) / 2, y: -8)
            .highPriorityGesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .global)
                    .onChanged { value in
                        let begin = dragStart ?? (isStart ? trim.startMs : trim.endMs)
                        dragStart = begin
                        let ms = begin + Int(Double(value.translation.width) / Double(inner) * Double(trim.limitMs))
                        move(isStart: isStart, to: ms)
                    }
                    .onEnded { _ in dragStart = nil }
            )
            .accessibilityElement()
            .accessibilityLabel(isStart ? "시작" : "끝")
            .accessibilityValue(Duration.milliseconds(isStart ? trim.startMs : trim.endMs).spokenText)
            .accessibilityAdjustableAction { direction in
                let now = isStart ? trim.startMs : trim.endMs
                move(isStart: isStart, to: now + (direction == .increment ? 1_000 : -1_000))
            }
            .accessibilityIdentifier(isStart ? "길이 시작" : "길이 끝")
    }

    /// 손잡이를 옮기고 그 순간의 화면을 보인다. 끝 손잡이는 끝 바로 앞의 화면이다. 끝 자체는 다음 화면의 시작이라 비어 보일 수 있다.
    private func move(isStart: Bool, to ms: Int) {
        if isStart {
            trim.moveStart(to: ms)
            player.seek(to: trim.startMs)
        } else {
            trim.moveEnd(to: ms)
            player.seek(to: max(trim.startMs, trim.endMs - 34))
        }
    }
}
