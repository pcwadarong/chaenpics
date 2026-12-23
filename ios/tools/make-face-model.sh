#!/usr/bin/env bash
# 얼굴 벡터 모델(InsightFace buffalo_s의 w600k_mbf)을 공식 배포처에서 받아 Core ML로 바꿔 앱 리소스 자리에 둔다.
#
# 가중치는 "비상업 연구용만" 라이선스라 레포에 넣으면 재배포가 된다. 그래서 레포에는 이 스크립트만 두고
# 결과(ios/Chaenpics/Resources/FaceModel/FaceEmbedding.mlmodelc)는 .gitignore에 있다. 라이선스는 docs/FACE_MODEL.md.
# 모델이 없어도 앱은 빌드되고 돈다. 그때는 얼굴을 벡터 없이 올리고 묶지 않는다.
#
# 받은 파일은 아래 SHA-256과 같을 때만 쓴다. 배포처의 파일이 바뀌면 멈춘다.
# 파이썬 패키지는 임시 폴더의 가상환경에 공개 PyPI에서 받고, 끝나면 폴더째 지운다. 홈과 레포에는 남기지 않는다.
# coremltools 9.0이 파이썬 3.13까지라, 맞는 파이썬이 없으면 uv로 3.12를 같은 임시 폴더에 받는다(python-build-standalone).
#
# 쓰는 법: ios/tools/make-face-model.sh   (맥, Xcode 명령줄 도구 필요. 내려받기 약 130MB)
set -euo pipefail

ZIP_URL="https://github.com/deepinsight/insightface/releases/download/v0.7/buffalo_s.zip"
ZIP_SHA256="d85a87f503f691807cd8bb97128bdf7a0660326cd9cd02657127fa978bab8b5e"
ONNX_NAME="w600k_mbf.onnx"
ONNX_SHA256="9cc6e4a75f0e2bf0b1aed94578f144d15175f357bdc05e815e5c4a02b319eb4f"
PYPI="https://pypi.org/simple"
# 함께 시험한 버전. coremltools 9.0은 torch 2.7.0까지 시험했다.
PACKAGES=("coremltools==9.0" "torch==2.7.0" "onnx==1.18.0" "onnx2torch==1.5.15" "numpy==2.2.6")

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
dest="$here/../Chaenpics/Resources/FaceModel"

work="$(mktemp -d -t chaenpics-face-model)"
trap 'rm -rf "$work"' EXIT

check_sha() {
  local actual
  actual="$(shasum -a 256 "$1" | cut -d' ' -f1)"
  if [[ "$actual" != "$2" ]]; then
    echo "SHA-256이 달라요: $1" >&2
    echo "  기대 $2" >&2
    echo "  실제 $actual" >&2
    exit 1
  fi
}

echo "모델 받는 중: $ZIP_URL"
curl --fail --location --silent --show-error --output "$work/buffalo_s.zip" "$ZIP_URL"
check_sha "$work/buffalo_s.zip" "$ZIP_SHA256"
mkdir "$work/model"
unzip -q "$work/buffalo_s.zip" "$ONNX_NAME" -d "$work/model"
check_sha "$work/model/$ONNX_NAME" "$ONNX_SHA256"

# 가상환경. 파이썬과 패키지 캐시까지 모두 임시 폴더 안에 둔다.
export PIP_INDEX_URL="$PYPI" PIP_CONFIG_FILE=/dev/null PIP_DISABLE_PIP_VERSION_CHECK=1 PIP_CACHE_DIR="$work/pip-cache"
export UV_INDEX_URL="$PYPI" UV_NO_CONFIG=1 UV_CACHE_DIR="$work/uv-cache" UV_PYTHON_INSTALL_DIR="$work/python" UV_PYTHON_BIN_DIR="$work/python-bin"
python=""
for candidate in python3.12 python3.13 python3.11 python3.10; do
  if command -v "$candidate" >/dev/null; then python="$(command -v "$candidate")"; break; fi
done
if [[ -n "$python" ]]; then
  "$python" -m venv "$work/venv"
  "$work/venv/bin/pip" install --quiet "${PACKAGES[@]}"
else
  echo "맞는 파이썬이 없어 임시 폴더에 파이썬 3.12를 받아요"
  python3 -m venv "$work/boot"
  "$work/boot/bin/pip" install --quiet "uv==0.14.0"
  # --no-bin: 그냥 설치하면 ~/.local/bin에 python3.12 링크를 남기고, 임시 폴더가 지워지면 깨진 링크가 된다.
  "$work/boot/bin/uv" python install --quiet --no-bin 3.12
  "$work/boot/bin/uv" venv --quiet --python 3.12 "$work/venv"
  VIRTUAL_ENV="$work/venv" "$work/boot/bin/uv" pip install --quiet "${PACKAGES[@]}"
fi

echo "Core ML로 바꾸는 중"
# -I: 현재 폴더와 스크립트 폴더의 파이썬 파일을 읽지 않는다. 경로는 인자로만 넘긴다.
# CFFIXED_USER_HOME: 변환을 확인하며 Core ML을 돌리면 홈의 Library/Caches/python에 캐시를 남겨서 임시 폴더로 돌린다.
mkdir "$work/home"
(cd "$work" && CFFIXED_USER_HOME="$work/home" "$work/venv/bin/python" -I -W ignore "$here/face-model/convert.py" \
  "$work/model/$ONNX_NAME" "$work/FaceEmbedding.mlpackage" "$ONNX_SHA256")
xcrun coremlcompiler compile "$work/FaceEmbedding.mlpackage" "$work/compiled" >/dev/null

mkdir -p "$dest"
rm -rf "$dest/FaceEmbedding.mlmodelc"
mv "$work/compiled/FaceEmbedding.mlmodelc" "$dest/"
echo "만들었어요: $dest/FaceEmbedding.mlmodelc"
echo "앱을 다시 빌드하면 들어가요. 레포에 커밋하지 마세요(.gitignore에 있어요)."
