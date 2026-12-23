import PhotosUI
import SwiftUI

/// 사진 앱에서 가져오기. 무엇을 가져올지 고르고, 올리는 상태와 실패한 사진을 본다.
/// 시안이 없어 `docs/DESIGN.md`의 토큰과 공용 컴포넌트로 만들었다(#15 Q6).
struct ImportScreen: View {
    /// 서버를 쓰는 빌드에만 있다.
    let model: ImportModel?
    var network: NetworkPathWatch?

    var body: some View {
        if let model {
            ImportContent(model: model, network: network ?? NetworkPathWatch())
        } else {
            SubScreen(title: "가져오기") {
                MessageText("목데이터 빌드에는 올릴 서버가 없어서 가져올 수 없어요")
            }
        }
    }
}

private struct ImportContent: View {
    @Bindable var model: ImportModel

    @State private var source = ImportModel.Source.new
    @State private var periodStart = Calendar.current.date(byAdding: .day, value: -6, to: .now) ?? .now
    @State private var periodEnd = Date.now
    @State private var picked: [PhotosPickerItem] = []
    @State private var confirming: ImportModel.Confirmation?
    @State private var deleting: DeleteFromLibraryForm?
    @State private var filmForm: FilmImportForm?
    @State var network: NetworkPathWatch
    @AppStorage(UploadSettings.wifiOnlyKey) private var wifiOnly = UploadSettings.wifiOnlyDefault
    @Environment(\.openURL) private var openURL

    /// 실패 목록은 이만큼만 보인다. 다시 올리기는 전부에 한다.
    private static let listLimit = 30

    private var period: DateInterval { ImportModel.period(from: periodStart, to: periodEnd) }
    private var pickedIds: [LibraryAsset.ID] { picked.compactMap(\.itemIdentifier) }

    var body: some View {
        VStack(spacing: 0) {
            SubScreen(title: "가져오기", meta: meta) {
                VStack(alignment: .leading, spacing: 0) {
                    if model.isStoreDamaged {
                        ErrorText("업로드 기록을 읽지 못해서 가져오기를 멈췄어요. 기록 파일은 그대로 두었어요")
                            .padding(.bottom, 16)
                    }
                    if model.access?.canRead == true, !model.filmScans.isEmpty {
                        section { filmScans }
                            .padding(.bottom, 32)
                    }
                    // 여러 뷰를 묶은 조각에 바로 여백을 주면 안의 뷰마다 붙는다. 한 덩어리로 감싼 뒤 준다.
                    section { chooser }
                    section { uploads }
                        .padding(.top, 32)
                    if model.canDeleteFromLibrary, model.summary.recorded > 0 {
                        section { deleteFromLibrary }
                            .padding(.top, 32)
                    }
                    if !model.failedItems.isEmpty {
                        section { failed }
                            .padding(.top, 32)
                    }
                    if !model.stoppedItems.isEmpty {
                        section { stopped }
                            .padding(.top, 32)
                    }
                }
                .padding(.horizontal, Theme.Spacing.screenMargin)
            }
            if let notice = model.notice {
                if model.lastAdded.isEmpty {
                    SaveNotice(message: notice, buttonTitle: "확인") { model.dismissNotice() }
                } else {
                    SaveNotice(message: notice, buttonTitle: "되돌리기", action: { Task { await model.undoAdd() } }) {
                        model.dismissNotice()
                    }
                }
            }
        }
        .sheet(item: $confirming) { ImportConfirmSheet(model: model, confirmation: $0) }
        .sheet(item: $deleting) { DeleteFromLibrarySheet(form: $0) }
        .sheet(item: $filmForm) { FilmImportSheet(model: model, form: $0) }
        // 켜고 넣은 사진이 다 끝나면 묻는다. 다른 시트가 떠 있으면 닫힌 뒤에, 화면을 나가 있었으면 돌아왔을 때 묻는다.
        .task(id: isDeletionPromptDue) {
            if isDeletionPromptDue { deleting = model.takeDeletionPrompt() }
        }
        .task { await model.load() }
        .task { await model.watch() }
        .task(id: period) { if source == .period { await model.countPeriod(period) } }
        .onChange(of: source) {
            Task {
                switch source {
                case .new: await model.countNew()
                case .period: await model.countPeriod(period)
                case .picked: await model.countPicked(pickedIds)
                }
            }
        }
        // 옛 결과는 Task를 만들기 전에 지운다. Task가 돌기 전에 누르면 옛 선택이 확인 시트에 들어간다.
        .onChange(of: picked) {
            model.forgetPicked()
            Task { await model.countPicked(pickedIds) }
        }
        .onChange(of: period) { model.forgetPeriod() }
        .onChange(of: wifiOnly) { UploadCenter.shared?.wifiOnlyChanged() }
    }

