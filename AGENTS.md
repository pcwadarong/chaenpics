# Chaenpics — AGENTS.md

나 혼자 쓰는 사진 보관 앱. 원본은 Cloudflare R2, 폴더·메타는 D1, 앱은 SwiftUI(iOS).
기획 전체는 `docs/PLAN.md`, 디자인 토큰은 `docs/DESIGN.md`, 화면 시안은 `docs/mockups/`에 있다. Xcode 프로젝트는 `ios/project.yml`(XcodeGen)로만 고친다. 작업 전에 관련 부분을 먼저 읽는다.

---

## 0. 데이터 안전 규칙 (가장 먼저, 예외 없음)

이 앱은 사진의 **유일한 사본**이 될 수 있다. 아래 규칙은 어떤 작업에서도 어기지 않는다.
애매하면 멈추고 사람에게 묻는다.

1. **기본 환경은 local이다.** 명시적으로 지시받지 않으면 staging·prod에 연결하거나 쓰지 않는다.
   - 환경은 `local`(목데이터, wrangler 로컬 D1/R2) / `staging`(테스트 버킷) / `prod` 세 가지.
   - prod 토큰·주소는 레포와 `.env`에 두지 않는다. 코드에 하드코딩하지 않는다.
2. **원본을 지우는 코드 경로는 하나뿐이다.** `api/src/jobs/purgeTrash.ts`(휴지통에서 30일이 지난 것, 또는 장 수와 되돌릴 수 없음을 확인받은 "지금 비우기").
   - 다른 곳에서 R2 `delete`를 호출하는 코드를 새로 만들지 않는다.
   - `purgeTrash`를 고쳐야 하면 고치기 전에 사람에게 확인받는다.
3. **앱·개발용 API 토큰에는 지우기 권한을 주지 않는다.** 지우기 권한은 purge 작업 전용 토큰에만 있다.
4. **원본 파일 바이트는 수정하지 않는다.** 날짜·위치 수정은 DB의 `*_override` 컬럼에만 쓴다.
   수정값을 파일에 쓰는 건 내보내기할 때 만든 **사본**에만 한다.
