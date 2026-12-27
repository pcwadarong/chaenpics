import SwiftUI

/// 사진 한 장의 돌리기, 반전, 각도, 자르기와 색 보정. 아이폰 사진 앱의 편집 화면처럼 검은 바탕 전체 화면에 위로 취소와 완료,
/// 아래로 도구와 "자르기 | 조정" 세그먼트를 둔다. 시안이 없어 사진 앱의 배치를 따른다(docs/PHOTO_EDIT.md 6절).
/// 도구를 오가도 값은 세션 하나에 남는다.
///
/// 저장은 완료를 눌렀을 때 한 번이다. "원래대로"는 화면 안에서만 원본으로 돌리고, 완료를 눌러야 저장된다.
struct PhotoEditScreen: View {
    let repository: any PhotoRepository
    @State private var session: PhotoEditSession

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var image: UIImage?
    @State private var isLoadFailed = false
    /// 사진을 그리는 각도. 저장하는 값(`turns`, `angle`)과 달리 이어 세어, 270도에서 한 번 더 돌려도 360도로 돈다.
    @State private var rotation: Double
    @State private var asksDiscard = false
    @State private var tool = Tool.crop
    @State private var colorItem = PhotoColor.Item.brightness
    /// 조정 도구에서 사진을 누르고 있는 동안 편집 전 사진을 보인다.
    @State private var showsOriginal = false

    enum Tool: Hashable {
        case crop, adjust
    }

    /// 완료를 누르면 이 사진에 적용할지 새 사진으로 저장할지 묻는다. 아이폰 사진 앱이 동영상의 완료에서 묻는 것과 같다.
    @State private var asksSaveKind = false
    /// 올릴 곳이 없는 빌드와 화면 시험에서는 nil이라 묻지 않고 이 사진에 적용한다.
    @Environment(EditCopies.self) private var copies: EditCopies?

