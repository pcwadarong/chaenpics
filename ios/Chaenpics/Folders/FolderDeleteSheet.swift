import SwiftUI

/// 폴더를 지울 때마다 둘 중 고르는 반 높이 시트. 버튼마다 아래에 무엇이 어디로 가는지와 수를 한 줄로 둔다.
/// 폴더만 지우기는 버튼 아래 수가 장 수 확인이고(AGENTS.md 0번 6항), 휴지통으로는 버튼에 붙은 확인 창으로 한 번 더 묻는다.
struct FolderDeleteSheet: View {
    let plan: FolderDeletePlan
    let choose: (FolderDeleteMode) -> Void

    @State private var isConfirmingTrash = false
    /// 고른 뒤 시트가 내려가는 동안 버튼이 또 눌려도 한 번만 보낸다.
    @State private var hasChosen = false

    var body: some View {
        SheetScaffold(title: "폴더 지우기", subtitle: plan.folder.name, height: .half) {
            VStack(alignment: .leading, spacing: 16) {
                if let note = plan.folder.deleteNote {
                    Text(note)
                        .font(Theme.Fonts.label)
                        .foregroundStyle(Theme.Colors.pencil)
                        .fixedSize(horizontal: false, vertical: true)
                }
                option("폴더만 지우기", detail: plan.removeDetail, prominence: .normal) { pick(.remove) }
                option("안의 것까지 휴지통으로", detail: plan.trashDetail, prominence: .destructive) { isConfirmingTrash = true }
                    .dialogs { anchor in
                        anchor.confirmationDialog(plan.trashConfirmation, isPresented: $isConfirmingTrash, titleVisibility: .hidden) {
                            Button("모두 휴지통으로", role: .destructive) { pick(.trash) }
                        } message: {
                            Text(plan.trashConfirmation)
                        }
                    }
            }
        }
    }

    private func option(
        _ title: String, detail: String, prominence: OutlineButtonStyle.Prominence, action: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Button(action: action) { Text(title).frame(maxWidth: .infinity) }
                .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget, prominence: prominence))
                .disabled(hasChosen)
                .accessibilityHint(detail)
            Text(detail)
                .font(Theme.Fonts.label)
                .foregroundStyle(Theme.Colors.pencil)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityHidden(true)
        }
    }

    private func pick(_ mode: FolderDeleteMode) {
        guard !hasChosen else { return }
        hasChosen = true
        choose(mode)
    }
}

extension View {
    /// 폴더 탭에 한 번 둔다. 폴더 지우기 시트를 띄우고, 지운 폴더 안에 있던 화면은 `close`로 닫는다.
    func deletesFolders(_ deleter: FolderDeleter, close: @escaping (Set<Folder.ID>) -> Void) -> some View {
        modifier(FolderDeleteModifier(deleter: deleter, close: close))
    }
}

private struct FolderDeleteModifier: ViewModifier {
    @Bindable var deleter: FolderDeleter
    let close: (Set<Folder.ID>) -> Void

    func body(content: Content) -> some View {
        content
            .sheet(item: $deleter.choosing) { plan in
                FolderDeleteSheet(plan: plan) { deleter.send(plan, mode: $0) }
            }
            .onChange(of: deleter.justGone) { _, gone in close(gone.folderIds) }
    }
}

/// 폴더 지우기의 알림. 보내지 못한 것은 닫을 때까지, 되돌리기는 잠깐, 늦어지면 "폴더 지우는 중"을 같은 자리에 둔다.
struct FolderDeleteNotices: View {
    let editor: PhotoEditor
    /// 사진을 고르는 동안. 되돌리기와 지우는 중은 가리고, 보내지 못한 것은 남긴다(`BatchUndoNotice`와 같다).
    var isHidden = false

    var body: some View {
        let deleter = editor.folderDeleter
        VStack(spacing: 0) {
            ForEach(deleter.failures) { failure in
                failureNotice(failure, in: deleter)
            }
            if !isHidden {
                if let done = deleter.deletions.last {
                    UndoNotice(
                        editor: editor, id: done.id, kind: .folderDelete(staysOpen: done.staysOpen), message: done.summary,
                        prompt: done.undoPrompt(in: deleter)
                    ) { deleter.expire(done.id) }
                    .id(done.id)
                }
                if deleter.isSlow, let request = deleter.waiting.first {
                    SaveNotice(working: "\(request.plan.folder.name) 폴더 지우는 중")
                }
            }
        }
    }

