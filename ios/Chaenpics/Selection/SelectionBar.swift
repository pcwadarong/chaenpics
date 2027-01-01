import SwiftUI

/// 고른 장 수와 할 수 있는 일. 고르는 동안 하단 탭 자리에 놓인다.
struct SelectionBar: View {
    let selected: SelectedCells
    var isDisabled = false
    /// 삭제는 막대의 확인 창에서 장 수를 확인한 뒤에 부른다.
    let start: (BatchTarget) -> Void
    /// 옮길 폴더는 시트에서 고르기 때문에 아직 할 일이 정해지지 않았다.
    let move: ([Photo]) -> Void
    let changeTags: ([Photo]) -> Void
    let changeDates: ([Photo]) -> Void
    /// 위치 없는 사진에 장소를 넣는다. 이미 위치가 있는 사진은 바꾸지 않는다.
    let changePlace: ([Photo]) -> Void
    /// 비슷한 사진 묶음을 보여주는 그리드만 정한다. 묶음을 보이지 않는 곳에서 묶으면 바뀐 것이 보이지 않는다.
    var editSimilar: ((SimilarEdit) -> Void)?
    var isSavingSimilar = false
    /// 사람의 연결 보기에서만 둔다.
    var notThisPerson: NotThisPerson?

    @Environment(\.exportPhotos) private var exportPhotos
    @Environment(\.showInDays) private var showInDays
    @State private var trashTarget: BatchTarget?
    @State private var unnameAsk: NotThisPerson.Ask?

    private static let spacing: CGFloat = 6
    private static let dateButtonHeight: CGFloat = 32