5. **DB 마이그레이션은 추가만 한다.** 테이블 drop, 컬럼 삭제·이름 변경, 데이터 일괄 UPDATE/DELETE는
   사람의 명시적 승인 없이 하지 않는다. 승인받은 경우에도 먼저 전체 데이터 내보내기를 한다.
   - 예외 기록: 0008 RAW 칸은 배포 전에 소유자 허락으로 묶음 방식으로 바꿨다(2026-12-22, #15). 이 한 번뿐이다.
6. **여러 장에 한꺼번에 적용하는 작업**(이동, 날짜 바꾸기, 태그, 삭제)은 먼저 대상 개수를 보여주고
   확인을 받은 뒤 실행한다. 되돌릴 수 있게 변경 기록을 남긴다.
   - 예외(소유자 승인, PR 81): 앱이 좌표로 찾은 장소 이름을 비어 있는 `place_name`, `place_detail` 칸에만
     채우는 작업은 개수 확인 없이 한 장씩 보낸다. 사람이 쓴 이름은 덮지 않고, 변경 기록은 남긴다.
     사용자가 고른 값을 여러 장에 쓰는 일에는 이 예외를 쓰지 않는다(`docs/PLAN.md` "장소 이름과 지도").
   - 예외(소유자 결정, 2026-12-22, #15): RAW와 JPEG 묶음 한 칸의 태그와 즐겨찾기는 한 장처럼 다뤄 개수 확인 없이
     두 장에 같이 쓴다. 날짜는 장 수를 보여주고 확인받는다.
7. **R2 버킷 잠금(올린 뒤 30일 삭제·덮어쓰기 금지) 설정을 끄거나 바꾸지 않는다.**
8. **테스트와 개발에는 목데이터만 쓴다.** 실제 사진을 테스트 픽스처로 쓰거나 레포에 넣지 않는다.
9. **같은 키로 덮어쓰지 않는다.** R2 키는 `originals/{sha256}.{ext}`처럼 내용 해시로 정하고,
   이미 있으면 건너뛴다.

---

## 1. 개발 단계

1. **로컬 + 목데이터**: 서버 없이 화면과 흐름을 완성한다.
   - iOS: `PhotoRepository` 프로토콜 + `MockPhotoRepository`(목데이터 JSON + 단색 이미지).
   - API: `wrangler dev` 로컬 모드(로컬 D1/R2). 시드 스크립트로 목데이터를 채운다.
2. **서버 올리기**: staging 버킷·DB에서 실제 업로드를 검증한 뒤 prod를 연다.
   prod 첫 업로드 전에 버킷 잠금과 토큰 권한을 사람이 직접 확인한다.
3. **이후**: 작은 수정과 기능 추가만. 한 번에 한 기능, 작은 단위로.

---

## 2. 레포 구조

```
ios/        Xcode 프로젝트 (SwiftUI)
api/        Cloudflare Worker (TypeScript, wrangler)
  src/routes/     HTTP 라우트
  src/jobs/       예약 작업 (purgeTrash, 알림)
  migrations/     D1 마이그레이션 (추가만)
  seed/           로컬 목데이터
web/        맥용 웹 뷰어 (Vite + TypeScript). 배포(Cloudflare Pages)는 로그인(#18) 뒤
docs/       PLAN.md, DESIGN.md
```

---

## 3. 설계 원칙

- **폴더는 진짜 폴더.** 사진 한 장은 `folder_id` 하나만 가진다. 폴더 안에 폴더 가능.
- **폴더 = 그때 그랬지(회고 단위), 태그 = 누구·무엇.** 연도 폴더는 만들지 않는다(날짜별 보기가 맡음).
- **필름 롤은 폴더가 아니라 사진 정보**(`film_stock`, `roll_no`). 여행 중 필름도 여행 폴더로 간다.
- **자동으로 알 수 있는 건 태그로 만들지 않는다**: 날짜, 장소, 카메라, 필름 롤, 동영상·스크린샷 여부.
- **무거운 계산은 폰에서**: 해시, 썸네일, 중복·얼굴 판별. 서버는 저장과 목록만.
- **원본 업·다운로드는 R2와 직접**(서명된 주소). Worker는 무거운 일을 하지 않는다.

### 폴더 고르는 순서 (폴더 추천 로직도 이 순서)

1. 목적이 끝나면 지울 캡처·문서 → `아카이브`
2. 블로그에 쓰고 지울 사진(음식, 대충 찍은 일상) → `블로그 대기`
3. 여행 중에 찍음(누구랑이든, 필름이든) → `여행 / YYYY.MM 장소`
4. 오래 간직(잘 찍은 사진, 인물, 강아지) → `간직`
5. 아직 모름 → `받은 편지함`

### 태그 규칙

- 태그 그룹은 `topic`(무엇) / `occasion`(자리) / `mood`(느낌), 합쳐서 20개 안쪽.
- 사람·반려동물은 `person`/`pet`으로 인물 탭에서 따로 관리한다.
- 새 태그는 `temporary`로 시작한다. 30일 안에 5장 이상 쓰이면 `fixed`, 아니면 정리 화면에서 지울지 묻는다.
- 새 태그를 만들 때 비슷한 이름의 태그를 먼저 제안한다.

---

## 4. 디자인

토큰은 `docs/DESIGN.md`. 요약:

- 모서리 0, 외곽선 1.5px `#1A1A1A`, 그림자 없음, 사진 그리드 간격 2px.
- 색: 잉크 `#1A1A1A`, 종이 `#F5F5F3`, 화이트 `#FFFFFF`, 연필 `#555555`,
  메인 민트 `#85CED1`(선택·주요 버튼만), 레드 `#C93A15`(삭제만). 그 외 색은 사진이 맡는다.
- 글꼴: 본문 Apple SD Gothic Neo(시스템 글꼴), 제목 느좋체 Bold, 날짜·용량·EXIF는 Orbit.
- 하단 탭: 폴더 / 정리 / 인물 / 설정. 내보내기·옮기기는 선택 후 시트로 연다.

---

## 5. 작업 방식

- 작업 시작 전에 어느 환경(local/staging/prod)에서 하는지 한 줄로 밝힌다.
- 데이터 모양이 바뀌는 작업은 `docs/PLAN.md`의 데이터 모델 표도 같이 고친다.
- 위 0번 규칙에 걸리는 작업은 코드를 쓰기 전에 멈추고 무엇을 왜 하려는지 묻는다.

---

## 6. 개인 스킬 (말하지 않아도 항상)

작업을 시작할 때 아래 표에서 맞는 스킬의 `SKILL.md`를 **사용자가 말하지 않아도 먼저 읽고 따른다.** Claude Code와 Codex 모두 같다.

| 하는 일 | 읽을 것 (`.agents/skills/` 아래) |
| --- | --- |
| 코드를 쓰거나 고침 | `dev-style/SKILL.md` |
| 화면을 만들거나 고침 | `ui-build/SKILL.md` |
| 문서, 이슈, PR 본문, 커밋 메시지 | `writing/SKILL.md`와 거기서 가리키는 파일 |
| 커밋 정리, PR 올리기 | `pr-create/SKILL.md` |
| 셀프 리뷰 | `pr-self-review/SKILL.md` |
| 받은 리뷰 처리 | `pr-follow-review/SKILL.md` |
| 다른 세션에 넘길 프롬프트 | `handoff-prompt/SKILL.md` |
| 스킬 추가, 정리 | `skill-care/SKILL.md` |

- 원본은 비공개 레포 `employment`의 `11-agent/skills`다. 세션을 열 때 훅이 `scripts/sync-skills.sh`로 origin의 최신을 받는다. 링크는 커밋하지 않는다.
- 폴더가 비어 있으면 `scripts/sync-skills.sh`를 직접 실행한다.
- 같은 이름의 전역 스킬과 내용이 다르면 `.agents/skills`의 파일을 따른다.
- 이 문서와 스킬이 부딪히면 이 문서가 이긴다. 0번 규칙은 어떤 스킬로도 풀 수 없다.

---

## 7. 이슈와 PR

릴리즈 브랜치와 태그는 만들지 않는다. 모든 변경은 `main`으로 바로 들어간다.

1. `main`에서 브랜치를 따고 PR의 base는 `main`으로 둔다. 머지는 squash만 쓴다.
2. 제목은 `feat:`, `fix:`, `refactor:`, `perf:`, `docs:`, `test:`, `chore:`, `ci:`, `build:` 중 하나로 시작하고 80자를 넘기지 않는다.
3. 본문은 `.github/pull_request_template.md`를 따르고, 끝낸 이슈를 `Closes #번호`로 적는다. 일부만 했으면 `Refs #번호`로 적어 이슈가 닫히지 않게 한다.
4. 담당자와 종류 라벨은 `.github/workflows/assign-and-label.yml`이 붙인다. PR을 올린 뒤 붙었는지 확인하고, 빠졌으면 `gh pr edit`으로 채운다. 영역 라벨(`ios`, `api`, `web`)은 직접 붙인다.
5. 리뷰는 고치거나 이유를 답글로 남긴 뒤 그 스레드를 resolve한다. 답글 없이 닫지 않고, 사용자의 결정을 기다리는 스레드는 열어 둔다.
6. 머지는 사용자가 시켰을 때만 한다. 머지 뒤 이슈가 닫혔는지 확인한다.

스레드를 resolve하는 명령:

```bash
gh api graphql -F pr=<PR 번호> -f query='query($pr:Int!){repository(owner:"pcwadarong",name:"chaenpics"){pullRequest(number:$pr){reviewThreads(first:100){nodes{id isResolved path comments(first:1){nodes{databaseId body}}}}}}}'
gh api graphql -f id=<스레드 id> -f query='mutation($id:ID!){resolveReviewThread(input:{threadId:$id}){thread{isResolved}}}'
```
