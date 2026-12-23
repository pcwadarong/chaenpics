"""InsightFace w600k_mbf(ONNX)를 Core ML로 바꾼다. make-face-model.sh가 임시 가상환경에서 부른다.

입력 `face`는 [1, 3, 112, 112] float32, RGB 순서이고 값은 (픽셀 - 127.5) / 127.5다(InsightFace ArcFaceONNX와 같다).
정렬한 얼굴을 이 모양으로 만드는 건 앱(`FaceEmbeddingAnalyzer`)이 한다. 모델 안에 넣지 않아야 앱의 단위 테스트가 가짜 모델로 볼 수 있다.
출력 `embedding`은 [1, 512]이고 길이를 1로 맞추지 않은 값이다. 앱이 맞춘다.

바꾼 모델이 원본과 같은 답을 내는지 정해진 난수 입력으로 확인하고, 다르면 멈춘다.
"""

import sys

import coremltools as ct
import numpy as np
import onnx
import onnx2torch
import torch
from onnx.reference import ReferenceEvaluator

SIZE = 112
# 원본과 바꾼 모델의 벡터 사이 코사인 유사도의 하한. Core ML은 16비트로 계산해 조금 다르다. 얼굴 기준값(코사인 거리 0.5 안팎)보다 훨씬 작은 차이다.
MIN_AGREEMENT = 0.999


def cosine(a, b):
    a, b = a.ravel().astype(np.float64), b.ravel().astype(np.float64)
    return float(a @ b / (np.linalg.norm(a) * np.linalg.norm(b)))


def main(onnx_path, out_path, source_sha):
    graph = onnx.load(onnx_path)
    input_name = graph.graph.input[0].name

    model = onnx2torch.convert(graph).eval()
    example = torch.zeros(1, 3, SIZE, SIZE)
    traced = torch.jit.trace(model, example)

    mlmodel = ct.convert(
        traced,
        inputs=[ct.TensorType(name="face", shape=(1, 3, SIZE, SIZE), dtype=np.float32)],
        outputs=[ct.TensorType(name="embedding", dtype=np.float32)],
        convert_to="mlprogram",
        minimum_deployment_target=ct.target.iOS17,
    )
    mlmodel.short_description = "얼굴 벡터 512차원 (InsightFace buffalo_s w600k_mbf). 비상업 연구용 가중치, 레포에 넣지 않음"
    mlmodel.license = "InsightFace 모델: 비상업 연구용만. 코드: MIT"
    mlmodel.version = "w600k_mbf"
    mlmodel.user_defined_metadata["source_sha256"] = source_sha

    reference = ReferenceEvaluator(graph)
    rng = np.random.default_rng(17)
    for index in range(4):
        face = rng.uniform(-1, 1, size=(1, 3, SIZE, SIZE)).astype(np.float32)
        expected = reference.run(None, {input_name: face})[0]
        with torch.no_grad():
            traced_out = traced(torch.from_numpy(face)).numpy()
        coreml_out = mlmodel.predict({"face": face})["embedding"]
        if coreml_out.shape != (1, 512):
            sys.exit(f"출력 모양이 [1, 512]가 아니다: {coreml_out.shape}")
        torch_agreement = cosine(expected, traced_out)
        coreml_agreement = cosine(expected, coreml_out)
        print(f"입력 {index}: torch {torch_agreement:.6f}, Core ML {coreml_agreement:.6f}")
        if min(torch_agreement, coreml_agreement) < MIN_AGREEMENT:
            sys.exit("바꾼 모델이 원본과 다른 벡터를 낸다")

    mlmodel.save(out_path)


if __name__ == "__main__":
    main(*sys.argv[1:4])
