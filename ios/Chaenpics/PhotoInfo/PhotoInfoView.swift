import SwiftUI

/// 사진 아래의 정보. 시안의 순서대로 찍은 날, 태그, 메모, 링크, 필름과 폴더를 놓고 파일에서 온 값을 그 아래에 둔다.
struct PhotoInfoView: View {
    let info: PhotoInfo
    /// 얼굴 칸의 사진을 읽는다.
    let repository: any PhotoRepository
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
    /// 라이브를 끄거나(false) 다시 켠다(true). 장 수를 확인받는 시트를 연다.
    let turnLiveVideo: (Bool) -> Void
    /// 위치가 없을 때 같은 날 사진에서 빌려 올 장소. 비어 있으면 칸이 없다.
    var placeSuggestions: [BorrowedPlace] = []
    /// 장소를 고르고 확인받는 시트를 연다. 여기서는 저장하지 않는다.
    var borrowPlace: () -> Void = {}
    /// 폴더 줄을 누르면 옮기기 시트를 연다.
    var moveFolder: () -> Void = {}
    /// 이름 없는 얼굴을 눌렀다. 누구인지 고르는 시트를 연다.
    var nameFace: (PhotoFace) -> Void = { _ in }
    /// 이름 붙은 얼굴에 "이 사람이 아니에요"를 눌렀다.
    var unnameFace: (PhotoFace) -> Void = { _ in }
    /// "이 사람이 아니에요"를 보내는 중인 얼굴. 끝날 때까지 그 칸을 누르지 못한다.
    var unnamingFaceIds: Set<Face.ID> = []

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.openConnections) private var openConnections
    @Environment(\.showInDays) private var showInDays
    @State private var showsExif = false

    private var photo: Photo { info.photo }

    private static let chipHeight: CGFloat = 34
    /// 칩의 터치 영역은 44pt로 두고 간격은 보이는 크기로 맞춘다.
    private static let chipTouchInset = (chipHeight - Theme.Spacing.minTouchTarget) / 2

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            AdaptiveStack(spacing: 8) {
                Text("정보")
                    .font(Theme.Fonts.infoTitle)
                    .foregroundStyle(Theme.Colors.ink)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                Text("\(photo.fileName) · \(photo.bytes.byteText)")
                    .centeredMetaFont(.small)
                    .foregroundStyle(Theme.Colors.pencil)
            }
            dateCard
            tags
            memos
            links
            liveVideo
            placeSuggestion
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
                        .font(Theme.Fonts.meta(.xxLarge))
                        .foregroundStyle(Theme.Colors.ink)
                        // 좁은 폰에서 글자를 가장 크게 하면 날짜가 숫자 중간에서 줄이 바뀐다.
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: 0)
                if photo.takenAtOverride != nil {
                    Text("파일 날짜 \(DayText.dotted(photo.localDay(of: photo.takenAtOriginal)))")
                        .centeredMetaFont(.small)
                        .foregroundStyle(Theme.Colors.pencil)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            Theme.Colors.divider.frame(height: Theme.Shape.divider)
            let isStacked = dynamicTypeSize.isAccessibilitySize
            AdaptiveStack(spacing: 0) {
                Button(action: changeDate) { dateButtonLabel("날짜 바꾸기") }
                if let showInDays {
                    cellDivider(isStacked: isStacked)
                    // 앞뒤에 찍은 사진과 견줘 날짜를 찾는다. 사진 화면은 이 탭에 그대로 남는다.
                    Button { showInDays(photo.id) } label: { dateButtonLabel("날짜별에서 보기") }
                }
                if let roll = info.roll {
                    cellDivider(isStacked: isStacked)
                    Button {
                        changeRollDate(roll)
                    } label: {
                        dateButtonLabel("롤 \(roll.photos.count.photoCountText) 전부 바꾸기", fill: Theme.Colors.accent)
                            .fontWeight(.bold)
                    }
                }
            }
            .buttonStyle(.plain)
            .fixedSize(horizontal: false, vertical: true)
            if let dateChange {
                Theme.Colors.divider.frame(height: Theme.Shape.divider)
                dateUndo(dateChange)
            }
        }
        .card()
    }

    private func cellDivider(isStacked: Bool) -> some View {
        Theme.Colors.divider.frame(width: isStacked ? nil : Theme.Shape.divider, height: isStacked ? Theme.Shape.divider : nil)
    }

    private func dateUndo(_ change: DateChange) -> some View {
        UndoRow(message: change.summary, spokenTitle: "\(change.name) 되돌리기") { undoDateChange(change) }
    }

    private func dateButtonLabel(
        _ title: String, fill: Color = Theme.Colors.ink.opacity(OutlineButtonStyle.tint)
    ) -> some View {
        Text(title)
            .font(Theme.Fonts.label)
            .foregroundStyle(Theme.Colors.ink)
            .padding(.horizontal, 4)
            .frame(maxWidth: .infinity, minHeight: Theme.Spacing.minTouchTarget)
            .buttonCellFill(fill)
            .contentShape(.rect)
    }

    /// 얼굴 칸에 이름으로 나온 사람. 태그 칩에는 다시 두지 않는다.
    private var facePersonIds: Set<Tag.ID> { Set(info.faces.compactMap(\.person?.id)) }

    private var tags: some View {
        section("같이 나온 사람 · 태그") {
            if !info.faces.isEmpty {
                FlowLayout(spacing: Self.faceSpacing) {
                    ForEach(info.faces) { face in faceCell(face) }
                }
                .padding(.bottom, 4)
            }
            FlowLayout(spacing: 6) {
                ForEach(info.tags.filter { !facePersonIds.contains($0.id) }) { tag in
                    Button(tag.chipTitle) { openConnections(tag.id) }
                        .buttonStyle(OutlineButtonStyle(
                            height: Self.chipHeight, horizontalPadding: 10, typeface: .body(Theme.Fonts.label)
                        ))
                        .accessibilityHint("함께 나온 사진을 봐요")
                        .padding(.vertical, Self.chipTouchInset)
                }
                Button(action: changeTags) {
                    Text("+ 추가").accessibilityLabel("태그 추가")
                }
                .buttonStyle(OutlineButtonStyle(
                    height: Self.chipHeight, horizontalPadding: 10, prominence: .dashed, typeface: .body(Theme.Fonts.label)
                ))
                .padding(.vertical, Self.chipTouchInset)
            }
        }
    }

    private static let faceSize: CGFloat = 60
    private static let faceSpacing: CGFloat = 8

    /// 얼굴 하나. 이름이 있으면 그 이름, 없으면 "이름 붙이기"가 칸 아래에 있다. 이름 없는 얼굴은 인물 탭에서 묻는 얼굴처럼
    /// 얼굴에 민트 테두리를 둘러, 한 사진에 여럿이어도 어느 얼굴인지 보인다.
    @ViewBuilder
    private func faceCell(_ face: PhotoFace) -> some View {
        if let person = face.person {
            Menu {
                Button("\(person.name) 사진 보기") { openConnections(person.id) }
                Button("이 사람이 아니에요", role: .destructive) { unnameFace(face) }
            } label: {
                faceLabel(face, title: person.name)
            }
            .buttonStyle(.plain)
            .disabled(unnamingFaceIds.contains(face.id))
            .accessibilityLabel("\(person.name) 얼굴")
        } else {
            Button { nameFace(face) } label: { faceLabel(face, title: "이름 붙이기") }
                .buttonStyle(.plain)
                .accessibilityLabel(unnamedLabel(of: face))
                .accessibilityHint("누구인지 골라요")
        }
    }

    /// 이름 없는 얼굴이 여럿이면 왼쪽부터 번호를 붙여 VoiceOver가 서로 가른다.
    private func unnamedLabel(of face: PhotoFace) -> String {
        let unnamed = info.faces.filter { $0.person == nil }
        guard unnamed.count > 1, let index = unnamed.firstIndex(of: face) else { return "이름 없는 얼굴" }
        return "이름 없는 얼굴 \(index + 1)"
    }

    private func faceLabel(_ face: PhotoFace, title: String) -> some View {
        VStack(spacing: 4) {
            ThumbnailView(photoId: face.photoId, repository: repository, face: face.box, outlinesFace: face.person == nil)
                .frame(width: Self.faceSize, height: Self.faceSize)
                .clipped()
            Text(title)
                .font(Theme.Fonts.caption)
                .foregroundStyle(Theme.Colors.ink)
                .lineLimit(1)
                // "이름 붙이기"가 칸 폭을 조금 넘는다. 줄이지 않으면 끝이 잘리고, 칸을 넓히면 사진이 줄의 왼쪽 끝과 어긋난다.
                .minimumScaleFactor(0.85)
                .truncationMode(.tail)
        }
        // 칸 폭을 사진과 같게 두어 사진의 왼쪽 끝이 제목과 "+ 추가"의 왼쪽 끝과 맞는다.
        .frame(width: Self.faceSize)
        .contentShape(.rect)
    }

    private var memos: some View {
        section("메모") {
            MemoList(memos: info.memos, removed: removedMemo, isCard: true, edit: editMemo, undoRemoval: undoRemoval)
        }
    }

    private var links: some View {
        section("링크") {
            ForEach(info.links) { link in
                HStack(spacing: 0) {
                    openLink(link)
                    Theme.Colors.divider.frame(width: Theme.Shape.divider)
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
                .card()
            }
            AddAttachmentButton(title: "링크 추가", removed: removedLink) { editLink(nil) }
            if let removedLink { RemovalUndoRow(removed: removedLink, undo: undoRemoval) }
        }
    }

    private func openLink(_ link: PhotoLink) -> some View {
        Link(destination: link.url) {
            HStack(spacing: 8) {
                AdaptiveStack(spacing: 8) {
                    if let app = link.app {
                        Text(app)
                            .centeredMetaFont(.small)
                            // 글자를 가장 크게 하면 이름이 중간에서 꺾인다.
                            .lineLimit(1)
                            .shrinksToMinimum(from: .small)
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
                    .centeredMetaFont(.large)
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

    /// 라이브 포토와 라이브를 끈 사진에만 둔다. 영상이 지워진 뒤에는 보통 사진이라 없다.
    @ViewBuilder
    private var liveVideo: some View {
        if photo.hasLiveVideo || photo.canTurnLiveVideoOn {
            let isOff = photo.canTurnLiveVideoOn
            VStack(spacing: 0) {
                Text(photo.liveVideoNote(at: .now))
                    .font(Theme.Fonts.caption)
                    .foregroundStyle(Theme.Colors.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Theme.Colors.divider.frame(height: Theme.Shape.divider)
                Button { turnLiveVideo(isOff) } label: { dateButtonLabel(isOff ? "라이브 다시 켜기" : "라이브 끄기") }
                    .buttonStyle(.plain)
            }
            .card()
        }
    }

    /// 시안에 없다. 위치 없는 사진에 같은 날 사진의 장소를 제안한다. 라이브 칸과 같은 모양이다.
    @ViewBuilder
    private var placeSuggestion: some View {
        if let nearest = placeSuggestions.first {
            let isSplit = placeSuggestions.count > 1
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(isSplit ? "위치가 없어요. 같은 날 비슷한 때에 여러 곳에서 찍었어요" : "위치가 없어요. 같은 날 \(nearest.clock ?? "")에 찍은 사진의 장소는")
                        .font(Theme.Fonts.caption)
                        .foregroundStyle(Theme.Colors.pencil)
                    Text(isSplit ? placeSuggestions.map(\.title).joined(separator: " / ") : nearest.title)
                        .font(Theme.Fonts.label.weight(.bold))
                        .foregroundStyle(Theme.Colors.ink)
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
                Theme.Colors.divider.frame(height: Theme.Shape.divider)
                Button(action: borrowPlace) { dateButtonLabel(isSplit ? "장소 고르기" : "이 장소 쓰기") }
                    .buttonStyle(.plain)
            }
            .card()
        }
    }

    /// 폴더는 이름표를 붙여 다른 줄처럼 읽히게 하고, 누르면 옮긴다.
    private var filmAndFolder: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let film = photo.filmText { detail("필름", film).padding(.bottom, 8) }
            Button(action: moveFolder) {
                AdaptiveStack(spacing: dynamicTypeSize.isAccessibilitySize ? 2 : 12) {
                    Text("폴더")
                        .foregroundStyle(Theme.Colors.pencil)
                    Text(info.folderPath.joined(separator: " / "))
                        .foregroundStyle(Theme.Colors.ink)
                        .multilineTextAlignment(dynamicTypeSize.isAccessibilitySize ? .leading : .trailing)
                        .frame(maxWidth: .infinity, alignment: dynamicTypeSize.isAccessibilitySize ? .leading : .trailing)
                }
                .font(Theme.Fonts.meta(.small))
                .frame(minHeight: Theme.Spacing.minTouchTarget)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("폴더 \(info.folderPath.joined(separator: ", "))")
            .accessibilityHint("다른 폴더로 옮겨요")
            // 글자 위아래로 넓힌 터치 영역만큼 아래 줄과 벌어지지 않게 한다.
            .padding(.vertical, -10)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 10)
        .overlay(alignment: .top) { Theme.Colors.rule.frame(height: Theme.Shape.outline) }
    }

    private var fileDetails: some View {
        VStack(alignment: .leading, spacing: 8) {
            detail("출처", photo.source.label)
            detail("크기", "\(photo.width) × \(photo.height)")
            // 원본 파일은 그대로라 크기는 원본의 것이다. 편집한 것은 이 줄로 알린다(docs/PHOTO_EDIT.md 6절).
            if let edited = photo.editSummary { detail("편집", edited) }
            detail("위치", photo.locationText ?? "없음")
            if let exif = photo.exifJson, !exif.isEmpty {
                Button {
                    showsExif.toggle()
                } label: {
                    Text(showsExif ? "EXIF 원문 ▴" : "EXIF 원문 ▾")
                        .centeredMetaFont(.small)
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
        .font(Theme.Fonts.meta(.small))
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
                    .font(Theme.Fonts.meta(.small))
                    .foregroundStyle(Theme.Colors.ink)
                    .textSelection(.enabled)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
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

extension Photo {
    /// 사진 정보의 라이브 칸에 쓰는 글. 끈 사진이면 영상이 지워지기까지 남은 날을 센다.
    func liveVideoNote(at now: Date) -> String {
        guard let daysLeft = liveVideoDaysLeft(at: now) else { return "라이브 포토예요. 사진을 길게 누르면 짧은 영상이 나와요" }
        let erasing = daysLeft > 0 ? "\(daysLeft)일 뒤" : "곧"
        return "라이브를 껐어요. 다시 켜지 않으면 \(erasing) 영상이 지워져요"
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
