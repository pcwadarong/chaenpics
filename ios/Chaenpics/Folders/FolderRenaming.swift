import SwiftUI

extension Loader {
    /// 보이는 이름을 먼저 바꾸고 보낸다. 서버가 거절하면 원래 이름으로 돌리고 던진다. 끝나면 받아 둔 목록에서 다시 읽는다.
    /// `rename`은 이름이 바뀐 폴더를 보이는 값에 넣는다.
    func renameFolder(
        _ folder: Folder,
        to name: String,
        in repository: any PhotoRepository,
        rename: (inout Value, Folder) -> Void
    ) async throws {
        update { rename(&$0, folder.renamed(to: Folder.normalizedName(name))) }
        do {
            let renamed = try await repository.renameFolder(folder.id, to: name)
            update { rename(&$0, renamed) }
        } catch {
            update { rename(&$0, folder) }
            Task { await load() }
            throw error
        }
        Task { await load() }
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
                NewFolderSheet(title: "이름 바꾸기", form: NewFolderForm(wording: .rename, name: folder.name)) { name in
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
