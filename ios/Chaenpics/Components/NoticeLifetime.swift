import Foundation
import SwiftUI

/// 방금 바꾼 것을 알리는 알림이 저절로 사라지는 때. 저장하지 못했거나 결과를 모르는 알림은 이걸 쓰지 않고 남는다.
enum NoticeLifetime {
    /// iOS에는 정해진 토스트가 없다. 앱의 다른 잠깐 알림(위젯으로 연 사진)과 흔한 iOS 배너 기본값에 맞춰 5초로 둔다.
    /// UI 테스트는 손가락보다 느려 `CHAENPICS_NOTICE_SECONDS`로 늘린다.
    static let success: Duration = ProcessInfo.processInfo.environment["CHAENPICS_NOTICE_SECONDS"]
        .flatMap(Double.init).map { .milliseconds(Int($0 * 1000)) } ?? .seconds(5)

    /// 되돌리기 알림을 띄우는 변경의 종류.
    enum Kind: Equatable {
        case batch(BatchTarget.Action)
        case similar
        case tagDeletion
        case person
        /// 편집 화면에서 저장한 편집 한 장.
        case edit
        /// 폴더 지우기. 폴더만 지운 것은 알림 말고 되돌릴 길이 없어 남긴다(`FolderDeleter.Done.staysOpen`).
        case folderDelete(staysOpen: Bool)
        /// 블로그 글 주소. 폴더 메뉴에서 다시 붙이거나 뺄 수 있다.
        case folderBlog
        /// 휴지통의 폴더 칸 복구. 되돌리지 않아도 다시 휴지통으로 보낼 수 있다.
        case folderRestore
    }

    /// 알림이 사라지면 되돌릴 다른 길이 없는 변경은 저절로 사라지지 않고, 쓸거나 닫거나 다음 알림이 올 때까지 남는다.
    /// 장소 빌려 오기는 장소를 비우는 버튼이 없고, 지운 임시 태그는 붙었던 사진을 앱이 다시 알려 주지 않는다.
    /// 얼굴 이름 붙이기와 떼기, 합치기는 사진의 태그까지 한 번에 돌리거나 사람을 나누는 다른 길이 없다.
    /// 나머지는 휴지통, 사진 정보의 날짜 되돌리기와 라이브 다시 켜기, 편집 화면의 원래대로, 직접 다시 하기로 돌릴 수 있다.
    static func staysUntilClosed(_ kind: Kind) -> Bool {
        switch kind {
        case .batch(.place), .tagDeletion, .person: true
        case .folderDelete(let staysOpen): staysOpen
        case .batch, .similar, .edit, .folderBlog, .folderRestore: false
        }
    }

    /// nil이면 저절로 사라지지 않는다. VoiceOver와 스위치 제어는 읽고 고르는 데 시간이 들어 기다리지 않는다.
    static func duration(isPaused: Bool, usesAssistiveTech: Bool, base: Duration) -> Duration? {
        isPaused || usesAssistiveTech ? nil : base
    }

    /// `duration`만큼 기다린 뒤 치운다. 그사이 새 알림이 와서 이 기다림이 취소됐으면 아무것도 하지 않는다.
    @MainActor
    static func expire(
        after duration: Duration?, sleep: (Duration) async throws -> Void, dismiss: () -> Void
    ) async {
        guard let duration, (try? await sleep(duration)) != nil, !Task.isCancelled else { return }
        dismiss()
    }
}

extension View {
    /// 잠깐 떠 있다 사라지는 알림. `id`가 바뀌면 처음부터 다시 센다. 아래로 쓸면 바로 치운다.
    /// `dismiss`는 그 알림만 치워야 한다. 기다리는 사이 새 알림이 오면 SwiftUI가 이 기다림을 취소하지만,
    /// 다시 그리기 전에 깨어날 수 있어 받는 쪽에서도 id를 맞춰 본다(`PhotoEditor.expireBatchChange`).
    func expires<ID: Hashable>(id: ID, isPaused: Bool, dismiss: @escaping () -> Void) -> some View {
        modifier(Expiring(id: id, isPaused: isPaused, dismiss: dismiss))
    }
}

private struct Expiring<ID: Hashable>: ViewModifier {
    let id: ID
    let isPaused: Bool
    let dismiss: () -> Void

    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilitySwitchControlEnabled) private var switchControl
    @Environment(\.noticeLifetime) private var lifetime
    @GestureState private var drag: CGFloat = 0

    private struct Key: Hashable {
        let id: ID
        let duration: Duration?
    }

    func body(content: Content) -> some View {
        let duration = NoticeLifetime.duration(
            isPaused: isPaused, usesAssistiveTech: voiceOver || switchControl, base: lifetime
        )
        content
            // 위로는 따라오지 않고, 아래로만 손가락을 따라 내려간다.
            .offset(y: max(drag, 0))
            .simultaneousGesture(
                DragGesture(minimumDistance: 12)
                    .updating($drag) { value, state, _ in state = value.translation.height }
                    .onEnded { value in
                        if value.translation.height > 24 || value.predictedEndTranslation.height > 80 { leave() }
                    }
            )
            .task(id: Key(id: id, duration: duration)) {
                await NoticeLifetime.expire(after: duration, sleep: { try await Task.sleep(for: $0) }, dismiss: leave)
            }
    }

    /// 사라지는 움직임은 `SaveNotice`의 transition이 맡는다.
    private func leave() { dismiss() }
}

extension EnvironmentValues {
    /// 단위 테스트가 띄운 화면에서 기다리지 않게 줄인다.
    @Entry var noticeLifetime: Duration = NoticeLifetime.success
}

/// 편집기 밖에서 바꾼 것을 잠깐 알리는 알림. 5초 뒤 사라지고 아래로 쓸면 바로 치운다.
/// VoiceOver와 스위치 제어를 켰으면 남고 닫기를 둔다. 실패 알림에는 쓰지 않는다.
struct TimedNotice<ID: Hashable>: View {
    let id: ID
    let message: String
    let buttonTitle: String
    let action: () -> Void
    let dismiss: () -> Void

    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilitySwitchControlEnabled) private var switchControl

    var body: some View {
        SaveNotice(
            message: message, buttonTitle: buttonTitle, action: action,
            close: voiceOver || switchControl ? dismiss : nil
        )
        .expires(id: id, isPaused: false, dismiss: dismiss)
    }
}
