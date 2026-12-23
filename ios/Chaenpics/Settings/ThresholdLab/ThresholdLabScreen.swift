#if DEBUG
import SwiftUI
import UIKit

/// 기준값 실험실 화면. 설정 탭의 "개발용"에서 연다. 시안이 없어 설정 화면과 같은 토큰과 공용 컴포넌트로 만들었다(docs/DESIGN.md).
struct ThresholdLabScreen: View {
    @State private var model = ThresholdLabModel()
    @State private var copied = false
    @Environment(\.openURL) private var openURL

    var body: some View {
        SubScreen(title: "기준값 실험실", tab: .settings, exit: .close, meta: "개발용 · 이 폰에만 저장") {
            EmptyView()
        } content: {
            VStack(alignment: .leading, spacing: 0) {
                SegmentPicker(options: ThresholdLabKind.allCases, selection: $model.kind, title: \.title)
                    .onChange(of: model.kind) { copied = false }
                if model.kind == .face && model.faceModel == nil {
                    caption("얼굴 벡터 모델이 이 빌드에 없어요. docs/FACE_MODEL.md대로 모델을 넣고 다시 빌드하면 얼굴도 잴 수 있어요")
                } else {
                    pairSection
                }
                results
            }
            .padding(.horizontal, Theme.Spacing.screenMargin)
        }
        .task { await model.loadAnswers() }
        .onDisappear { model.stop() }
    }

    @ViewBuilder
    private var pairSection: some View {
        switch model.phase {
        case .idle:
            caption("사진 앱의 최근 \(ThresholdLabPhotos.limit.photoCountText)으로 거리를 재요. 사진과 답은 폰 밖으로 나가지 않아요")
            wideButton("최근 \(ThresholdLabPhotos.limit.photoCountText)으로 계산하기", prominence: .primary) { model.compute() }
                .padding(.top, 8)
        case .computing(let done, let total):
            VStack(spacing: 8) {
                ProgressView()
                Text(total == 0 ? "사진 앱을 여는 중" : "\(total.photoCountText) 중 \(done.photoCountText) 계산했어요")
                    .font(Theme.Fonts.label)
                    .foregroundStyle(Theme.Colors.pencil)
            }
            .frame(maxWidth: .infinity, minHeight: 120)
        case .denied:
            caption("사진 앱을 읽을 수 없어요. 설정 앱에서 Chaenpics의 사진 접근을 허용해 주세요")
            wideButton("설정 열기") {
                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            }
            .padding(.top, 8)
        case .computed:
            if let pair = model.current {
                pairCard(pair)
            } else {
                caption(model.currentAnswers.isEmpty
                    ? (model.kind == .similar
                        ? "거리를 잴 쌍이 없어요. 비슷한 사진은 30분 안에 찍은 사진끼리만 견줘요"
                        : "거리를 잴 쌍이 없어요. 얼굴은 다른 사진에 있는 두 얼굴끼리만 견줘요")
                    : "고른 쌍을 다 봤어요. 사진을 더 찍은 뒤 다시 열어 계산하면 새 쌍이 나와요")
            }
            if let last = model.lastAnswers[model.kind] {
                wideButton("방금 고른 \(last.same ? "같다" : "다르다") 취소") { await model.undoLastAnswer() }
                    .disabled(model.isSaving)
                    .padding(.top, 8)
            }
            if let error = model.saveError { ErrorText(error).padding(.top, 8) }
        }
    }

    private func pairCard(_ pair: ThresholdLabPair) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("거리 \(ThresholdLab.decimal(pair.distance, digits: 3)) · 남은 쌍 \(model.remaining.countText)")
                .font(Theme.Fonts.meta())
                .foregroundStyle(Theme.Colors.pencil)
                .padding(.top, 16)
            HStack(spacing: Theme.Spacing.photoGrid) {
                ThresholdLabTile(item: pair.a, box: model.faceBoxes[pair.a], photos: model.photos)
                ThresholdLabTile(item: pair.b, box: model.faceBoxes[pair.b], photos: model.photos)
            }
            .id(pair.key)
            HStack(spacing: 8) {
                wideButton("같다", prominence: .primary) { await model.answer(same: true) }
                wideButton("다르다") { await model.answer(same: false) }
            }
            .disabled(model.isSaving)
        }
    }

    private var results: some View {
        let answers = model.currentAnswers
        return VStack(alignment: .leading, spacing: 0) {
            Text("결과")
                .font(Theme.Fonts.label.weight(.bold))
                .foregroundStyle(Theme.Colors.ink)
                .accessibilityAddTraits(.isHeader)
                .padding(.top, 32)
                .padding(.bottom, 8)
            VStack(spacing: 0) {
                tableRow(["거리", "답한 쌍", "같다", "비율"], isHeader: true)
                ForEach(ThresholdLab.rows(answers, bins: model.kind.bins), id: \.self) { row in
                    Theme.Colors.line.frame(height: Theme.Shape.divider)
                    tableRow([ThresholdLab.rangeText(row), row.answered.countText, row.same.countText, ThresholdLab.ratioText(row.sameRatio)])
                }
            }
            .background(Theme.Colors.white)
            .outlined()
            caption(ThresholdLab.recommendationText(ThresholdLab.recommendation(answers), total: answers.count))
            caption("지금 기준값: \(model.kind.currentThresholds). 틀리게 묶는 게 놓치는 것보다 나빠서, 다르다를 처음 만난 거리 바로 아래를 추천해요")
            wideButton(copied ? "복사했어요" : "결과 복사") {
                UIPasteboard.general.string = model.report
                copied = true
            }
            .padding(.top, 12)
            caption("사진 id 없이 숫자 표만 복사해요")
        }
    }

    private func tableRow(_ cells: [String], isHeader: Bool = false) -> some View {
        HStack(spacing: 0) {
            ForEach(Array(cells.enumerated()), id: \.offset) { index, cell in
                Text(cell)
                    .font(isHeader ? Theme.Fonts.caption.weight(.bold) : Theme.Fonts.meta())
                    .foregroundStyle(Theme.Colors.ink)
                    .frame(maxWidth: .infinity, alignment: index == 0 ? .leading : .trailing)
            }
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 32)
        .accessibilityElement(children: .combine)
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(Theme.Fonts.caption)
            .foregroundStyle(Theme.Colors.pencil)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 8)
    }

    private func wideButton(
        _ title: String, prominence: OutlineButtonStyle.Prominence = .normal, action: @escaping () async -> Void
    ) -> some View {
        Button {
            Task { await action() }
        } label: {
            Text(title).frame(maxWidth: .infinity)
        }
        .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget, prominence: prominence))
    }
}

/// 쌍의 한쪽. 정사각형 칸에 사진 전체를, 얼굴이면 얼굴 둘레만 보인다. 화면에만 띄우고 저장하지 않는다.
private struct ThresholdLabTile: View {
    let item: ThresholdLabItem
    let box: FaceBox?
    let photos: ThresholdLabPhotos

    @State private var image: UIImage?

    var body: some View {
        Theme.Colors.white
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFit()
                } else {
                    ProgressView()
                }
            }
            .clipped()
            .accessibilityHidden(true)
            .task(id: item) {
                guard let cgImage = await photos.image(item.assetId) else { return }
                let size = CGSize(width: cgImage.width, height: cgImage.height)
                let cropped = item.face == nil ? cgImage
                    : FaceCrop.rect(of: box, in: size, aspect: 1).flatMap { cgImage.cropping(to: $0.integral) } ?? cgImage
                image = UIImage(cgImage: cropped)
            }
    }
}
#endif
