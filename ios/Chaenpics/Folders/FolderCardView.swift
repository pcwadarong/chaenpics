import SwiftUI

/// 대표 사진이 있는 폴더 카드. 폴더 홈과 폴더 안의 하위 폴더가 같이 쓴다.
struct FolderCardView: View {
    let card: FolderCard
    let repository: any PhotoRepository
    /// 장 수 아래 한 줄. 휴지통의 폴더 칸은 남은 날을 적는다.
    var note: String?
    /// 휴지통에서 고르는 중에 고른 칸. 다른 카드처럼 mint 바탕이 된다(docs/DESIGN.md "테두리").
    var isSelected = false

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            FolderMosaic(photoIds: card.coverPhotoIds, edits: card.coverEdits, repository: repository)
                .frame(height: 68)
            VStack(alignment: .leading, spacing: 1) {
                Text(card.folder.name)
                    .font(Theme.Fonts.label.weight(.medium))
                    .foregroundStyle(Theme.Colors.ink)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1)
                Text(card.meta)
                    .font(Theme.Fonts.meta(.small))
                    .foregroundStyle(secondary)
                    .lineLimit(1)
                if let note {
                    Text(note)
                        .font(Theme.Fonts.meta(.small))
                        .foregroundStyle(secondary)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1)
                }
            }
            .padding(.horizontal, 10)
            .padding(.top, 8)
            .padding(.bottom, 9)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(fill: isSelected ? Theme.Colors.accent : Theme.Colors.surface)
        .contentShape(.rect)
    }

    /// mint 바탕에서는 연필색이 4.5:1에 못 미쳐 ink로 쓴다.
    private var secondary: Color { isSelected ? Theme.Colors.ink : Theme.Colors.pencil }
}

/// 대표 사진 모자이크. 첫 장이 왼쪽 3분의 2를 차지하고, 사진이 모자라면 있는 장으로 칸을 채운다.
struct FolderMosaic: View {
    let photoIds: [Photo.ID]
    let edits: [Photo.ID: String]
    let repository: any PhotoRepository

    var body: some View {
        GeometryReader { geometry in
            let gap = Theme.Spacing.photoGrid

            HStack(spacing: gap) {
                if let first = photoIds.first {
                    ThumbnailView(photoId: first, editJson: edits[first], repository: repository)
                    if photoIds.count > 1 {
                        VStack(spacing: gap) {
                            ForEach(photoIds.dropFirst(), id: \.self) {
                                ThumbnailView(photoId: $0, editJson: edits[$0], repository: repository)
                            }
                        }
                        .frame(width: (geometry.size.width - gap * 2) / 3)
                    }
                } else {
                    Theme.Colors.paper
                }
            }
        }
    }
}

extension FolderCard {
    var meta: String {
        subfolderCount == 0 ? photoCount.photoCountText : "폴더 \(subfolderCount.countText) · \(photoCount.photoCountText)"
    }
}

/// 폴더 카드를 꾹 눌렀을 때와 폴더 안 "더 보기"의 메뉴. 할 수 있는 일이 없으면 메뉴를 띄우지 않는다(`hasItems`).
struct FolderMenuItems: View {
    let folder: Folder
    /// 하위 폴더를 둘 수 없는 폴더(받은 편지함)면 nil이다.
    let createSubfolder: (() -> Void)?
    /// 이름을 바꿀 수 없는 폴더(받은 편지함)면 nil이다.
    let rename: (() -> Void)?
    /// 지울 수 없는 폴더(받은 편지함)면 nil이다.
    var delete: (() -> Void)?
    /// 블로그 글을 붙이거나 뺄 수 없는 폴더면 nil이다.
    var blog: FolderBlogMenu?

    var body: some View {
        if let createSubfolder {
            Button(action: createSubfolder) { Label("하위 폴더 만들기", systemImage: "folder.badge.plus") }
        }
        if let rename {
            Button(action: rename) { Label("이름 바꾸기", systemImage: "pencil") }
        }
        if let edit = blog?.edit {
            Button(action: edit) {
                Label(folder.blogUrl == nil ? "블로그 글 연결" : "블로그 글 바꾸기", systemImage: "link")
            }
        }
        if let unlink = blog?.unlink {
            Button(action: unlink) { Label("블로그 글 빼기", systemImage: "minus.circle") }
        }
        if let delete {
            Button(role: .destructive, action: delete) { Label("폴더 지우기", systemImage: "trash") }
        }
        // 앱에는 이 값을 바꾸는 곳이 없어 누를 수 없는 상태로만 보인다.
        if folder.offlinePinned {
            Button {} label: { Label("기기에 보관 중", systemImage: "iphone") }
                .disabled(true)
        }
    }

    var hasItems: Bool {
        createSubfolder != nil || rename != nil || delete != nil || folder.offlinePinned || blog?.edit != nil || blog?.unlink != nil
    }
}

extension View {
    /// 꾹 누르면 폴더 메뉴가 뜬다. 메뉴가 비면 꾹 눌러도 그냥 연다.
    func folderMenu(_ items: FolderMenuItems) -> some View {
        modifier(FolderMenuModifier(items: items))
    }
}

private struct FolderMenuModifier: ViewModifier {
    let items: FolderMenuItems

    func body(content: Content) -> some View {
        content
            // 떠오르는 카드도 모서리 없는 카드 모양 그대로 둔다.
            .contentShape(.contextMenuPreview, .rect)
            .contextMenu {
                if items.hasItems { items }
            }
    }
}
