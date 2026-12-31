import SwiftUI

/// 고른 사진에 장소를 넣는 시트. 같은 날 사진의 장소, 검색 칸, 지도 순서다(`BatchPlaceForm`).
struct BatchPlaceSheet: View {
    @Bindable var form: BatchPlaceForm
    let repository: any PhotoRepository
    let saved: () -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        SheetScaffold(title: "\(form.picker.photos.count.photoCountText) 장소 넣기", isCloseDisabled: form.picker.isSaving) {
            if !form.suggestions.isEmpty {
                VStack(spacing: 0) {
                    ForEach(Array(form.suggestions.enumerated()), id: \.element) { index, place in
                        if index > 0 { Theme.Colors.divider.frame(height: Theme.Shape.divider) }
                        BorrowedPlaceRow(place: place, isPicked: form.picked == place) { form.pick(place) }
                    }
                }
                .card()
                .disabled(!form.picker.canPick)
            }
            Group {
                PlaceSearchMap(search: form.search, mapLabel: "넣을 장소를 고르는 지도", mapHeight: 280)
                Button {
                    Task { await form.pickMapCenter() }
                } label: {
                    Text(form.isNaming ? "찾는 중" : "이 위치 쓰기").frame(maxWidth: .infinity)
                }
                .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget, typeface: .body(Theme.Fonts.label)))
                .disabled(form.isNaming)
            }
            .disabled(!form.picker.canPick)
            if let message = form.namingMessage { ErrorText(message) }
        }
        .batchBar(form.picker) {
            saved()
            dismiss()
        }
        .task { await form.loadSuggestions(from: repository) }
        .onChange(of: form.search.center) { form.mapMoved() }
    }
}