    private var isDeletionPromptDue: Bool {
        model.isDeletionPromptReady && confirming == nil && deleting == nil && filmForm == nil
    }

    private var meta: String {
        let summary = model.summary
        return "올림 확인 \(summary.recorded.photoCountText) · 건너뛴 중복 \(summary.duplicatesSkipped.photoCountText)"
    }

    // MARK: 필름 스캔

    /// 새 사진 중 필름 스캔으로 보이는 묶음. "새 사진"으로 가져오면 롤 정보 없이 일반 사진으로 들어간다.
    @ViewBuilder
    private var filmScans: some View {
        sectionTitle("필름 스캔")
        ForEach(model.filmScans, id: \.itemIds) { batch in
            VStack(alignment: .leading, spacing: 8) {
                Text("촬영 정보 없는 사진 \(batch.items.count.photoCountText)이 한꺼번에 들어왔어요")
                    .font(Theme.Fonts.body)
                    .foregroundStyle(Theme.Colors.ink)
                    .fixedSize(horizontal: false, vertical: true)
                wideButton("필름으로 가져오기", prominence: .primary) {
                    filmForm = await model.filmImportForm(for: batch)
                }
                .disabled(!model.canAdd)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .outlined()
        }
    }

    // MARK: 고르기

    @ViewBuilder
    private var chooser: some View {
        sectionTitle("가져올 사진")
        switch model.access {
        case nil:
            ProgressView().frame(maxWidth: .infinity, minHeight: Theme.Spacing.minTouchTarget)
        case .notDetermined:
            explanation("사진 앱의 사진을 읽으려면 허용이 필요해요")
            wideButton("사진 접근 허용", prominence: .primary) { await model.requestAccess() }
        case .denied:
            explanation("사진 접근이 꺼져 있어요. 설정 앱에서 Chaenpics의 사진 접근을 켜 주세요")
            wideButton("설정 열기") {
                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            }
        case .authorized, .limited:
            if model.access == .limited { explanation("사진 앱에서 허용한 사진만 보여요") }
            SegmentPicker(options: ImportModel.Source.allCases, selection: $source, title: \.title)
                .padding(.top, 4)
            VStack(alignment: .leading, spacing: 0) {
                switch source {
                case .new: newPhotos
                case .period: periodPhotos
                case .picked: pickedPhotos
                }
            }
            .padding(.top, 12)
        }
    }

    @ViewBuilder
    private var newPhotos: some View {
        explanation("사진 앱에 있지만 아직 가져오지 않은 사진이에요")
        candidates(model.newPhotos, total: nil)
    }

    @ViewBuilder
    private var periodPhotos: some View {
        VStack(spacing: 0) {
            OptionRow(title: "시작") { dayPicker("시작", $periodStart) }
            divider
            OptionRow(title: "끝") { dayPicker("끝", $periodEnd) }
        }
        .outlined()
        section { candidates(model.periodPhotos, total: "이 기간") }
            .padding(.top, 12)
    }

    @ViewBuilder
    private var pickedPhotos: some View {
        PhotosPicker(selection: $picked, matching: .any(of: [.images, .videos]), photoLibrary: .shared()) {
            Text(picked.isEmpty ? "사진 앱에서 고르기" : "다시 고르기")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget))
        if !picked.isEmpty {
            section { candidates(model.pickedPhotos, total: "고른 사진") }
                .padding(.top, 12)
        }
    }

