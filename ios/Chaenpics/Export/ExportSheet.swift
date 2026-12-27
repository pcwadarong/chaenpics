import SwiftUI

/// 고른 사진의 화질과 저장 방식을 정해 파일로 만들고 공유하는 시트.
struct ExportSheet: View {
    @Bindable var form: ExportForm
    /// 사진을 클립보드에 넣었다. 시트는 스스로 닫히고, 띄운 쪽이 알림을 보인다.
    var onCopied: () -> Void = {}

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @FocusState private var isEdgeFocused: Bool
    @FocusState private var isPresetFocused: Bool

    var body: some View {
        SheetScaffold(title: form.title, subtitle: form.subtitle) {
            switch form.phase {
            case .choosing, .making, .copying: settings.disabled(!form.isChoosing)
            case .made(let report), .sharing(let report): ExportReportView(report: report)
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            Group {
                // 설정 아래에 두면 이름 칸과 같은 이름이 있다는 안내가 키보드에 가린다.
                if form.presetForm.isNaming { presetName } else { bar }
            }
            .sheetBarStyle()
        }
        .background {
            if case .sharing(let report) = form.phase {
                ShareSheet(files: report.result.files) { files, outcome in
                    if form.finishSharing(files, outcome) { dismiss() }
                }
            }
        }
        .loads(form.choices)
        .onChange(of: form.didCopy) { _, didCopy in
            guard didCopy else { return }
            onCopied()
            dismiss()
        }
        .onChange(of: scenePhase) { _, phase in form.activity.set(isActive: phase != .background) }
    }

    // MARK: 설정

    @ViewBuilder
    private var settings: some View {
        if form.copyTarget != nil { copyRow }
        section("화질") {
            AdaptiveStack(spacing: 6) {
                OptionCard(title: "원본", detail: "받은 그대로, 백업용", isSelected: !form.draft.isCompressed) {
                    form.draft.isCompressed = false
                }
                OptionCard(title: "압축", detail: "크기를 줄여서 JPG로", isSelected: form.draft.isCompressed) {
                    form.draft.isCompressed = true
                }
            }
            if !form.draft.isCompressed, form.hasEditedPhotos { editedPhotos }
            if form.draft.isCompressed { edge }
            if form.draft.isCompressed, form.hasVideos { video }
            if form.draft.isCompressed, form.hasLivePhotos { caption(ExportText.livePhotosAsStills) }
            if form.draft.isCompressed, form.hasBundledRaws { caption(ExportText.bundledRawsLeftOut) }
        }
        section("저장 방식") {
            AdaptiveStack(spacing: 6) {
                OptionCard(title: "각각 저장", detail: "사진 앱이나 파일 앱에", isSelected: !form.draft.isZip) {
                    form.draft.isZip = false
                }
                OptionCard(
                    title: "ZIP 하나로", detail: form.draft.keepsFolders ? "폴더 구조 그대로 묶기" : "폴더 없이 한데 묶기",
                    isSelected: form.draft.isZip
                ) {
                    form.draft.isZip = true
                }
            }
        }
        options
        presets
    }

    /// 아이폰 사진 앱 공유 시트의 "사진 복사"처럼, 설정을 고르지 않고 바로 끝나는 일이라 설정보다 위에 둔다.
    private var copyRow: some View {
        Button(action: form.copyPhoto) {
            OptionRow(title: "사진 복사") {
                if case .copying = form.phase {
                    ProgressView().tint(Theme.Colors.ink)
                } else {
                    Image(systemName: "doc.on.doc").font(Theme.Fonts.body).accessibilityHidden(true)
                }
            }
        }
        .buttonStyle(.plain)
        .card()
    }

    @ViewBuilder
    private var edge: some View {
        caption("긴 변 크기").padding(.top, 4)
        SegmentPicker(options: ExportDraft.Edge.options, selection: $form.draft.edge) { edge in
            switch edge {
            case .fixed(let maxEdge): String(maxEdge)
            case .custom: "직접"
            }
        }
        if form.draft.edge == .custom {
            OutlineTextField(label: "긴 변의 픽셀 수", text: $form.draft.customEdgeText)
                .keyboardType(.numberPad)
                .focused($isEdgeFocused)
                .onAppear { if form.draft.customEdgeText.isEmpty { isEdgeFocused = true } }
        }
    }

    /// 원본 화질에서 편집한 사진을 편집한 모습으로 넣을지, 받은 원본 그대로 넣을지. 압축은 늘 편집한 모습이다.
    @ViewBuilder
    private var editedPhotos: some View {
        caption("편집한 사진").padding(.top, 4)
        SegmentPicker(options: ExportSettings.EditedPhotos.allCases, selection: $form.draft.editedPhotos) {
            switch $0 {
            case .edited: "편집한 모습"
            case .originalFile: "원본 파일"
            }
        }
    }

    /// 영상은 사진의 긴 변과 따로 고른다.
    @ViewBuilder
    private var video: some View {
        caption("영상").padding(.top, 4)
        SegmentPicker(options: ExportSettings.Video.allCases, selection: $form.draft.video) { ExportForm.videoTitle($0) }
        if form.draft.video != .original { caption(ExportText.videosAfterPhotos) }
    }

    private var options: some View {
        VStack(spacing: 0) {
            if form.draft.isZip {
                OnOffRow(title: "폴더 구조 유지", isOn: $form.draft.keepsFolders)
                divider
            }
            OnOffRow(title: "바꾼 날짜를 파일에 쓰기", isOn: $form.draft.writesChangedDates)
            divider
            OnOffRow(title: "위치정보 빼기", isOn: $form.draft.removesLocation)
            divider
            naming
        }
        .card()
    }

    private var naming: some View {
        let example = form.photos.first.map(form.draft.exampleName) ?? ""

        return Menu {
            Picker("파일명", selection: $form.draft.naming) {
                Text("찍은 날짜와 시각").tag(ExportSettings.Naming.takenAt)
                Text("원래 파일 이름").tag(ExportSettings.Naming.original)
            }
        } label: {
            OptionRow(title: "파일명") {
                Text("\(example) ▾")
                    .centeredMetaFont()
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("파일명")
        .accessibilityValue("\(form.draft.naming == .takenAt ? "찍은 날짜와 시각" : "원래 파일 이름"), \(example)")
    }

    private var divider: some View { Theme.Colors.divider.frame(height: Theme.Shape.divider) }

    // MARK: 프리셋

    @ViewBuilder
    private var presets: some View {
        switch form.choices.state {
        case .loading: EmptyView()
        case .failed:
            section("프리셋") {
                caption("프리셋을 불러오지 못했어요")
                Button("다시 시도") { Task { await form.choices.retry() } }
                    .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget))
                    .disabled(form.choices.isLoading)
            }
        case .loaded(let choices):
            section("프리셋") {
                FlowLayout(spacing: 6) {
                    ForEach(choices.presets) { preset in
                        let isSelected = form.draft.settings == preset.settings
                        FilterChip(
                            title: preset.name, spokenTitle: "\(preset.name) 프리셋",
                            prominence: isSelected ? .selected : .normal, isSelected: isSelected
                        ) {
                            form.draft = ExportDraft(preset.settings)
                        }
                    }
                    FilterChip(title: "+ 지금 설정 저장", spokenTitle: "지금 설정을 프리셋으로 저장", prominence: .dashed, isSelected: false) {
                        form.presetForm.startNaming()
                    }
                    .disabled(form.draft.settings == nil || form.presetForm.isNaming)
                }
            }
        }
    }

    private var presetName: some View {
        @Bindable var preset = form.presetForm

        return VStack(alignment: .leading, spacing: 10) {
            if let errorMessage = preset.errorMessage { ErrorText(errorMessage) }
            AdaptiveStack(spacing: 6) {
                OutlineTextField(label: "프리셋 이름", text: $preset.name)
                    .focused($isPresetFocused)
                    .submitLabel(.done)
                    .onSubmit(savePreset)
                    .onAppear { isPresetFocused = true }
                Button(action: savePreset) {
                    Text(preset.isSaving ? "저장하는 중" : preset.isReplacing ? "바꾸기" : "저장")
                        .accessibilityLabel(preset.isReplacing ? "같은 이름의 프리셋 바꾸기" : "프리셋 저장")
                }
                .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget, prominence: .selected))
                .disabled(!preset.canSave || form.draft.settings == nil)
                Button("취소", action: preset.cancel)
                    .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget))
                    .disabled(preset.isSaving)
            }
        }
    }

    private func savePreset() {
        guard let settings = form.draft.settings else { return }
        _ = form.savePreset(settings)
    }

    // MARK: 아래 막대

    @ViewBuilder
    private var bar: some View {
        VStack(spacing: 8) {
            if let errorMessage = form.errorMessage {
                ErrorText(errorMessage).frame(maxWidth: .infinity, alignment: .leading)
            }
            switch form.phase {
            case .choosing:
                barText(form.summary)
                wideButton(form.makeTitle, .primary) {
                    isEdgeFocused = false
                    form.make()
                }
                .disabled(!form.canMake)
            case .making(let step):
                if let video = form.stoppedVideo {
                    barText("\(ExportText.videoStopped) · \(video.fileName)")
                    wideButton("다시 줄이기", .primary) { form.decideStoppedVideo(retry: true) }
                    wideButton("원본 화질로 넣기", .normal) { form.decideStoppedVideo(retry: false) }
                } else {
                    if let notice = form.makingNotice { barText(notice) }
                    barText(form.makingText(step: step))
                }
                wideButton("취소", .normal, action: form.cancel).disabled(form.isStopping)
            case .made(let report):
                if report.exportedCount > 0 {
                    wideButton(report.shareTitle, .primary, action: form.share)
                } else if form.waitingVideoCount > 0 {
                    wideButton("영상 \(form.waitingVideoCount.countText)개 줄이기", .primary, action: form.continueToVideos)
                }
                wideButton("설정 다시 고르기", .normal, action: form.chooseAgain)
            case .copying:
                barText(ExportText.copying)
                wideButton("취소", .normal, action: form.cancel)
            case .sharing:
                barText(form.waitingVideoCount > 0 ? "공유하는 중 · 다음은 영상 \(form.waitingVideoCount.countText)개" : "공유하는 중")
            }
        }
    }

    private func barText(_ text: String) -> some View {
        Text(text)
            .font(Theme.Fonts.meta())
            .foregroundStyle(Theme.Colors.pencil)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
    }

    private func wideButton(
        _ title: String, _ prominence: OutlineButtonStyle.Prominence, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) { Text(title).shrinksToMinimum(from: .subheadline).frame(maxWidth: .infinity) }
            .buttonStyle(OutlineButtonStyle(
                height: prominence == .primary ? Self.mainButtonHeight : Theme.Spacing.minTouchTarget,
                prominence: prominence, typeface: .body(Theme.Fonts.body.weight(.bold))
            ))
    }

    private static let mainButtonHeight: CGFloat = 52

    private func caption(_ text: String) -> some View {
        Text(text).font(Theme.Fonts.caption).foregroundStyle(Theme.Colors.pencil)
    }

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(Theme.Fonts.label.weight(.bold))
                .foregroundStyle(Theme.Colors.ink)
                .accessibilityAddTraits(.isHeader)
            content()
        }
    }
}

