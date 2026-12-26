#!/bin/sh
# Chaenpics 앱 타깃의 마지막 빌드 단계. project.yml의 postBuildScripts가 부른다. 읽기만 한다.
#
# LOCAL 조건이 있는 빌드(Local 설정): 가짜 로그인과 로컬 네트워크 예외가 실제로 들어갔는지 본다.
# 그 밖의 빌드(Debug, Staging, Prod, Release): 가짜 로그인 코드와 평문 HTTP 예외가 없는지 보고, 있으면 빌드를 멈춘다.
# DEBUG 조건이 없는 빌드(Staging, Prod, Release): 기준값 실험실(사진 앱의 사진을 읽는 개발용 화면)이 없는지 본다.
# Prod 빌드: 저장소가 http(서버)이고, 서버 주소가 https이며 자리 표시자(SUBDOMAIN)나 staging 주소가 아닌지 본다. 진짜 사진이 staging에 올라가거나
# 닿지 않는 주소나 목데이터 앱으로 깔리는 것을 막는다. 모르는 설정 이름이면 멈춘다.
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
case "${CONFIGURATION:-}" in
Debug | Local | Staging | Release) ;;
Prod)
  REPOSITORY=$("$BUDDY" -c "Print :ChaenpicsRepository" "$PLIST" 2>/dev/null || true)
  if [ "$REPOSITORY" != http ]; then
    echo "error: Prod 빌드의 저장소가 http가 아니다($REPOSITORY). project.yml의 Prod 설정에 CHAENPICS_REPOSITORY: http가 있는지 본다." >&2
    exit 1
  fi
  URL=$("$BUDDY" -c "Print :ChaenpicsAPIBaseURL" "$PLIST" 2>/dev/null || true)
  case "$URL" in
  https://*) ;;
  *)
    echo "error: Prod 빌드의 서버 주소가 https가 아니다($URL). ios/Config/Prod.local.xcconfig를 본다(docs/APPLE.md 3번)." >&2
    exit 1
    ;;
  esac
  case "$URL" in
  *SUBDOMAIN*)
    echo "error: Prod 빌드의 서버 주소가 자리 표시자 그대로다. ios/Config/Prod.local.xcconfig에 prod 주소를 적는다(docs/APPLE.md 3번)." >&2
    exit 1
    ;;
  esac
  if printf '%s' "$URL" | grep -qi staging; then
    echo "error: Prod 빌드에 staging 주소가 들어갔다. ios/Config/Prod.local.xcconfig를 본다." >&2
    exit 1
  fi
  ;;
*)
  # 새 설정이 위 검사를 조용히 건너뛰지 않게 한다. 서버를 쓰는 설정이면 Prod처럼 주소 검사를 더한다.
  echo "error: 모르는 설정 이름($CONFIGURATION)이다. 이 스크립트의 설정 목록에 더하고, 어떤 검사가 필요한지 정한다." >&2
  exit 1
  ;;
esac
touch "$STAMP"
