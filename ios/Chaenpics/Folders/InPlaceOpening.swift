import SwiftUI

/// 위젯을 눌러 목록 화면 안에서 여는 사진. 폴더 탭(`FolderHomeScreen`)이 들고 있고, 그 목록 화면(`route`)이 다 읽으면
/// 평소에 칸을 누른 것처럼 자기 순서의 사진 목록으로 사진 화면을 연다. 넘겨 보는 순서가 그 화면에서 누른 것과 같다.
struct InPlaceOpening: Equatable {
    /// 사진을 열 목록 화면. 폴더 탭의 길(`path`)에서 맨 끝이다.
    let route: FolderRoute
    let photoId: Photo.ID
    let id = UUID()
    /// 목록 화면이 사진 화면을 열었으면 참이다. 사진 화면에서 돌아와 목록을 다시 그려도 또 열지 않는다.
    var hasOpened = false
    /// 목록 바로 위의 사진 화면에서 마지막으로 본 사진.
    private(set) var lastShown: Photo.ID?
    /// 그 사진 화면을 닫아 목록으로 돌아왔을 때 스크롤할 칸. 목록이 한 번 꺼내 쓰면 비운다.
    /// 하위 폴더나 검색에서 돌아올 때는 채우지 않아 보던 자리에 둔다.
    private(set) var returning: Photo.ID?
    /// 연 사진 화면이 한 번도 보이지 않은 채 길에서 빠져 다시 열었으면 참이다. 한 번만 다시 연다.
    private var hasReopened = false

    /// 목록 바로 위의 사진 화면이 보여 주는 사진이 바뀌었다.
    mutating func show(_ photoId: Photo.ID) { lastShown = photoId }

    /// 폴더 탭의 길이 바뀌었다. 이 목록 바로 위의 사진 화면을 닫았을 때만 돌아올 칸을 정한다.
    /// 목록이 나타났는지로 가르지 않는다. 목록을 빨리 읽으면 목록이 처음 나타나는 것이 사진 화면을 연 뒤일 수 있다.
    /// 사진 화면이 한 번도 보이지 않았는데 빠졌으면 사용자가 닫은 것이 아니다. 다른 탭에서 넘어오며 쌓은 사진이
    /// 길에서 빠진 것이라 한 번만 다시 연다. 보인 뒤에 빠졌으면 사용자가 닫은 것이라 다시 열지 않는다.
    mutating func pathChanged(from old: [FolderRoute], to new: [FolderRoute]) {
        guard hasOpened, new.last == route, old.dropLast().last == route, case .photo? = old.last else { return }
        if lastShown == nil, !hasReopened {
            hasReopened = true
            hasOpened = false
            return
        }
        returning = lastShown
    }

    /// 목록이 스크롤할 칸. 꺼내면 비운다.
    mutating func takeReturn() -> Photo.ID? {
        defer { returning = nil }
        return returning
    }

    /// 폴더 탭의 길이 바뀐 뒤에도 이 요청을 들고 있을지. 목록이 길에서 빠졌으면 버린다.
    /// 아직 사진을 열지 않았는데 그 위에 다른 화면이 쌓였으면 버린다. 읽기가 늦게 끝나 그 위에 사진이 열리면 안 된다.
    func isKept(in path: [FolderRoute]) -> Bool {
        guard path.contains(route) else { return false }
        return hasOpened || path.last == route
    }

    /// 연결 보기로 열 때의 태그.
    var tagId: Tag.ID? {
        if case .tag(let id) = route { id } else { nil }
    }

    /// 연결 보기가 위젯 태그의 전체 목록을 보여 주는지. 같은 화면에서 가운데를 다른 사람으로 옮겼거나 이웃·여행으로 좁혔으면
    /// 아니다. 그때는 칸을 넘기지 않아 옛 목록에서 열지 않고, 화면이 되돌린 뒤에 연다.
    func isWholeList(center: Tag.ID, neighbor: Tag.ID?, trip: Folder.ID?) -> Bool {
        tagId == center && neighbor == nil && trip == nil
    }

    enum Target: Equatable {
        /// 이 칸을 누른 것처럼 연다. RAW와 함께 찍은 칸이면 표지다.
        case cell(Photo.ID)
        /// 접힌 비슷한 사진 묶음 안에 있다. 펼쳐야 칸이 생긴다. 평소에도 묶음을 눌러 펼친 뒤 사진을 연다.
        case stack(SimilarGroup.ID)
    }

    /// 목록에서 사진이 든 칸. 없으면(고른 칩에 걸러졌거나 막 옮겨 보내는 중) nil이고, 그때는 그 사진 한 장만 연다.
    static func target(of photoId: Photo.ID, in sections: [PhotoGridSection]) -> Target? {
        guard let position = sections.position(of: photoId) else { return nil }
        let cell = sections[position.section].cells[position.cell]
        if case .collapsed(let id, _) = cell.stack { return .stack(id) }
        return .cell(cell.id)
    }
}

