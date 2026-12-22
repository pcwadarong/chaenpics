import SwiftUI

/// 좌우로 넘기는 큰 사진. 한 장이 화면 폭을 채운다.
struct PhotoPager: View {
    let photoIds: [Photo.ID]
    @Binding var photoId: Photo.ID
    let thumbnails: LargeThumbnails
    let liveVideos: LiveVideos
    /// 사진 전체를 보여줄지. 아니면 자리를 가득 채우고 넘치는 부분을 자른다.
    let showsWholePhoto: Bool
    let photo: (Photo.ID) -> Photo?
    /// 장의 묶음에서 휴지통 밖에 있는 사진. RAW가 있으면 칸처럼 RAW 표시를 단다.
    var bundle: (Photo.ID) -> [Photo] = { _ in [] }
    let toggleSize: () -> Void

    var body: some View {
        Pager(ids: photoIds, selection: $photoId) { id in
            page(id)
                // 옆 장은 화면 밖에 있다. VoiceOver에서는 아래의 조절 동작으로 넘긴다.
                .accessibilityHidden(id != photoId)
        }
        .onAppear { thumbnails.show(photoId, in: photoIds) }
        .onChange(of: photoId) {
            thumbnails.show(photoId, in: photoIds)
            liveVideos.release()
        }
        .onDisappear {
            thumbnails.releaseAll()
            liveVideos.release()
        }
    }

    @ViewBuilder
    private func page(_ id: Photo.ID) -> some View {
        switch thumbnails.images[id] {
        case .loading, nil:
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.Colors.line)
                .accessibilityElement()
                .accessibilityLabel("\(spokenLabel(of: id)), 불러오는 중")
                .modifier(pageTurning(id))
        case .failed:
            VStack(spacing: 8) {
                Text("사진을 불러오지 못했어요")
                    .font(Theme.Fonts.body)
                    .foregroundStyle(Theme.Colors.ink)
                    .modifier(pageTurning(id))
                Button("사진 다시 불러오기") { thumbnails.retry(id) }
                    .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .padding(.bottom, 12)
            .background(Theme.Colors.line)
        case .loaded(let image):
            Button {
                // 길게 눌러 재생한 손을 떼도 버튼이 눌린다. 그 누름은 크게 보기를 바꾸지 않는다.
                if !liveVideos.ignoresTap(on: id) { toggleSize() }
            } label: {
                Color.clear
                    .overlay {
                        Image(uiImage: image)
                            .resizable()
                            .aspectRatio(contentMode: showsWholePhoto ? .fit : .fill)
                            .allowsHitTesting(false)
                    }
                    .overlay {
                        if liveVideos.isPlaying(id), case .loaded(let url) = liveVideos.video {
                            LiveVideoPlayer(url: url, fills: !showsWholePhoto) { liveVideos.finished(id) }
                        }
                    }
                    .clipped()
                    .overlay(alignment: .bottomTrailing) {
                        if let text = badgeText(of: id) {
                            MetaBadge(text: text)
                                .padding(12)
                        }
                    }
                    .contentShape(.rect)
            }
            .modifier(LivePhotoHold(photo: photo(id), videos: liveVideos))
            .accessibilityLabel(spokenLabel(of: id))
            .accessibilityHint(showsWholePhoto ? "두 번 탭하면 정보가 보여요" : "두 번 탭하면 크게 보여요")
            .modifier(pageTurning(id))
        }
    }

    /// 동영상은 길이, 라이브 포토는 LIVE. 영상을 받지 못했으면 그렇게 알리고, 다시 누르면 또 받는다.
    private func badgeText(of id: Photo.ID) -> String? {
        guard let photo = photo(id) else { return nil }
        if photo.hasLiveVideo && liveVideos.failed(id) { return "영상을 불러오지 못했어요" }
        let hasRaw = photo.isRaw || bundle(id).contains(where: \.isRaw)
        let parts = [photo.badgeText, hasRaw ? "RAW" : nil].compactMap(\.self)
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func pageTurning(_ id: Photo.ID) -> PageTurning {
        PageTurning(position: spokenPosition(of: id)) { move(by: $0) }
    }

    private func spokenLabel(of id: Photo.ID) -> String {
        guard let photo = photo(id) else { return "사진" }
        let bundleText = bundle(id).count > 1 ? ["RAW와 JPEG"] : photo.isRaw ? ["RAW"] : []
        return (bundleText + [photo.spokenSummary] + (photo.duration.map { [$0.spokenText] } ?? [])).joined(separator: ", ")
    }

    private func spokenPosition(of id: Photo.ID) -> String {
        guard let index = photoIds.firstIndex(of: id) else { return "" }
        return "\(photoIds.count.photoCountText) 중 \((index + 1).countText)번째"
    }

    private func move(by offset: Int) {
        guard let index = photoIds.firstIndex(of: photoId), photoIds.indices.contains(index + offset) else { return }
        photoId = photoIds[index + offset]
    }
}

/// 라이브 포토를 길게 누르는 동안 짧은 영상을 재생한다. 짧게 누르면 원래대로 크게 보기를 바꾼다.
/// 따로 제스처를 붙이지 않고 버튼이 눌린 상태를 본다. 제스처를 더하면 좌우로 넘길 때 버튼이 취소되지 않고 눌린다.
private struct LivePhotoHold: ViewModifier {
    let photo: Photo?
    let videos: LiveVideos

    func body(content: Content) -> some View {
        if let photo, photo.hasLiveVideo {
            content
                .buttonStyle(LivePhotoPress(photo: photo, videos: videos))
                .accessibilityAction(named: "라이브 포토 재생") { videos.playOnce(photo) }
        } else {
            content.buttonStyle(.plain)
        }
    }
}

/// 누른 채 `holdDelay`가 지나면 재생을 시작하고, 손을 떼거나 넘기느라 취소되면 멈춘다.
/// 재생하는 동안 사진이 흐려지지 않게 눌린 모양은 바꾸지 않는다.
private struct LivePhotoPress: ButtonStyle {
    let photo: Photo
    let videos: LiveVideos

    static let holdDelay = Duration.milliseconds(300)

    func makeBody(configuration: Configuration) -> some View {
        Pressed(label: configuration.label, isPressed: configuration.isPressed, photo: photo, videos: videos)
    }

    private struct Pressed<Label: View>: View {
        let label: Label
        let isPressed: Bool
        let photo: Photo
        let videos: LiveVideos

        @State private var isHolding = false

        var body: some View {
            label.task(id: isPressed) {
                if isPressed {
                    // 손을 떼면 이 일이 취소되어 재생하지 않는다.
                    try? await Task.sleep(for: LivePhotoPress.holdDelay)
                    guard !Task.isCancelled else { return }
                    isHolding = true
                    videos.hold(photo, true)
                } else if isHolding {
                    isHolding = false
                    videos.hold(photo, false)
                }
            }
        }
    }
}

/// 큰 사진을 읽는 중이거나 읽지 못한 장에서도 VoiceOver로 넘길 수 있게 한다.
private struct PageTurning: ViewModifier {
    let position: String
    let move: (Int) -> Void

    func body(content: Content) -> some View {
        content
            .accessibilityValue(position)
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: move(1)
                case .decrement: move(-1)
                @unknown default: break
                }
            }
    }
}