    /// 몇 장 중 몇 장이 새 사진인지와 가져오기 버튼. 버튼은 확인 시트를 연다.
    @ViewBuilder
    private func candidates(_ candidates: ImportModel.Candidates?, total: String?) -> some View {
        let fresh = candidates?.fresh.count ?? 0
        let counted = candidates.map { candidates in
            total.map { "\($0) \(candidates.total.photoCountText) · 새 사진 \(fresh.photoCountText)" }
                ?? "새 사진 \(fresh.photoCountText)"
        }
        Text(counted ?? (model.isServerUnknown ? "서버 목록을 받지 못해 셀 수 없어요" : "세는 중"))
            .font(Theme.Fonts.meta(.large))
            .foregroundStyle(Theme.Colors.ink)
        wideButton(model.isAdding ? "넣는 중" : "\(fresh.photoCountText) 가져오기", prominence: .primary) {
            confirming = model.confirmation(for: candidates)
        }
            .disabled(fresh == 0 || !model.canAdd)
            .padding(.top, 8)
    }

    private func dayPicker(_ title: String, _ day: Binding<Date>) -> some View {
        DatePicker(title, selection: day, in: ...Date.now, displayedComponents: .date)
            .labelsHidden()
            .tint(Theme.Colors.ink)
            .environment(\.locale, Locale(identifier: "ko_KR"))
    }

    // MARK: 올리기

    @ViewBuilder
    private var uploads: some View {
        let summary = model.summary
        let progress = model.progress

        sectionTitle("올리기")
        VStack(spacing: 0) {
            OnOffRow(title: "와이파이에서만 올리기", isOn: $wifiOnly)
        }
        .outlined()
        Text(UploadStatus(remaining: summary.pending, wifiOnly: wifiOnly, path: network.path).text)
            .font(Theme.Fonts.body.weight(.bold))
            .foregroundStyle(Theme.Colors.ink)
            .padding(.top, 16)
        if progress.total > 0 {
            ProgressBar(done: progress.done, total: progress.total)
                .padding(.top, 8)
        }
        VStack(spacing: 0) {
            countRow("올림 확인", summary.recorded)
            divider
            countRow("건너뛴 중복", summary.duplicatesSkipped)
            divider
            countRow("실패", summary.failed)
            divider
            countRow("올릴 수 없음", summary.notUploadable)
        }
        .outlined()
        .padding(.top, 16)
    }

