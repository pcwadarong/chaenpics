import SwiftUI

extension EnvironmentValues {
    /// 앱이 하나 두고 모든 탭이 같이 쓰는 인물 값(`RootView.people`). 사진 화면이 얼굴에 이름을 붙이거나 떼고, 탭의 알림이 그것을 되돌린다.
    /// 없으면(시험이 화면 하나만 띄울 때) 그 화면이 자기 것을 만든다.
    @Entry var peopleModel: PeopleModel?
}

/// 얼굴에 이름을 붙이거나 떼거나 합친 것의 되돌리기와, 떼기가 실패한 까닭. 인물 탭과, 사진 화면을 여는 다른 탭이 같이 쓴다.
/// 사진 정보에서 얼굴에 이름을 붙여도 그 탭의 아래 막대 위에 뜬다.
struct PersonChangeNotices: View {
    let editor: PhotoEditor
    let model: PeopleModel

    var body: some View {
        if let failure = model.unnameFailure {
            SaveNotice(message: failure, buttonTitle: "확인") { model.closeUnnameFailure() }
        }
        if let change = editor.personChanges.last {
            UndoNotice(
                editor: editor, id: change.id, kind: .person, message: summary(of: change),
                prompt: UndoPrompt(
                    title: change.isUnname ? "이름 떼기 되돌리기" : change.merged == nil ? "이름 붙이기 되돌리기" : "합치기 되돌리기",
                    detail: undoDetail(of: change), count: change.photoCount, laterChange: "태그를 바꾼",
                    fileName: { model.loader.value?.fileName(of: $0) }
                ) { try await model.undo(change) }
            ) { editor.expirePersonChange(change.id) }
            // 이어서 바꿨을 때도 새로 나타난 것으로 보고 읽어 주고, 처음부터 다시 센다.
            .id(change.id)
        }
    }

    private func summary(of change: PersonChange) -> String {
        let name = model.currentName(of: change.tag)
        if change.isUnname {
            let count = change.photoCount
            return count == 0 ? "\(name) · 얼굴에서 이름을 뗐어요" : "\(name) · 사진 \(count.photoCountText)에서 뗐어요"
        }
        return change.merged.map { "\($0.name) → \(name) · 합쳤어요" } ?? "\(name) · 얼굴에 이름을 붙였어요"
    }

    private func undoDetail(of change: PersonChange) -> String {
        let name = model.currentName(of: change.tag)
        if change.isUnname {
            // 얼굴 쪽을 먼저 되돌렸으면 남은 것은 태그만 뗀 사진이다.
            let hasFaces = change.hasFacePart && !change.faceIds.isEmpty
            if change.photoCount == 0 { return "얼굴에 \(name) 이름을 다시 붙여요" }
            let lead = "사진 \(change.photoCount.photoCountText)에 \(name) 태그를 다시 붙"
            return hasFaces ? "\(lead)이고, 얼굴에도 이름을 다시 붙여요" : "\(lead)여요"
        }
        let countText = change.photoIds.count.photoCountText
        if let merged = change.merged {
            return "사진 \(countText)을 \(name)에게 합치기 전으로 돌려요. \(merged.name) 이름도 다시 생겨요"
        }
        return change.photoIds.isEmpty
            ? "얼굴을 다시 이름 없는 얼굴로 돌려요. 사진의 태그는 그대로예요"
            : "사진 \(countText)에서 \(name) 태그를 떼고, 얼굴을 다시 이름 없는 얼굴로 돌려요"
    }
}
