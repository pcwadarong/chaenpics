import SwiftUI

/// 사진 아래의 정보. 시안의 순서대로 찍은 날, 태그, 메모, 링크, 필름과 폴더를 놓고 파일에서 온 값을 그 아래에 둔다.
struct PhotoInfoView: View {
    let info: PhotoInfo
    let dateChange: DateChange?
    let changeDate: () -> Void
    let changeRollDate: (FilmRoll) -> Void
    let undoDateChange: (DateChange) -> Void
    let changeTags: () -> Void
    /// nil이면 새로 쓴다.
    let editMemo: (Memo?) -> Void
    let editLink: (PhotoLink?) -> Void
    let removedMemo: RemovedAttachment?
    let removedLink: RemovedAttachment?
    let undoRemoval: (RemovedAttachment) -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var showsExif = false

    private var photo: Photo { info.photo }

    private static let chipHeight: CGFloat = 34
    private static let addButtonHeight: CGFloat = 36

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            AdaptiveStack(spacing: 8) {
                Text("정보")
                    .font(Theme.Fonts.infoTitle)
                    .foregroundStyle(Theme.Colors.ink)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                Text("\(photo.fileName) · \(photo.bytes.byteText)")
                    .centeredMetaFont(11)
                    .foregroundStyle(Theme.Colors.pencil)
            }
            dateCard
            tags
            memos
            links
            filmAndFolder
            fileDetails
        }
        .padding(.horizontal, Theme.Spacing.screenMargin)
        .padding(.top, 14)
        .padding(.bottom, Theme.Spacing.screenMargin)
    }

    private var dateCard: some View {
        VStack(spacing: 0) {
            AdaptiveStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("찍은 날")
                        .font(Theme.Fonts.caption)
                        .foregroundStyle(Theme.Colors.pencil)
                    Text(DayText.dotted(photo.localDay(of: photo.takenAt)))
                        .font(Theme.Fonts.meta(18))
                        .foregroundStyle(Theme.Colors.ink)
                        // 좁은 폰에서 글자를 가장 크게 하면 날짜가 숫자 중간에서 줄이 바뀐다.
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: 0)
                if photo.takenAtOverride != nil {
                    Text("파일 날짜 \(DayText.dotted(photo.localDay(of: photo.takenAtOriginal)))")
                        .centeredMetaFont(11)
                        .foregroundStyle(Theme.Colors.pencil)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            Theme.Colors.ink.frame(height: Theme.Shape.outline)
            let isStacked = dynamicTypeSize.isAccessibilitySize
            AdaptiveStack(spacing: 0) {
                Button(action: changeDate) { dateButtonLabel("날짜 바꾸기") }
                if let roll = info.roll {
                    Theme.Colors.ink.frame(
                        width: isStacked ? nil : Theme.Shape.outline,
                        height: isStacked ? Theme.Shape.outline : nil
                    )
                    Button {
                        changeRollDate(roll)
                    } label: {
                        dateButtonLabel("롤 \(roll.photos.count.photoCountText) 전부 바꾸기")
                            .fontWeight(.bold)
                            .background(Theme.Colors.accent)
                    }
                }
            }
            .buttonStyle(.plain)
            .fixedSize(horizontal: false, vertical: true)
            if let dateChange {
                Theme.Colors.ink.frame(height: Theme.Shape.outline)
                dateUndo(dateChange)
            }
        }
        .outlined()
    }

    private func dateUndo(_ change: DateChange) -> some View {
        undoRow(change.summary, spokenTitle: "\(change.name) 되돌리기") { undoDateChange(change) }
    }

    private func undoRow(
        _ message: String, title: String = "되돌리기", spokenTitle: String, isDisabled: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        AdaptiveStack(spacing: 8) {
            Text(message)
                .font(Theme.Fonts.caption)
                .foregroundStyle(Theme.Colors.pencil)
            Spacer(minLength: 0)
            Button(action: action) {
                Text(title).accessibilityLabel(spokenTitle)
            }
            .buttonStyle(OutlineButtonStyle(height: 36))
            .disabled(isDisabled)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func dateButtonLabel(_ title: String) -> some View {
        Text(title)
            .font(Theme.Fonts.label)
            .foregroundStyle(Theme.Colors.ink)
            .padding(.horizontal, 4)
            .frame(maxWidth: .infinity, minHeight: Theme.Spacing.minTouchTarget)
            .contentShape(.rect)
    }

    private var tags: some View {
        section("같이 나온 사람 · 태그") {
            FlowLayout(spacing: 6) {
                ForEach(info.tags) { tag in
                    Text(tag.chipTitle)
                        .font(Theme.Fonts.label)
                        .foregroundStyle(Theme.Colors.ink)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .frame(minHeight: Self.chipHeight - Theme.Shape.outline * 2)
                        .outlined()
                }
                Button(action: changeTags) {
                    Text("+ 추가").accessibilityLabel("태그 추가")
                }
                .buttonStyle(OutlineButtonStyle(
                    height: Self.chipHeight, horizontalPadding: 10, prominence: .dashed, typeface: .body(Theme.Fonts.label)
                ))
                // 터치 영역은 44pt로 두고 간격은 보이는 크기로 맞춘다.
                .padding(.vertical, (Self.chipHeight - Theme.Spacing.minTouchTarget) / 2)
            }
        }
    }

    private var memos: some View {
        section("메모") {
            ForEach(info.memos) { memo in
                Button {
                    editMemo(memo)
                } label: {
                    Text(memo.body)
                        .font(Theme.Fonts.label)
                        .foregroundStyle(Theme.Colors.ink)
                        .multilineTextAlignment(.leading)
                        .lineSpacing(5)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .frame(
                            maxWidth: .infinity, minHeight: Theme.Spacing.minTouchTarget - Theme.Shape.outline * 2,
                            alignment: .leading
                        )
                        .outlined()
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityHint("두 번 탭하면 고칠 수 있어요")
                .disabled(removedMemo?.undo == .sending)
            }
            // 시안처럼 메모가 있으면 추가 버튼을 두지 않는다. 이어 쓸 것은 그 메모를 고쳐서 쓴다.
            if info.memos.isEmpty { addButton(removedMemo, title: "메모 추가") { editMemo(nil) } }
            if let removedMemo { removalUndo(removedMemo) }
        }
    }

    private var links: some View {
        section("링크") {
            ForEach(info.links) { link in
                HStack(spacing: 0) {
                    openLink(link)
                    Theme.Colors.ink.frame(width: Theme.Shape.outline)
                    Button {
                        editLink(link)
                    } label: {
                        Text("고치기")
                            .font(Theme.Fonts.caption)
                            .foregroundStyle(Theme.Colors.ink)
                            .padding(.horizontal, 10)
                            .frame(minWidth: Theme.Spacing.minTouchTarget, maxHeight: .infinity)
                            .contentShape(.rect)
                            .accessibilityLabel("\(link.title) 링크 고치기")
                    }
                    .buttonStyle(.plain)
                    .disabled(removedLink?.undo == .sending)
                }
                .fixedSize(horizontal: false, vertical: true)
                // 외곽선이 두 버튼의 위아래에 겹치게 해, 시안처럼 44pt로 두면서 터치 영역도 44pt를 지킨다.
                .padding(.vertical, -Theme.Shape.outline)
                .outlined()
            }
            addButton(removedLink, title: "링크 추가") { editLink(nil) }
            if let removedLink { removalUndo(removedLink) }
        }
    }

    private func openLink(_ link: PhotoLink) -> some View {
        Link(destination: link.url) {
            HStack(spacing: 8) {
                AdaptiveStack(spacing: 8) {
                    if let app = link.app {
                        Text(app)
                            .centeredMetaFont(11)
                            // 글자를 가장 크게 하면 이름이 중간에서 꺾인다.
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Theme.Colors.accent)
                            .overlay { Rectangle().strokeBorder(Theme.Colors.ink, lineWidth: Theme.Shape.divider) }
                    }
                    Text(link.title)
                        .font(Theme.Fonts.label)
                        .multilineTextAlignment(.leading)
                }
                .padding(.vertical, 4)
                Spacer(minLength: 0)
                // 글자로 그리라고 정하지 않으면 파란 이모지로 나온다.
                Text("↗\u{FE0E}")
                    .centeredMetaFont(13)
                    .accessibilityHidden(true)
            }
            .foregroundStyle(Theme.Colors.ink)
            .padding(.horizontal, 12)
            .frame(minHeight: Theme.Spacing.minTouchTarget)
            .contentShape(.rect)
        }
        // 저장할 때 막지만, 잘못 저장된 값이 다른 앱을 열지 않도록 열 때도 본다.
        .disabled(!link.url.isWebAddress)
    }

    /// 되돌리는 동안에는 같은 사진의 다음 변경을 막는다. 답이 오는 순서가 바뀌면 나중에 쓴 것이 화면에서 빠진다.
    private func addButton(_ removed: RemovedAttachment?, title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text("+ \(title)")
                .frame(maxWidth: .infinity)
                .accessibilityLabel(title)
        }
        .buttonStyle(OutlineButtonStyle(
            height: Self.addButtonHeight, prominence: .dashed, typeface: .body(Theme.Fonts.label)
        ))
        .padding(.vertical, (Self.addButtonHeight - Theme.Spacing.minTouchTarget) / 2)
        .disabled(removed?.undo == .sending)
    }

    private func removalUndo(_ removed: RemovedAttachment) -> some View {
        undoRow(
            removed.message, title: removed.undo == .sending ? "되돌리는 중" : "되돌리기",
            spokenTitle: "지운 \(removed.kind.name) 되돌리기", isDisabled: [.sending, .purging].contains(removed.undo)
        ) {
            undoRemoval(removed)
        }
        .outlined()
        // 글자만 바뀌면 VoiceOver는 알아채지 못한다.
        .onChange(of: removed.message) { _, message in AccessibilityNotification.Announcement(message).post() }
    }

    private var filmAndFolder: some View {
        AdaptiveStack(spacing: 12) {
            if let film = photo.filmText { Text(film) }
            Spacer(minLength: 0)
            Text(info.folderPath.joined(separator: " / "))
                .multilineTextAlignment(dynamicTypeSize.isAccessibilitySize ? .leading : .trailing)
                .accessibilityLabel("폴더 \(info.folderPath.joined(separator: ", "))")
        }
        .font(Theme.Fonts.meta(11))
        .foregroundStyle(Theme.Colors.pencil)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 10)
        .overlay(alignment: .top) { Theme.Colors.ink.frame(height: Theme.Shape.outline) }
    }

    private var fileDetails: some View {
        VStack(alignment: .leading, spacing: 8) {
            detail("출처", photo.source.label)
            detail("크기", "\(photo.width) × \(photo.height)")
            detail("위치", photo.locationText ?? "없음")
            if let exif = photo.exifJson, !exif.isEmpty {
                Button {
                    showsExif.toggle()
                } label: {
                    Text(showsExif ? "EXIF 원문 ▴" : "EXIF 원문 ▾")
                        .centeredMetaFont(11)
                        .foregroundStyle(Theme.Colors.ink)
                        .frame(minHeight: Theme.Spacing.minTouchTarget)
                        .contentShape(.rect)
                        .accessibilityLabel("EXIF 원문")
                }
                .buttonStyle(.plain)
                // 글자 위아래로 넓힌 터치 영역만큼 윗줄과 벌어지지 않게 한다.
                .padding(.top, -12)
                .accessibilityValue(showsExif ? "펼쳐짐" : "접힘")
                if showsExif { ExifText(text: exif) }
            } else {
                detail("EXIF 원문", "없음")
            }
        }
    }

    private func detail(_ label: String, _ value: String) -> some View {
        let isStacked = dynamicTypeSize.isAccessibilitySize
        return AdaptiveStack(spacing: isStacked ? 2 : 12) {
            Text(label)
                .foregroundStyle(Theme.Colors.pencil)
            Text(value)
                .foregroundStyle(Theme.Colors.ink)
                .multilineTextAlignment(isStacked ? .leading : .trailing)
                .frame(maxWidth: .infinity, alignment: isStacked ? .leading : .trailing)
        }
        .font(Theme.Fonts.meta(11))
        .accessibilityElement(children: .combine)
    }

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(Theme.Fonts.caption)
                .foregroundStyle(Theme.Colors.pencil)
                .accessibilityAddTraits(.isHeader)
            content()
        }
    }
}

