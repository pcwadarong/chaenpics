# Chaenpics

혼자 쓰는 사진 보관 앱. 폴더로 정리하고, 중복과 용량을 관리하고, 필름 스캔과 메모를 함께 남긴다.

- 앱: SwiftUI (iOS)
- 서버: Cloudflare Worker + D1 + R2
- 기획: [docs/PLAN.md](docs/PLAN.md) · 디자인: [docs/DESIGN.md](docs/DESIGN.md) · 작업 규칙: [AGENTS.md](AGENTS.md)

## 지금 단계

1단계: 로컬 + 목데이터. 실제 사진과 실제 서버는 아직 연결하지 않는다.

앱은 빌드 설정으로 저장소를 고른다. 설정은 `ios/project.yml`에 있다.

| 설정 | 저장소 | 쓰는 곳 |
| --- | --- | --- |
| Debug, Release | 목데이터 | 평소 실행과 테스트 (`Chaenpics` 스킴) |
| Local | 내 맥의 로컬 서버 `http://localhost:8787` | `ChaenpicsLocal` 스킴. 서버는 `api/`에서 `npm run dev`로 먼저 띄운다 |

Local 빌드에만 가짜 로그인(`#if LOCAL`)과 로컬 네트워크의 평문 HTTP 예외가 들어간다. 예외는 `ios/scripts/make-local-info-plist.sh`가 만든 Local 전용 Info.plist에 있다. 빌드 마지막에 `ios/scripts/check-local-only.sh`가 결과 앱을 읽어, Local에 둘이 빠졌거나 다른 빌드에 들어갔으면 빌드를 멈춘다.
지금은 서버가 `localhost`로 온 요청만 받아서 시뮬레이터에서만 붙는다. 실기기로 붙이려면 서버가 맥의 주소로 온 요청도 받고, `CHAENPICS_API_BASE_URL`을 그 주소로 바꿔야 한다.