/// 다 만든 뒤, 공유하기 전에 빠진 사진과 고른 대로 되지 않은 것을 알린다.
private struct ExportReportView: View {
    let report: ExportReport

    var body: some View {
        // 일부만 만들었다는 글을 VoiceOver도 바로 읽는다.
        ErrorText(report.title).fontWeight(.bold)
        problems("넣지 못한 사진", report.missing)
        problems("넣었지만 알아 둘 것", report.notices)
    }

    @ViewBuilder
    private func problems(_ title: String, _ problems: [ExportReport.Problem]) -> some View {
        if !problems.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text(title)
                    .font(Theme.Fonts.label.weight(.bold))
                    .accessibilityAddTraits(.isHeader)
                ForEach(problems) { problem in
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(problem.message) · \(problem.fileNames.count.photoCountText)")
                            .font(Theme.Fonts.label)
                        Text(problem.fileNames.joined(separator: ", "))
                            .font(Theme.Fonts.meta())
                            .foregroundStyle(Theme.Colors.pencil)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .card()
                    .accessibilityElement(children: .combine)
                }
            }
            .foregroundStyle(Theme.Colors.ink)
        }
    }
}

/// 둘 중 하나를 고르는 큰 칸.
private struct OptionCard: View {
    let title: String
    let detail: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(Theme.Fonts.cardTitle)
                Text(detail).font(Theme.Fonts.caption)
            }
            .foregroundStyle(Theme.Colors.ink)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .card(fill: isSelected ? Theme.Colors.accent : Theme.Colors.white)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

extension EnvironmentValues {
    /// 사진을 내보내는 시트를 연다. 시트는 `exportsPhotos(from:)`를 단 바깥 화면이 띄워서, 부르는 화면은 상태를 들지 않는다.
    @Entry var exportPhotos: @MainActor ([Photo]) -> Void = { _ in }
}

extension View {
    /// 안의 모든 화면에서 `exportPhotos`로 내보내기 시트를 열 수 있게 한다.
    /// 시트에서 사진을 복사하면 시트가 닫힌 뒤 `onCopied`를 부른다.
    func exportsPhotos(from repository: any PhotoRepository, onCopied: @escaping () -> Void = {}) -> some View {
        modifier(ExportPresenting(repository: repository, onCopied: onCopied))
    }
}

private struct ExportPresenting: ViewModifier {
    let repository: any PhotoRepository
    let onCopied: () -> Void
    @State private var form: ExportForm?

    func body(content: Content) -> some View {
        content
            .environment(\.exportPhotos) { photos in
                guard !photos.isEmpty else { return }
                form = ExportForm(photos: photos, repository: repository)
            }
            .sheet(item: $form) { form in
                ExportSheet(form: form, onCopied: onCopied).onDisappear { form.close() }
            }
    }
}