/// EXIF 원문. 500KB까지 올 수 있어 한 덩어리로 그리면 화면이 멈춘다. 나눠서 보이는 만큼만 그린다.
private struct ExifText: View {
    private let chunks: [Substring]

    init(text: String) {
        chunks = text.chunks(ofCount: 1_000)
    }

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(chunks.indices, id: \.self) { index in
                Text(chunks[index])
                    .font(Theme.Fonts.meta(11))
                    .foregroundStyle(Theme.Colors.ink)
                    .textSelection(.enabled)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .outlined()
    }
}

extension String {
    /// 앞에서부터 `count`글자씩 나눈다. 이어 붙이면 원래 글과 같다.
    func chunks(ofCount count: Int) -> [Substring] {
        var chunks: [Substring] = []
        var rest = self[...]
        while !rest.isEmpty {
            chunks.append(rest.prefix(count))
            rest = rest.dropFirst(count)
        }
        return chunks
    }
}

extension Photo {
    /// "Portra 400 · 롤 07". 필름 사진이 아니면 nil이다.
    var filmText: String? {
        let parts = [filmStock, rollNo.map { "롤 \($0)" }].compactMap(\.self)
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// 장소 이름. 아직 이름을 찾지 못했으면 좌표를 보여준다. 위치가 없으면 nil이다.
    var locationText: String? {
        if let placeName { return placeName }
        return location.map { String(format: "%.4f, %.4f", $0.lat, $0.lng) }
    }
}

extension PhotoLink {
    /// 이름을 달지 않은 링크는 주소로 알아본다.
    var title: String { label ?? url.host() ?? url.absoluteString }
}

private extension Photo.Source {
    var label: String {
        switch self {
        case .photoLibrary: "사진 앱"
        case .filmScan: "필름 스캔"
        }
    }
}
