# 얼굴 벡터 모델

얼굴이 누구인지 가르는 벡터는 InsightFace의 작은 모델(buffalo_s의 `w600k_mbf`, 512차원)로 만들어요. 앱은 이 모델을 폰에서 돌리고, 사진은 폰 밖으로 나가지 않아요.

## 라이선스

| 무엇 | 라이선스 | 레포에 있나 |
| --- | --- | --- |
| InsightFace 코드 | MIT | 코드는 없어요. 정렬할 다섯 점의 자리 값(`arcface_dst`)만 `FaceAlignment.template`에 옮겨 왔어요 |
| `w600k_mbf` 가중치 | 비상업 연구용만 ([model zoo](https://github.com/deepinsight/insightface/tree/master/model_zoo)) | **없음** |
| 변환 스크립트 `ios/tools/make-face-model.sh`, `ios/tools/face-model/convert.py` | 이 레포 | 있음 |

- 이 앱은 소유자 혼자 쓰고 배포하지 않아서 비상업 연구용 조건 안에서 써요(소유자 결정, #17).
- 레포가 공개라 가중치를 커밋하면 재배포가 돼요. 그래서 가중치와 변환 결과는 레포와 Git LFS 어디에도 넣지 않고, 공식 배포처에서 받아 바꾸는 스크립트만 둬요. 결과 폴더는 `.gitignore`에 있어요.
- 앱을 다른 사람에게 배포하게 되면 이 모델은 쓸 수 없어요. 그때는 상업 사용이 되는 모델로 바꾸고 이 문서와 `CoreMLFaceEmbeddingModel.modelName`을 같이 바꿔요.

## 만드는 법

```bash
ios/tools/make-face-model.sh
```

1. 공식 배포처(InsightFace GitHub 릴리스 v0.7의 `buffalo_s.zip`)에서 받아 zip과 `w600k_mbf.onnx`의 SHA-256이 스크립트에 고정한 값과 같은지 봐요. 다르면 멈춰요.
2. 임시 폴더에 가상환경을 만들어 공개 PyPI에서 변환 도구(coremltools, torch, onnx, onnx2torch)를 받아요. 맞는 파이썬(3.10~3.13)이 없으면 uv로 파이썬 3.12도 그 임시 폴더에 받아요. 끝나면 임시 폴더를 통째로 지워요.
3. ONNX를 PyTorch로 바꾼 뒤 Core ML(mlprogram, iOS 17)로 바꾸고, 정해진 난수 입력 네 개로 원본과 같은 벡터가 나오는지 봐요(코사인 유사도 0.999 이상). 2026-12-23에 돌렸을 때 0.99997이었어요.
4. `ios/Chaenpics/Resources/FaceModel/FaceEmbedding.mlmodelc`(약 6.6MB)로 컴파일해 둬요. 앱을 다시 빌드하면 들어가요. `xcodegen`은 다시 돌리지 않아도 돼요(폴더째 복사해요).

## 모델이 없을 때

- 앱은 모델 없이도 빌드되고 돌아요. CI와 단위 테스트도 모델 없이 돌아요. 벡터를 계산하는 부분은 모델을 주입받아서, 테스트는 가짜 모델로 봐요.
- 모델이 없으면 얼굴은 지금처럼 벡터 `[]`로 올라가고 묶이지 않아요.
- 모델 파일이 있는데 열리지 않아도 같아요. 처음 한 번만 열어 보고, 실패하면 그 실행 동안은 모델이 없는 것처럼 둬요.
- 모델을 넣은 빌드가 처음 돌면 이미 벡터 없이 올린 얼굴도 같은 얼굴 id로 다시 올려요. 서버는 얼굴을 늘리지 않고 빈 벡터만 채워요. 이름과 숨김은 그 얼굴에 그대로 남아요.

## 앱이 하는 일

| 단계 | 하는 곳 | 내용 |
| --- | --- | --- |
| 얼굴 찾기 | `FaceDetectAnalyzer` | 512px 썸네일에서 Vision으로 얼굴 사각형을 찾아 장부에 남겨요 |
| 얼굴 정렬 | `FaceEmbeddingAnalyzer`, `FaceAlignment` | 장부의 사각형마다 Vision 얼굴 점에서 눈 둘, 코끝, 입 양 끝을 골라 InsightFace와 같은 자리로 옮겨 112×112로 잘라요. 점을 못 찾으면 사각형으로 어림해요 |
| 벡터 | `CoreMLFaceEmbeddingModel` | 512차원을 길이 1로 맞추고 소수 넷째 자리로 줄여 장부에 위치와 함께 남겨요 |
| 올리기 | `FaceUploader` | 위치가 장부와 같은 얼굴에만 벡터를 붙여 `POST /faces`로 보내요 |

얼굴 위치를 다시 찾지 않고 장부의 위치로 자르는 건, 서버의 얼굴 id가 사진 안의 순번이라 다시 찾아 개수가 바뀌면 벡터가 옆 얼굴의 id에 붙기 때문이에요.

묶는 기준값은 `FaceClusterer.maxDistance`(지금 코사인 거리 0.55)예요. 근거와 남은 일은 `docs/PLAN.md` "얼굴"에 있어요.
