import CoreGraphics
import Foundation

/// 사진 한 장을 폰에서 계산하는 일 하나(비슷한 사진의 특징값, 선명도, 얼굴 위치 같은 것).
/// `AnalysisQueue`가 512px 썸네일을 한 장씩 넘기고, 돌려준 값을 장부(`AnalysisLedger`)에 남긴다.
/// 사진은 읽기만 한다. 서버에 보내는 일은 여기서 하지 않는다. 계산과 올리기를 나눠야 네트워크 없이도 계산이 끝난다.
protocol PhotoAnalyzer: Sendable {
    /// 장부에서 이 계산을 가르는 이름. 바꾸면 전에 계산한 것을 찾지 못해 처음부터 다시 한다.
    var step: String { get }
    /// 계산 방법이 바뀌면 바꾼다. Vision 모델의 개정(revision)도 여기에 넣는다.
    /// 장부의 버전과 다르면 그 사진을 다시 계산한다. 개정이 다르면 거리의 크기가 달라져 섞어 쓸 수 없다.
    var version: String { get }
    /// 썸네일 한 장으로 계산한 값. 장부에 그대로 남는다. 계산할 게 없는 사진(얼굴 0개)도 빈 값을 돌려 끝났다고 남긴다.
    /// 오래 걸리면 중간에 `Task.isCancelled`를 보고 `CancellationError`를 던진다. 앱이 백그라운드로 가면 취소된다.
    func analyze(_ image: CGImage, photoId: Photo.ID) async throws -> Data
    /// false면 이번에 돌릴 때 건너뛴다. 장부에 적지 않아 쓸 수 있게 되면 그때 계산한다. 메인 액터 밖에서 묻는다.
    var isReady: Bool { get }
}

extension PhotoAnalyzer {
    var isReady: Bool { true }
}

/// 앱이 켜질 때 돌리는 계산.
enum PhotoAnalyzers {
    /// 얼굴 벡터는 모델이 앱에 들어 있을 때만 계산한다(`CoreMLFaceEmbeddingModel.bundled`). 얼굴 찾기 뒤에 두어야 같은 사진의 위치를 읽는다.
    ///
    /// 시뮬레이터의 Vision은 어느 사진에나 같은 특징값을 줘서(개정 2를 CPU로, 개정 1과 GPU는 열지도 못함) 모든 사진이 한 묶음이 된다.
    /// 그래서 시뮬레이터에서는 비슷한 사진을 계산하지 않는다. 묶는 규칙은 단위 테스트가 손으로 만든 특징값으로 본다.
    /// 선명도(`SharpnessAnalyzer`)와 사본 찾기의 격자(`CopySignatureAnalyzer`)는 Vision을 쓰지 않아 시뮬레이터에서도 폰과 같이 잰다.
    static func all(ledger: AnalysisLedger, faceModel: (any FaceEmbeddingModel)?) -> [any PhotoAnalyzer] {
        var analyzers: [any PhotoAnalyzer] = [FaceDetectAnalyzer()]
        if let faceModel { analyzers.append(FaceEmbeddingAnalyzer(model: faceModel, ledger: ledger)) }
        analyzers.append(SharpnessAnalyzer())
        // 사본 찾기의 격자. 이미 다른 계산을 마친 사진도 이 계산만 남아, 썸네일이 폰에 있으면 받지 않고 채운다.
        analyzers.append(CopySignatureAnalyzer())
        #if !targetEnvironment(simulator)
        analyzers.append(FeaturePrintAnalyzer())
        #endif
        return analyzers
    }
}
