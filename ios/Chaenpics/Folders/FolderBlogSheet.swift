import SwiftUI
import UIKit

/// 블로그 글 주소를 붙이거나 바꾸는 시트. 폴더 이름 시트처럼 칸 하나와 버튼 하나다.
/// 클립보드에 웹 주소가 있을 때만 iOS의 붙여넣기 버튼을 둔다. 그 버튼은 누를 때만 클립보드를 읽어, 허락 창이 뜨지 않는다.
struct FolderBlogSheet: View {
    let folder: Folder
    /// 다듬은 주소를 받는다. 시트는 그 전에 닫힌다(폴더 이름 바꾸기와 같다).
    let save: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var address: String
    @State private var problem: FolderBlogAddress.Problem?
    @State private var canPaste = false
    @FocusState private var isFocused: Bool

    init(folder: Folder, save: @escaping (String) -> Void) {
        self.folder = folder
        self.save = save
        _address = State(initialValue: folder.blogUrl ?? "")
    }

    private var isChanging: Bool { folder.blogUrl != nil }

    var body: some View {
        SheetScaffold(title: isChanging ? "블로그 글 바꾸기" : "블로그 글 연결", height: .half) {
            VStack(alignment: .leading, spacing: 14) {
                AdaptiveStack(spacing: 6) {
                    OutlineTextField(label: "글 주소", text: $address)
                        .keyboardType(.URL)
                        .textContentType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($isFocused)
                        .submitLabel(.done)
                        .onSubmit(submit)
                    Button(action: submit) { Text(isChanging ? "바꾸기" : "연결") }
                        .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget, horizontalPadding: 14))
                        .disabled(FolderBlogAddress(address).isEmpty)
                }
                if canPaste {
                    PasteButton(payloadType: String.self) { strings in
                        guard let pasted = strings.first else { return }
                        Task { @MainActor in address = pasted }
                    }
                    .buttonBorderShape(.capsule)
                    .labelStyle(.titleAndIcon)
                    .tint(Theme.Colors.ink)
                }
                if let problem {
                    Text(problem.message)
                        .font(Theme.Fonts.label)
                        .foregroundStyle(Theme.Colors.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .onChange(of: address) { problem = nil }
        .onAppear { isFocused = true }
        .task { canPaste = await Self.clipboardHasWebAddress() }
    }

    private func submit() {
        let typed = FolderBlogAddress(address)
        guard !typed.isEmpty else { return }
        if let found = typed.problem {
            problem = found
            // 글자만 바뀌면 VoiceOver는 알아채지 못한다.
            AccessibilityNotification.Announcement(found.message).post()
            return
        }
        dismiss()
        guard typed.text != folder.blogUrl else { return }
        save(typed.text)
    }

    /// 내용을 읽지 않고 모양만 본다. 읽으면 iOS가 "붙여넣기 허용" 창을 띄운다.
    private static func clipboardHasWebAddress() async -> Bool {
        let pasteboard = UIPasteboard.general
        if pasteboard.hasURLs { return true }
        guard pasteboard.hasStrings else { return false }
        let found = try? await pasteboard.detectedPatterns(for: [\UIPasteboard.DetectedValues.probableWebURL])
        return found?.contains(\UIPasteboard.DetectedValues.probableWebURL) == true
    }
}

/// 폴더 메뉴의 블로그 글 줄. 붙이기와 바꾸기는 여행 폴더에서만, 빼기는 주소가 남은 폴더 어디서나 된다(서버와 같은 규칙).
struct FolderBlogMenu {
    /// 여행 폴더가 아니면 nil이다.
    let edit: (() -> Void)?
    /// 주소가 없으면 nil이다.
    let unlink: (() -> Void)?

    init(folder: Folder, isTrip: Bool, edit: @escaping () -> Void, unlink: @escaping () -> Void) {
        self.edit = isTrip ? edit : nil
        self.unlink = folder.blogUrl == nil ? nil : unlink
    }
}

/// 폴더 제목 아래의 작은 한 줄. 누르면 사파리나 그 블로그의 앱으로 연다. 앱은 글을 미리 읽지 않는다.
struct FolderBlogLinkRow: View {
    let link: URL

    @Environment(\.openURL) private var openURL

    var body: some View {
        Button { openURL(link) } label: {
            HStack(spacing: 4) {
                Image(systemName: "doc.text")
                    .accessibilityHidden(true)
                Text("블로그 글")
                    .foregroundStyle(Theme.Colors.ink)
                if let host = link.host() {
                    Text(host)
                        .foregroundStyle(Theme.Colors.pencil)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Image(systemName: "arrow.up.right")
                    .imageScale(.small)
                    .accessibilityHidden(true)
            }
            .font(Theme.Fonts.label)
            .foregroundStyle(Theme.Colors.pencil)
            .frame(minHeight: Theme.Spacing.minTouchTarget)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("블로그 글 열기")
        .accessibilityValue(link.host() ?? "")
        .accessibilityHint("사파리에서 열어요")
    }
}

extension View {
    /// `folder`를 정하면 블로그 글 시트가 뜬다. 고른 주소는 `save`로 넘긴다.
    func editsFolderBlog(_ folder: Binding<Folder?>, save: @escaping (Folder, String) -> Void) -> some View {
        sheet(item: folder) { folder in
            FolderBlogSheet(folder: folder) { save(folder, $0) }
        }
    }

    /// 폴더 탭에 한 번 둔다. 블로그 글을 저장하지 못하면 알림창으로 까닭을 알린다.
    func alertsFolderBlogFailures(_ linker: FolderBlogLinker) -> some View {
        modifier(FolderBlogFailureAlert(linker: linker))
    }
}

private struct FolderBlogFailureAlert: ViewModifier {
    @Bindable var linker: FolderBlogLinker

    func body(content: Content) -> some View {
        content.dialogs {
            $0.alert(linker.failure?.title ?? "", isPresented: Binding { linker.failure != nil } set: { if !$0 { linker.failure = nil } }) {
                Button("확인", role: .cancel) {}
            } message: {
                Text(linker.failure?.message ?? "")
            }
        }
    }
}

/// 블로그 글을 붙이거나 바꾸거나 뺀 뒤의 되돌리기 알림. 잠깐 떴다가 사라진다.
struct FolderBlogNotices: View {
    let editor: PhotoEditor
    var isHidden = false

    var body: some View {
        let linker = editor.folderBlogLinker
        if !isHidden, let done = linker.done.last {
            UndoNotice(
                editor: editor, id: done.id, kind: .folderBlog, message: done.summary, prompt: done.undoPrompt(in: linker)
            ) { linker.expire(done.id) }
            .id(done.id)
        }
    }
}

extension FolderBlogLinker.Done {
    var action: FolderBlogAction { FolderBlogAction(before: before, after: change.blogUrl) }

    var summary: String { "블로그 글을 \(action.doneVerb)" }

    @MainActor
    func undoPrompt(in linker: FolderBlogLinker) -> UndoPrompt {
        UndoPrompt(
            title: "블로그 글 되돌리기",
            detail: before == nil ? "\(folderName) 폴더의 블로그 글을 빼요" : "\(folderName) 폴더의 블로그 글을 전 주소로 되돌려요",
            count: 0,
            laterChange: "주소를 바꾼",
            fileName: { _ in nil }
        ) { try await linker.undo(self) }
    }
}
