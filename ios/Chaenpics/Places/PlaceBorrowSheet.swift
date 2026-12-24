import SwiftUI

/// 위치 없는 사진에 넣을 장소와 그 사진. 사진 화면이 시트를 열 때 넘긴다.
struct PlaceBorrowTarget: Identifiable {
    /// 장소를 넣을 사진. 묶음이면 함께 찍은 사진 전부다.
    let photos: [Photo]
    /// `PlaceBorrowing.suggestions`의 결과라 비어 있지 않다.
    let places: [BorrowedPlace]

    var id: Photo.ID { photos[0].id }
}

/// 같은 날 사진의 장소를 빌려 오는 시트. 후보가 하나면 골라 둔 채로 열고, 갈리면 고를 때까지 저장 막대가 없다.
/// 저장은 아래 막대(`batchBar`)의 확인 버튼으로만 한다.
struct PlaceBorrowSheet: View {
    let places: [BorrowedPlace]
    /// 응답을 받지 못해 저장됐는지 모른 채 닫히면 부른다. 화면이 저장된 값과 다를 수 있어 다시 읽는다.
    let reload: () -> Void
    let saved: () -> Void

    @State private var picker: BatchPicker
    @Environment(\.dismiss) private var dismiss

    init(target: PlaceBorrowTarget, editor: PhotoEditor, reload: @escaping () -> Void = {}, saved: @escaping () -> Void = {}) {
        places = target.places
        self.reload = reload
        self.saved = saved
        let picker = BatchPicker(photos: target.photos, editor: editor)
        if target.places.count == 1 { picker.pick(.place(target.places[0])) }
        _picker = State(initialValue: picker)
    }

    private var picked: BorrowedPlace? {
        guard case .place(let place) = picker.batch?.target.action else { return nil }
        return place
    }

    var body: some View {
        SheetScaffold(title: "장소 빌려 오기", isCloseDisabled: picker.isSaving, height: .half) {
            Text(places.count == 1
                ? "같은 날 가장 가까운 때에 찍은 사진의 장소예요"
                : "같은 날 비슷한 때에 찍은 사진의 장소가 \(places.count.countText)곳이에요. 넣을 곳을 골라 주세요")
                .font(Theme.Fonts.body)
                .foregroundStyle(Theme.Colors.ink)
                .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 0) {
                ForEach(Array(places.enumerated()), id: \.element) { index, place in
                    if index > 0 { Theme.Colors.line.frame(height: Theme.Shape.divider) }
                    row(place)
                }
            }
            .outlined()
            .disabled(!picker.canPick)
        }
        .batchBar(picker) {
            saved()
            dismiss()
        }
        .onDisappear { if picker.isUncertain { reload() } }
    }

    private func row(_ place: BorrowedPlace) -> some View {
        let isPicked = picked == place
        return Button { picker.pick(.place(place)) } label: {
            OptionRow(title: place.title) {
                Text("\(place.clock) 사진")
                    .centeredMetaFont(.small)
                    .foregroundStyle(Theme.Colors.pencil)
            }
            .background(isPicked ? Theme.Colors.accent : Theme.Colors.white)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(place.title), \(place.clock)에 찍은 사진의 장소")
        .accessibilityAddTraits(isPicked ? .isSelected : [])
    }
}