extension FolderRoute {
    /// 위젯으로 연 목록까지 쌓을 화면. 폴더면 맨 위 폴더부터 한 겹씩 쌓아, 뒤로 가면 평소처럼 위 폴더로 올라간다.
    static func path(to place: PhotoLinkOpener.Place) -> [FolderRoute] {
        switch place {
        case .favorites: [.favorites]
        case .tag(let id): [.tag(id)]
        case .folder(let folder, let parents):
            parents.indices.map { .folder(parents[$0], parents: Array(parents[..<$0])) } + [.folder(folder, parents: parents)]
        }
    }
}

extension View {
    /// 위젯으로 연 목록 화면이 사진 화면을 연다. 목록을 다 읽기 전에는 기다린다.
    /// `sections`는 화면에 보이는 칸, `expand`는 접힌 묶음을 펼친다(펼칠 수 없는 화면이면 nil).
    /// `open`은 그 화면에서 칸을 누를 때와 같은 일을 하고, 찾지 못하면 그 사진 한 장만 받는다.
    func opensInPlace(
        _ opening: Binding<InPlaceOpening?>,
        sections: [PhotoGridSection]?,
        expandedStackIds: Set<SimilarGroup.ID> = [],
        expand: ((SimilarGroup.ID) -> Void)? = nil,
        reveal: Binding<GridReveal?>,
        open: @escaping (_ photoId: Photo.ID, _ isAlone: Bool) -> Void
    ) -> some View {
        modifier(InPlaceOpener(
            opening: opening, sections: sections, expandedStackIds: expandedStackIds, expand: expand, reveal: reveal, open: open
        ))
    }
}

private struct InPlaceOpener: ViewModifier {
    @Binding var opening: InPlaceOpening?
    let sections: [PhotoGridSection]?
    let expandedStackIds: Set<SimilarGroup.ID>
    let expand: ((SimilarGroup.ID) -> Void)?
    @Binding var reveal: GridReveal?
    let open: (Photo.ID, Bool) -> Void

    /// 바뀔 때만 다시 본다. 1만 장의 칸을 그릴 때마다 견주지 않게 칸 대신 읽었는지와 펼친 묶음만 본다.
    private struct Key: Equatable {
        let id: UUID?
        let hasOpened: Bool
        let isLoaded: Bool
        let expandedStackIds: Set<SimilarGroup.ID>
    }

    func body(content: Content) -> some View {
        content
            .onChange(
                of: Key(id: opening?.id, hasOpened: opening?.hasOpened ?? false, isLoaded: sections != nil, expandedStackIds: expandedStackIds),
                initial: true
            ) { openIfReady() }
            // 사진 화면에서 돌아오면 넘겨 보던 마지막 사진의 칸을 목록 가운데에 둔다. 가려 있는 동안에는 스크롤이 먹지 않아
            // 길이 바뀐 뒤 목록이 나타날 때 한다. 둘 중 먼저 오는 쪽이 꺼내 한 번만 스크롤한다.
            .onAppear(perform: revealReturn)
            .onChange(of: opening?.returning) { revealReturn() }
    }

    private func revealReturn() {
        guard let photoId = opening?.takeReturn() else { return }
        // 목록을 빨리 읽어 그리드를 한 번도 그리지 않은 채 사진 화면에 가렸으면, 돌아와 처음 그릴 때 그릴 범위를 맨 위로 다시 잡아
        // 바로 준 스크롤이 덮인다(받은 편지함 310장에서 봄). 처음 그리기가 끝난 뒤에 준다.
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(150))
            reveal = GridReveal(photoId: photoId)
        }
    }

    private func openIfReady() {
        guard let current = opening, !current.hasOpened, let sections else { return }
        switch InPlaceOpening.target(of: current.photoId, in: sections) {
        case .stack(let id) where !expandedStackIds.contains(id):
            // 펼치면 칸이 바뀌어 다시 불린다.
            if let expand { expand(id) } else { finish(current.photoId, isAlone: true) }
        case .cell(let id):
            finish(id, isAlone: false)
        case .stack, nil:
            finish(current.photoId, isAlone: true)
        }
    }

    private func finish(_ photoId: Photo.ID, isAlone: Bool) {
        opening?.hasOpened = true
        // 목록과 사진 화면을 한 번에 띄운다. 목록이 밀려 들어온 뒤 사진이 또 커져 나오면 두 번 움직인다.
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { open(photoId, isAlone) }
    }
}

extension EnvironmentValues {
    /// 사진 화면이 보여 주는 사진이 바뀔 때마다 알린다. 위젯으로 연 목록이 돌아올 자리를 안다.
    @Entry var photoScreenShown: (Photo.ID) -> Void = { _ in }
}