    private func countRow(_ title: String, _ count: Int) -> some View {
        OptionRow(title: title) {
            Text(count.photoCountText).centeredMetaFont()
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: 사진 앱에서 지우기

    @ViewBuilder
    private var deleteFromLibrary: some View {
        sectionTitle("사진 앱에서 지우기")
        explanation("서버에 원본이 있다고 확인한 사진만 지워요. 누르면 서버에서 다시 확인하고 장 수를 보여 줘요")
        wideButton("지울 사진 확인하기") { deleting = model.deletionForm() }
            .disabled(model.isStoreDamaged)
    }

    // MARK: 실패

    @ViewBuilder
    private var failed: some View {
        let items = model.failedItems

        AdaptiveStack(spacing: 8) {
            sectionTitle("실패한 사진 \(items.count.photoCountText)")
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("다시 올리기") { Task { await model.retryFailed() } }
                .buttonStyle(OutlineButtonStyle(height: 36, prominence: .primary))
                .disabled(model.isStoreDamaged)
        }
        itemList(items) { item in
            if case let .failed(failure, _) = item.state { failure.text } else { "" }
        } actions: { _ in EmptyView() }
    }

    @ViewBuilder
    private var stopped: some View {
        let items = model.stoppedItems

        sectionTitle("올릴 수 없는 사진 \(items.count.photoCountText)")
        explanation(items.stoppedExplanation)
        itemList(items) { item in
            if case let .notUploadable(reason) = item.state { reason.text } else { "" }
        } actions: { item in
            if item.canRetryStopped {
                Button("다시 시도") { Task { await model.retryStopped(item.id) } }
                    .buttonStyle(OutlineButtonStyle(height: 32))
            }
            Button("치우기") { Task { await model.remove(item.id) } }
                .buttonStyle(OutlineButtonStyle(height: 32))
        }
        .disabled(model.isStoreDamaged)
    }

    private func itemList<Actions: View>(
        _ items: [UploadItem], reason: @escaping (UploadItem) -> String, @ViewBuilder actions: @escaping (UploadItem) -> Actions
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(items.prefix(Self.listLimit).enumerated()), id: \.element.id) { index, item in
                if index > 0 { divider }
                AdaptiveStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.asset.label)
                            .font(Theme.Fonts.meta(.small))
                            .foregroundStyle(Theme.Colors.pencil)
                        Text(reason(item))
                            .font(Theme.Fonts.label)
                            .foregroundStyle(Theme.Colors.ink)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .combine)
                    actions(item)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
            if items.count > Self.listLimit {
                divider
                Text("외 \((items.count - Self.listLimit).photoCountText)")
                    .font(Theme.Fonts.label)
                    .foregroundStyle(Theme.Colors.pencil)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
            }
        }
        .background(Theme.Colors.white)
        .outlined()
        .padding(.top, 8)
    }

    // MARK: 조각

    private func section<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 0, content: content)
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(Theme.Fonts.label.weight(.bold))
            .foregroundStyle(Theme.Colors.ink)
            .accessibilityAddTraits(.isHeader)
            .padding(.bottom, 8)
    }

    private func explanation(_ text: String) -> some View {
        Text(text)
            .font(Theme.Fonts.caption)
            .foregroundStyle(Theme.Colors.pencil)
            .padding(.bottom, 8)
    }

    private func wideButton(
        _ title: String, prominence: OutlineButtonStyle.Prominence = .normal, action: @escaping () async -> Void
    ) -> some View {
        Button {
            Task { await action() }
        } label: {
            Text(title).frame(maxWidth: .infinity)
        }
        .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget, prominence: prominence))
    }

    private var divider: some View { Theme.Colors.line.frame(height: Theme.Shape.divider) }
}

/// 이번 묶음에서 끝난 장 수. 칸을 ink로 채운다.
private struct ProgressBar: View {
    let done: Int
    let total: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            GeometryReader { geometry in
                Theme.Colors.ink
                    .frame(width: geometry.size.width * CGFloat(done) / CGFloat(max(total, 1)))
            }
            .frame(height: 10)
            .background(Theme.Colors.white)
            .outlined()
            Text("\(total.photoCountText) 중 \(done.photoCountText) 끝")
                .font(Theme.Fonts.meta(.small))
                .foregroundStyle(Theme.Colors.pencil)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("진행률")
        .accessibilityValue("\(total.photoCountText) 중 \(done.photoCountText) 끝")
    }
}

extension LibraryAsset {
    /// 실패한 사진을 가리키는 줄. 사진 앱의 썸네일을 따로 읽지 않고 찍은 때와 종류로 알아보게 한다.
    var label: String {
        let kind = switch kind {
        case .photo: "사진"
        case .live: "라이브 포토"
        case .video: "동영상"
        case .screenshot: "스크린샷"
        case .screenRecording: "화면 기록"
        case .filmScan: "필름 스캔"
        }
        guard let takenAt else { return kind }
        let style = Date.FormatStyle(date: .numeric, time: .shortened, locale: Locale(identifier: "ko_KR"))
        return "\(takenAt.formatted(style)) · \(kind)"
    }
}
