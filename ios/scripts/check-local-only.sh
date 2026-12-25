#!/bin/sh
# Chaenpics 앱 타깃의 마지막 빌드 단계. project.yml의 postBuildScripts가 부른다. 읽기만 한다.
#
# LOCAL 조건이 있는 빌드(Local 설정): 가짜 로그인과 로컬 네트워크 예외가 실제로 들어갔는지 본다.
# 그 밖의 빌드(Debug, Staging, Release, 앞으로 생길 prod): 가짜 로그인 코드와 평문 HTTP 예외가 없는지 보고, 있으면 빌드를 멈춘다.
# DEBUG 조건이 없는 빌드(Staging, Release, 앞으로 생길 prod): 기준값 실험실(사진 앱의 사진을 읽는 개발용 화면)이 없는지 본다.
set -eu

PLIST="$SCRIPT_INPUT_FILE_0"
BINARY="$SCRIPT_INPUT_FILE_1"
STAMP="$SCRIPT_OUTPUT_FILE_0"
BUDDY=/usr/libexec/PlistBuddy
# 가짜 로그인 타입 이름. Network/LocalLogin.swift와 같아야 한다. 다르면 Local 빌드가 여기서 멈춰 알려 준다.
LOGIN_SYMBOL=LocalLogin
# 기준값 실험실의 타입 이름 앞부분. Settings/ThresholdLab/의 타입이 모두 이 이름으로 시작한다.
LAB_SYMBOL=ThresholdLab

has_login() { grep -qa "$LOGIN_SYMBOL" "$BINARY"; }
has_lab() { grep -qa "$LAB_SYMBOL" "$BINARY"; }
has_key() { "$BUDDY" -c "Print :$1" "$PLIST" >/dev/null 2>&1; }

case " ${SWIFT_ACTIVE_COMPILATION_CONDITIONS:-} " in
*" LOCAL "*)
  if ! has_login; then
    echo "error: LOCAL 빌드인데 $LOGIN_SYMBOL 이 앱에 없다. 이름이 바뀌었으면 이 스크립트도 고친다." >&2
    exit 1
  fi
  for key in NSAppTransportSecurity:NSAllowsLocalNetworking NSLocalNetworkUsageDescription; do
    if ! has_key "$key"; then
      echo "error: Local 빌드의 Info.plist에 $key 가 없다. scripts/make-local-info-plist.sh를 본다." >&2
      exit 1
    fi
  done
  ;;
*)
  if has_login; then
    echo "error: $CONFIGURATION 빌드에 가짜 로그인($LOGIN_SYMBOL)이 들어갔다. #if LOCAL 밖에서 쓰는 곳을 찾는다." >&2
    exit 1
  fi
  for key in NSAppTransportSecurity NSLocalNetworkUsageDescription; do
    if has_key "$key"; then
      echo "error: $CONFIGURATION 빌드의 Info.plist에 $key 가 있다. 평문 HTTP 예외는 Local 빌드에만 둔다." >&2
      exit 1
    fi
  done
  ;;
esac

case " ${SWIFT_ACTIVE_COMPILATION_CONDITIONS:-} " in
*" DEBUG "*)
  if ! has_lab; then
    echo "error: DEBUG 빌드인데 $LAB_SYMBOL 이 앱에 없다. 이름이 바뀌었으면 이 스크립트도 고친다." >&2
    exit 1
  fi
  ;;
*)
  if has_lab; then
    echo "error: $CONFIGURATION 빌드에 기준값 실험실($LAB_SYMBOL)이 들어갔다. #if DEBUG 밖에서 쓰는 곳을 찾는다." >&2
    exit 1
  fi
  ;;
esac
touch "$STAMP"
