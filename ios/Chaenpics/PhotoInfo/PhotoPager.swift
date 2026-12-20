import SwiftUI

/// 좌우로 넘기는 큰 사진. 한 장이 화면 폭을 채운다.
struct PhotoPager: View {
    let photoIds: [Photo.ID]
    @Binding var photoId: Photo.ID
    let thumbnails: LargeThumbnails
    /// 사진 전체를 보여줄지. 아니면 자리를 가득 채우고 넘치는 부분을 자른다.
    let showsWholePhoto: Bool
    let photo: (Photo.ID) -> Photo?
    let toggleSize: () -> Void

    var body: some View {
        Pager(ids: photoIds, selection: $photoId) { id in
            page(id)
                // 옆 장은 화면 밖에 있다. VoiceOver에서는 아래의 조절 동작으로 넘긴다.
                .accessibilityHidden(id != photoId)
        }
        .onAppear { thumbnails.show(photoId, in: photoIds) }
        .onChange(of: photoId) { thumbnails.show(photoId, in: photoIds) }
        .onDisappear { thumbnails.releaseAll() }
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
            Button(action: toggleSize) {
                Color.clear
                    .overlay {
                        Image(uiImage: image)
                            .resizable()
                            .aspectRatio(contentMode: showsWholePhoto ? .fit : .fill)
                            .allowsHitTesting(false)
                    }
                    .clipped()
                    .overlay(alignment: .bottomTrailing) {
                        if let duration = photo(id)?.duration {
                            MetaBadge(text: duration.clockText)
                                .padding(12)
                        }
                    }
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(spokenLabel(of: id))
            .accessibilityHint(showsWholePhoto ? "두 번 탭하면 정보가 보여요" : "두 번 탭하면 크게 보여요")
            .modifier(pageTurning(id))
        }
    }

    private func pageTurning(_ id: Photo.ID) -> PageTurning {
        PageTurning(position: spokenPosition(of: id)) { move(by: $0) }
    }

    private func spokenLabel(of id: Photo.ID) -> String {
        guard let photo = photo(id) else { return "사진" }
        return ([photo.spokenSummary] + (photo.duration.map { [$0.spokenText] } ?? [])).joined(separator: ", ")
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
