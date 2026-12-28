import SwiftUI

/// 폴더 이름을 바꿀 수 있는 화면의 값.
protocol FolderRenamable {
    /// 이 값이 보이는 폴더. 보내는 중인 이름을 얹을 때 쓴다.
    var renamableFolders: [Folder] { get }
    /// 이름이 바뀐 폴더로 바꿔 끼운다.
    mutating func renameFolder(_ renamed: Folder)
}

extension FolderRenamable {
    mutating func applyFolderNames(_ names: [Folder.ID: String]) {
        for folder in renamableFolders {
            if let name = names[folder.id], name != folder.name { renameFolder(folder.renamed(to: name)) }
        }
    }
}

extension Loader where Value: FolderRenamable {
    /// 보이는 이름을 먼저 바꾸고 보낸다. 서버가 거절하면 바꾸기 전 이름으로 돌리고 던진다. 끝나면 받아 둔 목록에서 다시 읽는다.
    /// 보내는 동안의 이름은 `PhotoEditor`에 두어, 그사이 다시 읽어도 옛 이름으로 돌아가지 않는다.
    /// 같은 폴더를 잇달아 바꾸면 마지막 바꾸기만 답이나 실패로 화면을 바꾼다. 앞의 것이 뒤에 고른 이름을 덮지 않고,
    /// 앞의 실패는 뒤의 바꾸기가 가는 중이라 알리지 않는다. 모두 실패하면 처음 바꾸기 전의 이름으로 돌아간다.
    func renameFolder(_ folder: Folder, to name: String, in repository: any PhotoRepository) async throws {
        let shown = folder.renamed(to: Folder.normalizedName(name))
        let order = editor?.beginFolderRename(folder, to: shown.name)
        func end(saved: String?) -> FolderRenameEnd {
            guard let editor, let order else { return .latest(fallback: nil) }
            return editor.endFolderRename(folder.id, order: order, saved: saved)
        }
        update { $0.renameFolder(shown) }
        do {
            let renamed = try await repository.renameFolder(folder.id, to: name)
            if case .latest = end(saved: renamed.name) { update { $0.renameFolder(renamed) } }
        } catch {
            defer { Task { await load() } }
            guard case .latest(let fallback) = end(saved: nil) else { return }
            update { $0.renameFolder(folder.renamed(to: fallback ?? folder.name)) }
            throw error
        }
        Task { await load() }
    }
}

extension Folder {
    /// 앱이 이름으로 찾는 맨 위 폴더면, 이름을 바꿀 때 멈추는 것. 막지는 않고 시트에 알리기만 한다.
    var renameNote: String? { lookupNote(after: "이름을 바꾸면") }

    /// 지울 때 멈추는 것. 이름 바꾸기와 같은 것이 멈춘다.
    var deleteNote: String? { lookupNote(after: "지우면") }

    /// 이름은 정리 탭(`CleanupContents`), 서버 알림(api `notify.ts`), 폴더 추천과 여행 폴더(`FolderTree.topFolder(named:)`)와 같다.
    private func lookupNote(after action: String) -> String? {
        guard parentId == nil else { return nil }
        return switch name {
        case "블로그 대기": "\(action) 정리 탭과 알림이 이 폴더를 찾지 못해요"
        case "여행": "\(action) 여행 목록과 여행 폴더 추천이 사라지고, 안의 사진이 날짜별로 나뉘어 보여요"
        case "아카이브": "\(action) 캡처를 옮길 때 이 폴더를 추천하지 못해요"
        default: nil
        }
    }
}

extension View {
    /// `folder`를 정하면 이름 바꾸기 시트가 뜬다. 같은 위치의 다른 폴더가 쓰는 이름이면 시트 안에서 알리고,
    /// 아니면 시트를 닫고 `rename`을 부른다. `rename`이 실패하면 알림창으로 까닭을 알린다.
    func renamesFolder(
        _ folder: Binding<Folder?>,
        in repository: any PhotoRepository,
        rename: @escaping (Folder, String) async throws -> Void
    ) -> some View {
        modifier(FolderRenameModifier(folder: folder, repository: repository, rename: rename))
    }
}

private struct FolderRenameModifier: ViewModifier {
    @Binding var folder: Folder?
    let repository: any PhotoRepository
    let rename: (Folder, String) async throws -> Void

    @State private var failure: String?

    func body(content: Content) -> some View {
        content
            .sheet(item: $folder) { folder in
                NewFolderSheet(title: "이름 바꾸기", note: folder.renameNote, form: NewFolderForm(wording: .rename, name: folder.name)) { name in
                    guard try await Self.isChanged(name, of: folder, in: repository) else { return }
                    Task {
                        do {
                            try await rename(folder, name)
                        } catch {
                            failure = error as? PhotoRepositoryError == .folderNameTaken ? "이미 있는 폴더예요" : "다시 시도해 주세요"
                        }
                    }
                }
            }
            .dialogs {
                $0.alert("이름을 바꾸지 못했어요", isPresented: Binding { failure != nil } set: { if !$0 { failure = nil } }) {
                    Button("확인", role: .cancel) {}
                } message: {
                    Text(failure ?? "")
                }
            }
    }

    /// 지금 이름과 같으면 false다. 같은 위치의 다른 폴더가 쓰는 이름이면 시트를 닫기 전에 `folderNameTaken`을 던진다.
    /// 받아 둔 목록에 없는 폴더와 겹치면 서버가 거절하고, 그때는 닫은 뒤 알림창으로 알린다.
    private static func isChanged(_ name: String, of folder: Folder, in repository: any PhotoRepository) async throws -> Bool {
        let name = Folder.normalizedName(name)
        guard name != folder.name else { return false }
        let siblings = try await repository.folders().filter { $0.parentId == folder.parentId && $0.id != folder.id }
        if siblings.contains(where: { $0.name == name }) { throw PhotoRepositoryError.folderNameTaken }
        return true
    }
}