    @ViewBuilder
    private func failureNotice(_ failure: FolderDeleter.Failure, in deleter: FolderDeleter) -> some View {
        switch failure.reason {
        case .unknown:
            // 같은 변경 id로 다시 보내 서버가 지웠는지 답하게 한다. 이미 지워졌으면 두 번 지우지 않는다.
            // 닫아도 다음에 서버에서 새 폴더 목록을 받으면 정리한다(`settle`).
            SaveNotice(
                message: failure.message, buttonTitle: "다시 지우기", action: { deleter.retry(failure) }, close: { deleter.close(failure) }
            )
        case .other:
            SaveNotice(
                message: failure.message, buttonTitle: "다시 시도", action: { deleter.retry(failure) }, close: { deleter.close(failure) }
            )
        case .countsChanged, .notCounted:
            SaveNotice(
                message: failure.message, buttonTitle: "다시 보기",
                action: { Task { await deleter.reopen(failure) } }, close: { deleter.close(failure) }
            )
        case .gone, .purging:
            SaveNotice(message: failure.message, buttonTitle: "닫기", action: { deleter.close(failure) })
        }
    }
}

// MARK: 글

extension FolderDeletePlan {
    /// 폴더만 지우기 버튼 아래. "안의 사진 12장과 폴더 2개는 여행 폴더로 옮겨요"
    var removeDetail: String {
        let photos = removing.photoCount > 0 ? "사진 \(removing.photoCount.photoCountText)" : nil
        let folders = removing.folderCount > 0 ? "폴더 \(removing.folderCount.countText)개" : nil
        if let parent {
            let what = [photos, folders].compactMap(\.self).joined(separator: "과 ")
            return "안의 \(what)\(folders == nil ? "은" : "는") \(parent.name) 폴더로 옮겨요"
        }
        // 맨 위 폴더면 사진은 받은 편지함, 폴더는 맨 위로 간다.
        let parts = [photos.map { "\($0)은 받은 편지함으로" }, folders.map { "\($0)는 맨 위로" }].compactMap(\.self)
        return "안의 \(parts.joined(separator: ", ")) 옮겨요"
    }

    /// 휴지통으로 버튼 아래. "사진 27장과 하위 폴더 2개도 휴지통으로 가요"
    var trashDetail: String {
        let what = [
            trashing.photoCount > 0 ? "사진 \(trashing.photoCount.photoCountText)" : nil,
            subfolderCount > 0 ? "하위 폴더 \(subfolderCount.countText)개" : nil,
        ].compactMap(\.self)
        return what.isEmpty ? "휴지통으로 보내요" : "\(what.joined(separator: "과 "))도 휴지통으로 가요"
    }

    /// 휴지통으로를 누르면 버튼에 붙어 뜨는 확인 창. 수와 되돌릴 수 있는 기간을 함께 둔다.
    var trashConfirmation: String {
        let inside = [
            subfolderCount > 0 ? "하위 폴더 \(subfolderCount.countText)개" : nil,
            trashing.photoCount > 0 ? "사진 \(trashing.photoCount.photoCountText)" : nil,
        ].compactMap(\.self)
        // 마지막 말이 "장"이면 "을", "개"나 "폴더"면 "를"이다.
        let object = inside.isEmpty
            ? "\(folder.name) 폴더를"
            : "\(folder.name) 폴더와 \(inside.joined(separator: ", "))\(trashing.photoCount > 0 ? "을" : "를")"
        return "\(object) 휴지통으로 보내요. 30일 동안 되돌릴 수 있어요."
    }

    private var subfolderCount: Int { trashing.folderCount - 1 }
}

extension FolderDeleter.Failure {
    var message: String {
        let name = request.plan.folder.name
        return switch reason {
        case .unknown: "\(name) 폴더를 지웠는지 확인하지 못했어요"
        case .countsChanged: "그사이 \(name) 폴더 안이 바뀌어 지우지 않았어요"
        case .gone: "\(name) 폴더는 이미 없어요"
        case .purging: "완전히 지우는 중인 사진이 있어 휴지통으로 보내지 않았어요"
        case .notCounted: "\(name) 폴더 안을 세지 못해 지우지 않았어요"
        case .other: "\(name) 폴더를 지우지 못했어요"
        }
    }
}

extension FolderDeleter.Done {
    var summary: String {
        let name = plan.folder.name
        return deletion.mode == .remove ? "\(name) 폴더를 지웠어요" : "\(name) 폴더를 휴지통으로 보냈어요"
    }

    /// 폴더만 지운 것은 알림이 사라지면 되돌릴 다른 길이 없어 닫을 때까지 남긴다. 빈 폴더는 다시 만들면 된다.
    var staysOpen: Bool { deletion.mode == .remove && !plan.isEmpty }

    @MainActor
    func undoPrompt(in deleter: FolderDeleter) -> UndoPrompt {
        let name = plan.folder.name
        let count = deleter.photoCount(of: self)
        let photos = count > 0 ? "\(name) 폴더와 사진 \(count.photoCountText)을" : "\(name) 폴더를"
        return UndoPrompt(
            title: "폴더 지우기 되돌리기",
            detail: deletion.mode == .remove ? "\(photos) 원래대로 되돌려요" : "\(photos) 휴지통에서 꺼내요",
            count: count,
            laterChange: deletion.mode == .remove ? "옮기거나 지운" : "휴지통에서 꺼낸",
            fileName: { plan.fileNames[$0] }
        ) { try await deleter.undo(self) }
    }
}