    init(session: PhotoEditSession, repository: any PhotoRepository) {
        self.repository = repository
        _session = State(initialValue: session)
        _rotation = State(initialValue: Self.rotation(of: session.edit, near: 0))
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                canvas
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                tools
            }
            .background(Color.black.ignoresSafeArea())
            .disabled(session.isSaving)
            .navigationTitle("편집")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar { header }
            // 알림이 닫히면 상태가 먼저 편집 중으로 돌아가, 서버 값은 띄울 때 받아 둔다(`presenting`).
            .alert(
                "다른 곳에서 이 사진을 고쳤어요", isPresented: isShowing { if case .conflict = $0 { true } else { false } },
                presenting: conflict
            ) { conflict in
                Button("그래도 저장") { Task { if await session.saveAnyway(over: conflict.current) { dismiss() } } }
                Button("계속 편집", role: .cancel) { session.dismissMessage() }
            } message: { _ in
                Text("저장하면 다른 곳에서 고친 편집을 덮어요. 덮인 편집은 저장한 뒤 되돌릴 수 있어요")
            }
            .alert("저장하지 못했어요", isPresented: isShowing { if case .failed = $0 { true } else { false } }) {
                Button("확인", role: .cancel) { session.dismissMessage() }
            } message: {
                if case .failed(let message) = session.state { Text(message) }
            }
        }
        // 사진이 돋보이게 어두운 화면으로 둔다. 시스템 버튼, 알림창, 확인 메뉴도 어두운 모양이 된다.
        .preferredColorScheme(.dark)
        .tint(.white)
        .task { await loadImage() }
        .accessibilityIdentifier("편집 화면")
    }

    @ViewBuilder
    private var canvas: some View {
        if let image {
            ZStack {
                CropCanvas(image: image, session: session, rotation: rotation, isCropping: tool == .crop, color: session.edit.color)
                    .opacity(showsOriginal ? 0 : 1)
                if showsOriginal {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .padding(CropCanvas.margin)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(.rect)
            // 사진 앱처럼 누르는 동안만 원본을 보인다. 자르기 도구에서는 손가락이 틀과 사진을 움직여서 쓰지 않는다.
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in if !showsOriginal { showsOriginal = true } }
                    .onEnded { _ in showsOriginal = false },
                including: tool == .adjust ? .all : .subviews
            )
        } else if isLoadFailed {
            VStack(spacing: 12) {
                Text("사진을 불러오지 못했어요")
                    .font(Theme.Fonts.body)
                    .foregroundStyle(.white)
                Button("다시 시도") { Task { await loadImage() } }
                    .buttonStyle(.bordered)
            }
        } else {
            ProgressView().tint(.white)
        }
    }

    @ToolbarContentBuilder
    private var header: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button("취소") {
                if session.hasChanges { asksDiscard = true } else { dismiss() }
            }
            // 보내는 중에 닫으면 저장됐는지 모른 채 화면이 사라진다.
            .disabled(session.isSaving)
            // 버튼 바로 옆에 작게 뜬다. 사진 앱처럼 짧게 묻는다.
            .confirmationDialog("편집한 내용을 버릴까요?", isPresented: $asksDiscard, titleVisibility: .visible) {
                Button("버리기", role: .destructive) { dismiss() }
                Button("계속 편집", role: .cancel) {}
            }
        }
        if session.isEdited {
            ToolbarItem(placement: .principal) {
                Button("원래대로") { change { session.revert() } }
                    .foregroundStyle(Theme.Colors.red)
            }
        }
        ToolbarItem(placement: .confirmationAction) {
            if session.isSaving {
                ProgressView().tint(.white)
            } else {
                Button {
                    // 원래대로 돌린 것은 원본과 같은 바이트가 되어 새 사진이 생기지 않으니 묻지 않는다.
                    if session.hasChanges, session.isEdited, copies != nil { asksSaveKind = true } else { apply() }
                } label: {
                    Text("완료").foregroundStyle(Theme.Colors.ink)
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.Colors.accent)
                .disabled(image == nil)
                .confirmationDialog("저장", isPresented: $asksSaveKind, titleVisibility: .hidden) {
                    Button("이 사진에 적용") { apply() }
                    Button("새 사진으로 저장") {
                        guard let copies else { return }
                        Task { if await session.saveAsNew(with: copies) { dismiss() } }
                    }
                    Button("취소", role: .cancel) {}
                }
            }
        }
    }

    private func apply() {
        Task { if await session.save() { dismiss() } }
    }

    private var tools: some View {
        VStack(spacing: 12) {
            Group {
                switch tool {
                case .crop: cropTools
                case .adjust: ColorTools(session: session, selected: $colorItem)
                }
            }
            .disabled(image == nil)
            Picker("도구", selection: $tool.animation(reduceMotion ? nil : .easeInOut(duration: 0.2))) {
                Text("자르기").tag(Tool.crop)
                Text("조정").tag(Tool.adjust)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, Theme.Spacing.screenMargin)
            .onChange(of: tool) { showsOriginal = false }
        }
        .padding(.top, 8)
        .padding(.bottom, 8)
    }

    private var cropTools: some View {
        VStack(spacing: 8) {
            EditRuler(value: session.edit.angle, scale: .angle, text: PhotoEdit.angleText(session.edit.angle), label: "기울기") { angle in
                session.edit.angle = angle
                rotation = Self.rotation(of: session.edit, near: rotation)
            }
            .padding(.horizontal, Theme.Spacing.screenMargin)
            HStack(spacing: 8) {
                Button {
                    change { session.turn() }
                } label: {
                    // 잡는 자리는 44pt로 넓히되 그림은 왼쪽 여백(20pt)에 맞춘다.
                    Label("90도 돌리기", systemImage: "rotate.right")
                        .frame(minWidth: Theme.Spacing.minTouchTarget, minHeight: Theme.Spacing.minTouchTarget, alignment: .leading)
                        .contentShape(.rect)
                }
                Button {
                    change { session.flip() }
                } label: {
                    Label("좌우 반전", systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right")
                        .frame(minWidth: Theme.Spacing.minTouchTarget, minHeight: Theme.Spacing.minTouchTarget)
                        .contentShape(.rect)
                }
                Spacer(minLength: 0)
                ratioMenu
            }
            .labelStyle(.iconOnly)
            .font(.title3)
            .buttonStyle(.plain)
            .foregroundStyle(.white)
            .padding(.horizontal, Theme.Spacing.screenMargin)
        }
    }

    private var ratioMenu: some View {
        Menu {
            Picker("자르기 비율", selection: Binding(get: { session.ratio }, set: { choose($0) })) {
                ForEach(CropRatio.choices, id: \.self) { ratio in
                    Text(ratio.title).tag(ratio)
                }
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "aspectratio")
                Text(session.ratio.title).font(Theme.Fonts.label)
            }
            .frame(minWidth: Theme.Spacing.minTouchTarget, minHeight: Theme.Spacing.minTouchTarget, alignment: .trailing)
            .contentShape(.rect)
        }
        .accessibilityLabel("자르기 비율")
        .accessibilityValue(session.ratio.title)
    }

    private func choose(_ ratio: CropRatio) {
        guard let image else { return }
        let size = CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
        change { session.choose(ratio, frame: session.edit.turnedSize(of: size)) }
    }

    /// 버튼으로 바꾼 것은 부드럽게 옮겨 간다. 움직임 줄이기를 켰으면 바로 바뀐다.
    private func change(_ body: () -> Void) {
        withAnimation(reduceMotion ? nil : .spring(duration: 0.35, bounce: 0)) {
            body()
            rotation = Self.rotation(of: session.edit, near: rotation)
        }
    }

    private func loadImage() async {
        isLoadFailed = false
        do {
            image = try await repository.thumbnail(for: session.photo.id, size: .large)
        } catch {
            isLoadFailed = true
        }
    }

    /// 409로 받은 서버의 지금 편집. 편집이 없던 사진이면 `current`가 nil이라 한 번 감싼다.
    private struct Conflict {
        let current: String?
    }

    private var conflict: Conflict? {
        if case .conflict(let current) = session.state { Conflict(current: current) } else { nil }
    }

    private func isShowing(_ matches: @escaping (PhotoEditSession.State) -> Bool) -> Binding<Bool> {
        Binding(get: { matches(session.state) }, set: { if !$0 { session.dismissMessage() } })
    }

    /// 그릴 각도. 반전한 사진은 바깥에서 뒤집으므로 안쪽은 거꾸로 돈다(`CropCanvas.photo`).
    /// 저장하는 값과 같은 각도 중 `near`에 가장 가까운 것을 골라, 돌리는 움직임이 늘 짧은 쪽으로 간다.
    static func rotation(of edit: PhotoEdit, near: Double) -> Double {
        let turned = Double(edit.turns) * 90 + edit.angle
        let target = edit.flip ? -turned : turned
        return target + 360 * ((near - target) / 360).rounded()
    }
}