    var body: some View {
        let isEmpty = selected.cells.isEmpty

        VStack(alignment: .leading, spacing: 10) {
            // 인물 화면은 "이 사람이 아니에요"까지 있어 한 줄에 다 들어가지 않는다. 글자를 자르지 않고 장 수를 윗줄로 올린다.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    summaryText
                    Spacer(minLength: 0)
                    actions(isEmpty: isEmpty)
                }
                VStack(alignment: .leading, spacing: 10) {
                    summaryText
                    HStack(spacing: 8) {
                        Spacer(minLength: 0)
                        actions(isEmpty: isEmpty)
                    }
                }
            }
            HStack(spacing: Self.spacing) {
                button("이동", spokenTitle: "고른 사진 이동", prominence: .accentOnBar) { move(selected.photos) }
                    .disabled(isEmpty || isDisabled)
                button("태그", spokenTitle: "고른 사진 태그") { changeTags(selected.photos) }
                    .disabled(isEmpty || isDisabled)
                button("★", spokenTitle: "고른 사진 즐겨찾기", font: Theme.Fonts.body) { start(.favorites(of: selected.photos)) }
                    .disabled(isEmpty || isDisabled)
                // 고르기를 끝내지 않는다. 블로그에 올리려고 내보낸 사진은 이어서 옮기거나 지울 때가 많다.
                button("내보내기", spokenTitle: "고른 사진 내보내기") { exportPhotos(selected.photos) }
                    .disabled(isEmpty || isDisabled)
                button("삭제", spokenTitle: "고른 사진 삭제", prominence: .destructive) {
                    trashTarget = BatchTarget(action: .trash, photos: selected.photos)
                }
                .disabled(isEmpty || isDisabled)
                .trashConfirmation($trashTarget, confirm: start)
            }
        }
        .selectionBarStyle()
    }

    private var summaryText: some View {
        Text(selected.summary)
            .font(Theme.Fonts.meta())
            .foregroundStyle(Theme.Colors.onBar)
    }

    /// 장 수와 같은 줄의 버튼들. 시안의 다섯 칸 밖이라 그 줄에 둔다.
    @ViewBuilder
    private func actions(isEmpty: Bool) -> some View {
        if let editSimilar {
            let edit = selected.similarEdit
            let isUnstack = if case .unstack = edit { true } else { false }
            // 시안이 없어 날짜 버튼과 같은 모양으로 둔다(docs/DESIGN.md "비슷한 사진 묶음 관리").
            Button { if let edit { editSimilar(edit) } } label: {
                Text(isUnstack ? "풀기" : "묶기").accessibilityLabel(isUnstack ? "고른 묶음 풀기" : "고른 사진 묶기")
            }
            .buttonStyle(OutlineButtonStyle(
                height: Self.dateButtonHeight, prominence: .onBar(Theme.Colors.onBar), typeface: .body(Theme.Fonts.label)
            ))
            .padding(.vertical, (Self.dateButtonHeight - Theme.Spacing.minTouchTarget) / 2)
            .disabled(edit == nil || isDisabled || isSavingSimilar)
        }
        if let notThisPerson {
            Button {
                // 누른 순간에만 센다. 꾹 눌러 끌며 고르는 동안 칸마다 다시 세지 않는다.
                // 한 장이면 묻지 않고 바로 뗀다. 되돌리기 알림이 뜬다.
                guard let ask = notThisPerson.ask(selected.photos) else { return }
                if ask.count > 1 { unnameAsk = ask } else { notThisPerson.unname(ask) }
            } label: {
                Text("이 사람이 아니에요").accessibilityLabel("고른 사진은 \(notThisPerson.name) 아니에요")
            }
            .buttonStyle(OutlineButtonStyle(
                height: Self.dateButtonHeight, prominence: .onBar(Theme.Colors.onBar), typeface: .body(Theme.Fonts.label)
            ))
            .padding(.vertical, (Self.dateButtonHeight - Theme.Spacing.minTouchTarget) / 2)
            .disabled(isEmpty || isDisabled)
            .confirmationDialog(
                "이 사람이 아니에요", isPresented: Binding(get: { unnameAsk != nil }, set: { if !$0 { unnameAsk = nil } }),
                titleVisibility: .hidden, presenting: unnameAsk
            ) { ask in
                Button("사진 \(ask.count.photoCountText)에서 떼기") { notThisPerson.unname(ask) }
            } message: { ask in
                Text(ask.message)
            }
        }
        // 시안의 다섯 칸에는 자리가 없다.
        Button { changeDates(selected.photos) } label: {
            Text("날짜").accessibilityLabel("고른 사진 날짜와 시간")
        }
        .buttonStyle(OutlineButtonStyle(
            height: Self.dateButtonHeight, prominence: .onBar(Theme.Colors.onBar), typeface: .body(Theme.Fonts.label)
        ))
        // 터치 영역은 44pt로 두고 간격은 보이는 크기로 맞춘다.
        .padding(.vertical, (Self.dateButtonHeight - Theme.Spacing.minTouchTarget) / 2)
        .disabled(isEmpty || isDisabled)
        // 위치 없는 사진에만 넣어서, 모두 위치가 있으면 할 일이 없다.
        let hasNoPlace = selected.photos.contains { $0.location == nil }
        Button { changePlace(selected.photos) } label: {
            Text("장소").accessibilityLabel("고른 사진 장소")
        }
        .buttonStyle(OutlineButtonStyle(
            height: Self.dateButtonHeight, prominence: .onBar(Theme.Colors.onBar), typeface: .body(Theme.Fonts.label)
        ))
        .padding(.vertical, (Self.dateButtonHeight - Theme.Spacing.minTouchTarget) / 2)
        .disabled(!hasNoPlace || isDisabled)
        .accessibilityHint(isEmpty || hasNoPlace ? "" : "고른 사진에 모두 위치가 있어요")
        // 고르기를 끝내지 않는다. 날짜별 탭으로 갔다 돌아오면 고른 그대로다. 여러 칸이면 그리드에서 맨 앞 칸을 보여 준다.
        if let showInDays {
            Button { if let first = selected.firstInGrid { showInDays(first.photo.id) } } label: {
                Text("날짜별").accessibilityLabel("날짜별에서 보기")
            }
            .buttonStyle(OutlineButtonStyle(
                height: Self.dateButtonHeight, prominence: .onBar(Theme.Colors.onBar), typeface: .body(Theme.Fonts.label)
            ))
            .padding(.vertical, (Self.dateButtonHeight - Theme.Spacing.minTouchTarget) / 2)
            .disabled(isEmpty)
        }
    }

    private func button(
        _ title: String, spokenTitle: String? = nil, font: Font = Theme.Fonts.label,
        prominence: OutlineButtonStyle.Prominence = .onBar(Theme.Colors.onBar), action: @escaping () -> Void
    ) -> some View {
        SelectionBarButton(title: title, spokenTitle: spokenTitle, font: font, prominence: prominence, action: action)
    }
}

/// 고른 사진에서 그 사람의 이름을 뗀다("이 사람이 아니에요"). 사람의 연결 보기만 정한다.
struct NotThisPerson {
    /// 누른 순간의 대상. 확인 창이 떠 있는 동안 고른 것이 바뀌어도 이 값으로 뗀다.
    struct Ask: Identifiable {
        let id = UUID()
        let target: UnnameTarget
        let name: String

