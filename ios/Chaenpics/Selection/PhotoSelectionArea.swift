import SwiftUI

/// 사진을 고르는 화면의 틀. 고르는 동안 아래에 선택 바를 두고, 거기서 여는 시트와 저장하는 순서를 맡는다.
struct PhotoSelectionArea<Content: View>: View {
    /// 고르는 중이 아니면 nil이다.
    @Binding var selection: PhotoSelection?
    /// 지금 보이는 칸. 여기서 빠진 사진은 고른 것에서도 빠진다.
    let cells: [PhotoGridCell]
    let destinations: any MoveDestinations
    let editor: PhotoEditor
    let tagForm: ([Photo]) -> BatchTagForm?
    /// 비슷한 사진 묶음을 보여주는 그리드면 선택 막대에 묶기와 풀기를 둔다.
    var groupsSimilar = false
    /// 저장됐는지 모르는 채로 시트를 닫았을 때 다시 읽는다.
    let reload: () async -> Void
    @ViewBuilder let content: Content

    @State private var batchForm: BatchForm?
    @State private var moveForm: MoveForm?
    @State private var openTagForm: BatchTagForm?
    @State private var dateForm: BatchDateForm?
    @State private var isSavingWithoutSheet = false

    var body: some View {
        let selected = selection?.selected(in: cells)

        VStack(spacing: 0) {
            content
            if let selected {
                SelectionBar(
                    selected: selected, isDisabled: isSavingWithoutSheet, start: start,
                    move: {
                        moveForm = MoveForm(
                            photos: $0, model: destinations, editor: editor, homes: HomeLocationStore.live.homeCoordinates
                        )
                    },
                    changeTags: { openTagForm = tagForm($0) },
                    changeDates: { dateForm = BatchDateForm(photos: $0, editor: editor) },
                    // 사진 정보는 바꾸지 않아 장 수를 묻지 않고 바로 한다. 되돌리기와 실패는 탭 아래 알림이 맡는다.
                    editSimilar: groupsSimilar ? { edit in
                        Task { if await editor.editSimilar(edit) { selection = nil } }
                    } : nil,
                    isSavingSimilar: editor.isSavingSimilar
                )
            }
        }
        .sheet(item: $batchForm) { form in
            BatchSheet(form: form) { selection = nil }
                .onDisappear { if form.isUncertain { Task { await reload() } } }
        }
        .sheet(item: $moveForm) { form in
            MoveSheet(form: form) { selection = nil }
                .onDisappear { if form.isUncertain { Task { await reload() } } }
        }
        .sheet(item: $openTagForm) { form in
            BatchTagSheet(form: form, createTag: editor.createTag) { selection = nil }
                .onDisappear { if form.picker.isUncertain { Task { await reload() } } }
        }
        .sheet(item: $dateForm) { form in
            BatchDateSheet(form: form) { selection = nil }
                .onDisappear { if form.picker.isUncertain { Task { await reload() } } }
        }
        .selectsPhotos($selection, in: cells)
    }

    /// 한 장의 즐겨찾기는 확인할 장 수가 없고, 삭제는 막대의 확인 창에서 장 수를 확인했다.
    /// 둘은 시트 없이 바로 저장하고, 저장하지 못했을 때만 시트로 이유와 다시 시도를 보여준다.
    private func start(_ target: BatchTarget) {
        let form = BatchForm(target: target, editor: editor)
        let isConfirmed = switch target.action {
        case .trash: true
        case .favorite: target.photos.count == 1
        default: false
        }
        guard isConfirmed else {
            batchForm = form
            return
        }
        isSavingWithoutSheet = true
        Task {
            if await form.save() { selection = nil } else { batchForm = form }
            isSavingWithoutSheet = false
        }
    }
}
