import SwiftUI

/// 시안 10 필름 스캔 가져오기. 롤 번호, 필름, 찍은 날, 넣을 폴더를 정하고 한 번에 큐에 넣는다.
/// 여기서 누른 "가져오기"가 장 수 확인이다(AGENTS 0-6). 넣은 뒤 되돌리기는 가져오기 화면의 알림에서 한다.
struct FilmImportSheet: View {
    let model: ImportModel
    @Bindable var form: FilmImportForm

    /// 매번 켜진 채로 연다. 가져오기 확인 시트와 같다(#15 Q5).
    @State private var deleteAfterUpload = true
    @State private var isReviewing = false
    @State private var isChoosingFolder = false
    @Environment(\.dismiss) private var dismiss

    /// 시안의 줄 이름 폭.
    private static let labelWidth: CGFloat = 96
    /// 접어 둔 줄에 보이는 사진 수. 시안처럼 아홉째 칸에 남은 수를 쓴다.
    private static let stripCount = 8

    var body: some View {
        SheetScaffold(title: "필름 스캔 \(form.count.photoCountText)", isCloseDisabled: model.isAdding) {
            Text("촬영 정보가 없는 사진이 한꺼번에 들어와서 스캔으로 봤어요")
                .font(Theme.Fonts.label)
                .foregroundStyle(Theme.Colors.pencil)
                .fixedSize(horizontal: false, vertical: true)
            photos
            fields
            folderCard
            if model.canDeleteFromLibrary {
                OnOffRow(title: "가져온 뒤 사진 앱에서 지우기", isOn: $deleteAfterUpload)
                    .card()
                Text("다 올라가면 서버에 원본이 있는 사진의 수를 보여 주고, 눌러야 사진 앱에서 지워요")
                    .font(Theme.Fonts.caption)
                    .foregroundStyle(Theme.Colors.pencil)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { importBar }
        .sheet(isPresented: $isChoosingFolder) { FilmFolderSheet(form: form) }
    }

    // MARK: 사진

    @ViewBuilder
    private var photos: some View {
        let items = form.batch.items
        let shown = isReviewing || items.count <= Self.stripCount + 1 ? items : Array(items.prefix(Self.stripCount))
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Theme.Spacing.photoGrid), count: isReviewing ? 6 : 9),
                  spacing: Theme.Spacing.photoGrid) {
            ForEach(shown) { item in
                if isReviewing {
                    Button { form.remove(item.id) } label: { cell(item) }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(item.fileName) 빼기")
                } else {
                    cell(item).accessibilityHidden(true)
                }
            }
            if shown.count < items.count {
                Text("+\((items.count - shown.count).countText)")
                    .centeredMetaFont(.small)
                    .foregroundStyle(Theme.Colors.ink)
                    .frame(maxWidth: .infinity, minHeight: 36)
                    .background(Theme.Colors.line)
                    .accessibilityHidden(true)
            }
        }
        Button(isReviewing ? "다 봤어요" : "잘못 묶인 사진 빼기") { isReviewing.toggle() }
            .buttonStyle(OutlineButtonStyle(height: 32))
        if isReviewing {
            Text("누르면 빠져요. 뺀 사진은 일반 사진으로 같이 가져와요")
                .font(Theme.Fonts.caption)
                .foregroundStyle(Theme.Colors.pencil)
        }
        if !form.removed.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("일반 사진으로 가져올 \(form.removed.count.photoCountText)")
                    .font(Theme.Fonts.label.weight(.bold))
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Theme.Spacing.photoGrid), count: 6),
                          spacing: Theme.Spacing.photoGrid) {
                    ForEach(form.removed) { item in
                        Button { form.restore(item.id) } label: { cell(item) }
                            .buttonStyle(.plain)
                            .accessibilityLabel("\(item.fileName) 필름으로 되돌리기")
                    }
                }
            }
        }
    }

    private func cell(_ item: FilmScanBatch.Item) -> some View {
        LibraryThumbnail(library: model.library, id: item.id)
            .frame(minHeight: isReviewing ? Theme.Spacing.minTouchTarget + 12 : 36)
            .clipped()
    }

    // MARK: 입력

    private var fields: some View {
        VStack(alignment: .leading, spacing: 14) {
            row("롤 번호") {
                TextField("롤 번호", text: $form.rollNo)
                    .font(Theme.Fonts.meta(.xLarge))
                    .foregroundStyle(Theme.Colors.ink)
                    .tint(Theme.Colors.ink)
                    .keyboardType(.asciiCapable)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .padding(.horizontal, 12)
                    .frame(minHeight: Theme.Spacing.minTouchTarget)
                    .card()
            }
            row("필름", alignment: .top) {
                VStack(alignment: .leading, spacing: 6) {
                    FlowLayout(spacing: 6) {
                        ForEach(form.recentStocks, id: \.self) { name in
                            // 시안은 고른 필름을 잉크 바탕으로 칠한다.
                            FilterChip(
                                title: name, prominence: form.filmStock == name && !form.isTypingStock ? .primary : .normal,
                                isSelected: form.filmStock == name && !form.isTypingStock
                            ) { form.pickStock(name) }
                        }
                        FilterChip(title: "+ 직접", spokenTitle: "필름 이름 직접 쓰기", prominence: form.isTypingStock ? .primary : .dashed,
                                   isSelected: form.isTypingStock) { form.typeStock() }
                    }
                    if form.isTypingStock {
                        OutlineTextField(label: "필름 이름", text: $form.typedStock)
                    }
                }
            }
            row("찍은 날") {
                HStack(spacing: 6) {
                    dayBox(.first, form.firstDay, placeholder: "고르기")
                    Text("~").font(Theme.Fonts.label)
                    dayBox(.last, form.lastDay, placeholder: "하루면 비워요")
                }
            }
            if let field = form.editingDay {
                TakenDayPicker(day: Binding(
                    get: { DayText.date(of: (field == .first ? form.firstDay : form.lastDay ?? form.firstDay) ?? "") ?? Self.today },
                    set: { form.setDay($0.gmtDay, for: field) }
                ))
            }
            HStack(alignment: .firstTextBaseline) {
                Text("기간이면 순서대로 나눠 넣고, 나중에 한 장씩 고칠 수 있어요")
                    .font(Theme.Fonts.caption)
                    .foregroundStyle(Theme.Colors.pencil)
                    .fixedSize(horizontal: false, vertical: true)
                if form.firstDay != nil {
                    Spacer()
                    Button("날짜 지우기") { form.clearDays() }
                        .font(Theme.Fonts.caption)
                        .foregroundStyle(Theme.Colors.ink)
                        .frame(minHeight: Theme.Spacing.minTouchTarget)
                }
            }
            .padding(.leading, Self.labelWidth + 8)
        }
    }

    /// 이 폰의 오늘을 GMT 자정으로. 달력(`TakenDayPicker`)이 GMT로 읽어 처음 열 때 오늘이 보인다.
    private static var today: Date {
        Calendar.gmtDays.date(from: Calendar.current.dateComponents([.year, .month, .day], from: .now)) ?? .now
    }

    private func dayBox(_ field: FilmImportForm.DayField, _ day: String?, placeholder: String) -> some View {
        let isEditing = form.editingDay == field
        return Button {
            if field == .first, form.firstDay == nil { form.setDay(Self.today.gmtDay, for: .first) }
            form.editingDay = isEditing ? nil : field
        } label: {
            Text(day.map(DayText.dotted) ?? placeholder)
                .font(day == nil ? Theme.Fonts.caption : Theme.Fonts.meta(.large))
                // 편집 중인 칸은 mint 바탕이라 자리 글자도 ink로 쓴다. 연필색은 4.5:1에 못 미친다.
                .foregroundStyle(day == nil && !isEditing ? Theme.Colors.pencil : Theme.Colors.ink)
                .lineLimit(1)
                .shrinksToMinimum(from: .footnote)
                .padding(.horizontal, 10)
                .frame(maxWidth: .infinity, minHeight: Theme.Spacing.minTouchTarget, alignment: .leading)
                .card(fill: isEditing ? Theme.Colors.accent : Theme.Colors.surface)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(field == .last && form.firstDay == nil)
        .accessibilityLabel(field == .first ? "찍은 날 시작" : "찍은 날 끝")
        .accessibilityValue(day.map(DayText.dotted) ?? "고르지 않음")
    }

    private func row(_ title: String, alignment: VerticalAlignment = .center, @ViewBuilder content: () -> some View) -> some View {
        HStack(alignment: alignment, spacing: 8) {
            Text(title)
                .font(Theme.Fonts.label.weight(.bold))
                .foregroundStyle(Theme.Colors.ink)
                .frame(width: Self.labelWidth, alignment: .leading)
                .padding(.top, alignment == .top ? 8 : 0)
            content().frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: 폴더

    private var folderCard: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(form.isFolderSuggested ? "넣을 폴더 · 추천" : "넣을 폴더")
                    .font(Theme.Fonts.meta(.small))
                Text(form.folderPath)
                    .font(Theme.Fonts.symbol.weight(.bold))
                if form.isFolderSuggested {
                    Text("같은 날짜에 찍은 사진이 이미 있어요")
                        .font(Theme.Fonts.caption)
                }
            }
            .foregroundStyle(Theme.Colors.ink)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            if form.tree != nil {
                Button { isChoosingFolder = true } label: {
                    Text("바꾸기")
                        .font(Theme.Fonts.caption)
                        .underline()
                        .foregroundStyle(Theme.Colors.ink)
                        .frame(minWidth: Theme.Spacing.minTouchTarget, minHeight: Theme.Spacing.minTouchTarget)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("넣을 폴더 바꾸기")
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 6)
        .padding(.vertical, 6)
        .card(fill: form.isFolderSuggested ? Theme.Colors.accent : Theme.Colors.surface)
    }

    // MARK: 가져오기

    private var importBar: some View {
        let plan = form.plan
        let total = plan?.assets.count ?? 0
        return VStack(alignment: .leading, spacing: 6) {
            if let plan, !plan.plain.isEmpty {
                Text("필름 \(plan.film.count.photoCountText) · 일반 사진 \(plan.plain.count.photoCountText)")
                    .font(Theme.Fonts.meta(.regular))
                    .foregroundStyle(Theme.Colors.ink)
            }
            Button {
                guard let plan else { return }
                Task {
                    await model.importFilm(plan, deleteAfterUpload: model.canDeleteFromLibrary && deleteAfterUpload)
                    dismiss()
                }
            } label: {
                Text(model.isAdding ? "넣는 중" : "\(total.photoCountText) 가져오기").frame(maxWidth: .infinity)
            }
            .buttonStyle(OutlineButtonStyle(height: 52, prominence: .primary, typeface: .body(Theme.Fonts.symbol.weight(.bold))))
            .disabled(plan == nil || !model.canAdd)
        }
        .sheetBarStyle()
    }
}

/// 넣을 폴더를 고르는 나무. 고르면 바로 닫힌다.
private struct FilmFolderSheet: View {
    let form: FilmImportForm
    @State private var expanded: Set<Folder.ID> = []
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        SheetScaffold(title: "넣을 폴더") {
            if let tree = form.tree {
                VStack(spacing: 0) {
                    let rows = tree.rows(expanded: expanded)
                    ForEach(rows) { row in
                        if row.id != rows.first?.id { Theme.Colors.divider.frame(height: Theme.Shape.divider) }
                        FolderTreeRow(
                            row: row, isPicked: row.folder.id == form.folder?.id,
                            toggleExpansion: { expanded.formSymmetricDifference([row.folder.id]) },
                            pick: {
                                form.chooseFolder(row.folder)
                                dismiss()
                            }
                        )
                    }
                }
                .card()
            }
        }
        .onAppear {
            if let folder = form.folder { expanded.formUnion(form.tree?.path(to: folder).dropLast().map(\.id) ?? []) }
        }
    }
}

/// 사진 앱 사진의 작은 그림. 읽기 전과 읽지 못한 때는 line 색 칸이다.
private struct LibraryThumbnail: View {
    let library: any PhotoLibrarySource
    let id: LibraryAsset.ID
    @State private var image: UIImage?

    var body: some View {
        Theme.Colors.line
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                }
            }
            .clipped()
            .task(id: id) { image = await library.thumbnail(of: id, side: 60) }
    }
}