        /// 태그가 떨어지는 장 수. 두 장 이상이면 확인받는다.
        var count: Int { target.photoIds.count }

        var message: String {
            let lead = "사진 \(count.photoCountText)에서 \(name) 태그를 떼"
            return target.faceIds.isEmpty ? "\(lead)요." : "\(lead)고, 얼굴은 이름 없는 얼굴로 돌려요."
        }
    }

    let name: String
    let target: ([Photo]) -> UnnameTarget?
    let start: (UnnameTarget) -> Void

    /// 뗄 것이 없으면 nil이다.
    func ask(_ photos: [Photo]) -> Ask? {
        target(photos).flatMap { $0.isEmpty ? nil : Ask(target: $0, name: name) }
    }

    func unname(_ ask: Ask) { start(ask.target) }
}

/// 선택 바에서 같은 폭으로 나눠 놓는 버튼.
struct SelectionBarButton: View {
    let title: String
    var spokenTitle: String?
    var font = Theme.Fonts.label
    var prominence = OutlineButtonStyle.Prominence.onBar(Theme.Colors.onBar)
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .shrinksToMinimum(from: .footnote)
                .frame(maxWidth: .infinity)
                .accessibilityLabel(spokenTitle ?? title)
        }
        .buttonStyle(OutlineButtonStyle(
            height: Theme.Spacing.minTouchTarget, horizontalPadding: 2, prominence: prominence, typeface: .body(font)
        ))
    }
}

extension View {
    func selectionBarStyle() -> some View {
        // 버튼의 폭이 정해져 있어, 이보다 키우면 "내보내기"를 읽을 수 없을 만큼 줄여야 한다.
        dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .padding(.horizontal, Theme.Spacing.screenMargin)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.Colors.bar, ignoresSafeAreaEdges: .bottom)
            .background {
                GeometryReader { Color.clear.preference(key: SelectionBarHeightKey.self, value: $0.size.height) }
            }
    }

    /// 고르는 화면에 단다. 안 보이게 된 사진을 고른 것에서 빼고, 고르는 동안 하단 탭을 숨긴다.
    /// `showsBar`면 고르지 않을 때도 화면 아래 막대가 있어 하단 탭을 늘 숨긴다(휴지통의 폴더 칸 화면).
    func selectsPhotos(_ selection: Binding<PhotoSelection?>, in cells: [PhotoGridCell], showsBar: Bool = false) -> some View {
        modifier(PhotoSelecting(selection: selection, cells: cells, showsBar: showsBar))
    }
}

private struct PhotoSelecting: ViewModifier {
    @Binding var selection: PhotoSelection?
    let cells: [PhotoGridCell]
    let showsBar: Bool

    @Environment(\.isSelectingPhotos) private var isSelectingPhotos

    private var hidesTabBar: Bool { showsBar || selection != nil }
    private var hasPicked: Bool { PhotoSelection.hasPicked(selection) }

    func body(content: Content) -> some View {
        content
            // 고른 사진이 달라질 때만 부르면, 드래그로 모두 뺀 채 거르기를 바꿨을 때 드래그 전 기록에 안 보이는 사진이 남는다.
            // 칸을 그대로 비교한다. 같은 목록을 넘기는 화면(날짜별)은 저장소가 같아 1만 장을 끄는 동안에도 바로 끝난다.
            .onChange(of: selection == nil ? [] : cells) { selection?.limit(to: cells) }
            .onChange(of: selection == nil) { isSelectingPhotos.wrappedValue = hidesTabBar }
            // 탭을 숨기는 화면만 값을 바꾼다. 탭을 옮길 때 고르지 않던 탭이 늦게 사라지며 돌아온 탭의 고르는 중을 끄지 않게 한다.
            .onAppear { if hidesTabBar { isSelectingPhotos.wrappedValue = true } }
            .onDisappear { if hidesTabBar { isSelectingPhotos.wrappedValue = false } }
            // 탭 막대와 따로 센다. 고르기만 켠 화면에서는 위젯을 눌러도 잃을 것이 없다.
            .recordsPicks(hasPicked)
    }
}

/// 화면 아래 선택 바의 높이. 떠 있는 알림이 이만큼 올라가 바를 가리지 않는다(`floatingNotices`).
/// 안전 영역으로는 탭 안의 NavigationStack 너머 화면에 전달되지 않아 높이를 위로 올려 보낸다.
struct SelectionBarHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}
