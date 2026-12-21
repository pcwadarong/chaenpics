#!/bin/sh
# Chaenpics 앱 타깃의 첫 빌드 단계. project.yml의 preBuildScripts가 부른다.
# Local 설정은 이 사본을 Info.plist로 쓴다(INFOPLIST_FILE). 다른 설정은 사본을 만들기만 하고 쓰지 않는다.
# 처리가 끝난 Info.plist를 나중에 고치면 증분 빌드에서 Xcode가 처리를 다시 하지 않아 예외가 빠진다. 그래서 처리 전에 넣는다.
set -eu

SRC="$SCRIPT_INPUT_FILE_0"
OUT="$SCRIPT_OUTPUT_FILE_0"
BUDDY=/usr/libexec/PlistBuddy

cp "$SRC" "$OUT"
case " ${SWIFT_ACTIVE_COMPILATION_CONDITIONS:-} " in
*" LOCAL "*)
  # 시뮬레이터는 localhost로 닿는다. 실기기는 맥의 .local 이름으로 닿아야 해서 로컬 네트워크만 평문을 허용한다.
  "$BUDDY" \
    -c "Add :NSAppTransportSecurity dict" \
    -c "Add :NSAppTransportSecurity:NSAllowsLocalNetworking bool true" \
    -c "Add :NSLocalNetworkUsageDescription string 맥에서 띄운 개발용 서버에 연결할 때 써요" \
    "$OUT"
  ;;
esac
