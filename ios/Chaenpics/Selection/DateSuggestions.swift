import SwiftUI

extension EnvironmentValues {
    /// 폰이 계산해 둔 사진 벡터를 읽는 장부. 앱이 서버를 고른 뒤 넣는다. 없으면 시기 추천이 사람과 장소만 본다.
    @Entry var analysisLedger: AnalysisLedger?
}

/// 날짜 바꾸기 시트의 "이때쯤인가요?". 날짜를 짐작한 사진일 때만 계산하고, 추천이 없으면 아무것도 그리지 않는다.
/// 줄을 누르면 달력만 그 날로 채운다. 저장은 원래 버튼이나 확인 막대가 한다.
struct DateSuggestions: View {
    let targets: [Photo]
    /// 지금 달력의 날. 같은 날인 줄에 고른 표시를 한다.
    let pickedDay: Date
    let isEnabled: Bool
    let repository: any PhotoRepository
    let pick: (Photo) -> Void

    @Environment(\.analysisLedger) private var ledger
    /// 계산한 대상과 결과를 함께 둔다. 늦게 끝난 계산이 다른 대상의 결과로 보이지 않게 그릴 때 대상을 다시 견준다.
    @State private var result: (targets: [Photo.ID], suggestions: [DateSuggestion])?
    @State private var viewing: ViewedFace?

    private var targetIds: [Photo.ID] { targets.map(\.id) }

    private var shown: [DateSuggestion] {
        guard let result, result.targets == targetIds else { return [] }
        return result.suggestions
    }

    var body: some View {
        // 추천이 없어도 비어 있는 이 상자는 남긴다. `Group`이면 안이 빌 때 `.task`를 붙일 곳이 없어 계산이 시작되지 않는다.
        VStack(alignment: .leading, spacing: 6) {
            if !shown.isEmpty {
                Text("이때쯤인가요?")
                    .font(Theme.Fonts.caption)
                    .foregroundStyle(Theme.Colors.pencil)
                    .accessibilityAddTraits(.isHeader)
                ForEach(shown) { suggestion in
                    row(suggestion)
                }
            }
        }
        // 고른 사진이 바뀌면 하던 계산을 멈추고 새로 한다. 시트가 닫혀도 멈춘다.
        .task(id: Key(targets: targets)) { await load() }
        .fullScreenCover(item: $viewing) { start in
            FaceViewer(
                members: shown.map { UnknownFace.Member(id: $0.id, photoId: $0.evidence.id, box: nil) },
                start: start.id, picked: nil, repository: repository,
                photo: { id in shown.first { $0.id == id }?.evidence }, purpose: "",
                spokenPosition: { index, count in "사진 \(count.countText)장 중 \(index.countText)번째" }
            )
        }
    }

    private func row(_ suggestion: DateSuggestion) -> some View {
        let evidence = suggestion.evidence
        let day = evidence.localDay(of: evidence.takenAt)
        let isPicked = evidence.localClock.gmtDay == pickedDay.gmtDay
        return HStack(spacing: 12) {
            Button { viewing = ViewedFace(id: evidence.id) } label: {
                ThumbnailView(photoId: evidence.id, editJson: evidence.editJson, repository: repository)
                    .frame(width: Theme.Spacing.minTouchTarget, height: Theme.Spacing.minTouchTarget)
                    .clipped()
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(DayText.withWeekday(day)) 사진 크게 보기")
            Button { pick(evidence) } label: {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(DayText.withWeekday(day))
                            .font(Theme.Fonts.meta(.large))
                            .foregroundStyle(Theme.Colors.ink)
                        Text(suggestion.reasons.map(\.title).joined(separator: " · "))
                            .font(Theme.Fonts.caption)
                            .foregroundStyle(Theme.Colors.pencil)
                    }
                    Spacer(minLength: 0)
                    if isPicked {
                        Image(systemName: "checkmark")
                            .font(Theme.Fonts.label.weight(.semibold))
                            .foregroundStyle(Theme.Colors.ink)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: Theme.Spacing.minTouchTarget, alignment: .leading)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isPicked ? .isSelected : [])
            .disabled(!isEnabled)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 6)
        .buttonCellFill()
    }

    /// 받아 둔 목록과 장부만 읽는다. 서버에 묻거나 분석을 새로 시작하지 않는다.
    private func load() async {
        let targets = targets
        let ids = targetIds
        guard !targets.isEmpty, targets.allSatisfy({ $0.dateCertainty == .guessed }) else {
            result = (ids, [])
            return
        }
        do {
            async let photos = repository.allPhotos()
            async let photoTags = repository.photoTags()
            async let tags = repository.tags()
            async let faces = repository.faceSpots()
            let library = try await (photos, photoTags, tags, faces)
            let peopleTags = Set(library.2.filter { $0.kind == .person || $0.kind == .pet }.map(\.id))
            let certainIds = library.0.filter { $0.dateCertainty == .certain }.map(\.id)
            let vectors = await ledger?.results(step: FeaturePrintAnalyzer.step, version: FeaturePrintAnalyzer.version, of: certainIds) ?? [:]
            try Task.checkCancellation()
            let work = Task.detached(priority: .userInitiated) {
                let index = DateEvidenceIndex(
                    photos: library.0, photoTags: library.1, faces: library.3, peopleTags: peopleTags, vectors: vectors
                )
                return try DateSuggester.suggestions(for: targets, in: index)
            }
            let suggestions = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
            try Task.checkCancellation()
            result = (ids, suggestions)
        } catch {
            // 추천은 덤이라, 읽지 못했거나 멈췄으면 칸을 숨긴다.
            if !Task.isCancelled { result = (ids, []) }
        }
    }

    /// 사진의 날짜가 바뀌면(저장, 다른 기기) 다시 계산한다.
    private struct Key: Hashable {
        let ids: [Photo.ID]
        let dates: [Date?]

        init(targets: [Photo]) {
            ids = targets.map(\.id)
            dates = targets.flatMap { [$0.takenAtOriginal, $0.takenAtOverride] }
        }
    }
}

extension DateSuggestionReason {
    var title: String {
        switch self {
        case .person: "같은 사람"
        case .place: "가까운 장소"
        case .scene: "닮은 장면"
        }
    }
}
