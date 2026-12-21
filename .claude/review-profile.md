# 리뷰 프로필

`pr-create`, `pr-self-review`, `pr-follow-review` 스킬이 읽는다. PR 절차는 `AGENTS.md` 7번이다.

## 꼭 반영할 것

- `AGENTS.md` 0번 데이터 안전 규칙을 어기는 코드. 스타일 지적처럼 보여도 넘기지 않는다
- 여러 장에 적용하는 작업에서 개수 확인이나 되돌리기 기록이 빠진 자리
- 시간대에 따라 날짜가 달라지는 로직

## 무시할 것

- `docs/DESIGN.md`와 어긋나는 디자인 제안(둥근 모서리, 그림자, 새 색)
- 다중 사용자, 공유, 권한 관리를 전제로 한 제안

## 검증 명령

### ios

`.xcodeproj`와 `Info.plist`는 커밋하지 않는다. 처음 받았거나 `project.yml`, 파일 구성이 바뀌었으면 먼저 만든다.

```bash
cd ios
xcodegen generate
xcodebuild -project Chaenpics.xcodeproj -scheme Chaenpics -destination 'platform=iOS Simulator,name=iPhone 17' build
```

빌드 설정이나 `Network/`를 바꿨으면 Local과 Release도 빌드한다. 가짜 로그인과 평문 HTTP 예외가 Local에만 있는지 빌드의 마지막 단계(`scripts/check-local-only.sh`)가 확인한다.

```bash
xcodebuild -project Chaenpics.xcodeproj -scheme ChaenpicsLocal -configuration Local -destination 'platform=iOS Simulator,name=iPhone 17' build
xcodebuild -project Chaenpics.xcodeproj -scheme Chaenpics -configuration Release -destination 'platform=iOS Simulator,name=iPhone 17' build
```

작은 것에서 큰 것으로 확인한다. UI 다듬기와 최적화는 미리 파지 않고 문제가 생겼을 때 본다. 다만 사진을 잃거나, 다른 사진에 저장되거나, 되돌릴 수 없는 일은 처음부터 꼼꼼히 본다.

| 언제 | 무엇을 | `xcodebuild ... test`에 붙이는 것 |
| --- | --- | --- |
| 고치는 중 | 고친 부분의 단위 테스트 | `-only-testing:ChaenpicsTests/PhotoEditorTests` |
| 여러 조각이 맞물릴 때 | 단위 테스트 전부, 건드린 흐름의 화면 테스트 하나 | `-only-testing:ChaenpicsTests`, `-only-testing:ChaenpicsUITests/FolderUITests/testCreateFolders` |
| PR 전 | 전부 한 번 | 붙이지 않는다 |
| PR 전, 화면 배치를 바꿨을 때 | iPhone SE에서 배치에 걸리는 세 개만 | 아래 명령 |

```bash
xcodebuild -project Chaenpics.xcodeproj -scheme Chaenpics -destination 'platform=iOS Simulator,name=iPhone 17' test
xcodebuild -project Chaenpics.xcodeproj -scheme Chaenpics -destination 'platform=iOS Simulator,name=iPhone SE (3rd generation)' \
  -only-testing:ChaenpicsUITests/FolderUITests/testLargestTextSize \
  -only-testing:ChaenpicsUITests/PhotoScreenUITests/testLargestTextSize \
  -only-testing:ChaenpicsUITests/PhotoScreenUITests/testGridKeepsPlaceAfterDateChange test
```

iPhone SE 시뮬레이터가 없으면 `xcrun simctl create 'iPhone SE (3rd generation)' 'iPhone SE (3rd generation)'`로 만든다.

`Pager.swift`나 `PhotoPager.swift`를 고쳤으면 `testRapidSwipesKeepPhotoAndInfoTogether`를 `TEST_RUNNER_SWIPE_ROUNDS=30`으로 돌린다. 가끔만 어긋나는 문제라 기본 8번으로는 놓칠 수 있다.

테스트를 어디에 둘지는 무엇이 깨질 수 있는지로 정한다.

- **단위(`ChaenpicsTests`)**: 값, 순서, 문구, 상태 바뀜, 저장 실패와 재시도, 저장이 겹치는 순서. 화면이 상태를 제대로 보여주는지도 `HostedScreen`으로 그 화면만 띄워 본다. 저장이나 읽기가 끝나는 때는 지연 시간이 아니라 `Gate`로 정한다.
- **화면(`ChaenpicsUITests`)**: 손가락으로 넘기기와 쓸어 돌아가기, 스크롤 위치, 시트와 키보드, 가장 큰 글자에서 잘림. 기능마다 중요한 흐름 하나를 두고, 새로 볼 것은 앱을 다시 켜지 않고 그 흐름에 넣는다. 경우의 수는 여기서 늘리지 않는다.

요소를 기다릴 때는 `waitForExistence` 대신 `appears(within:)`를 쓴다. `waitForExistence`는 이미 나온 요소도 1초를 쉬고 처음 확인한다. 병렬 실행은 켜지 않는다. 시뮬레이터를 복제해 켜는 시간이 더 길어 네 개 기준 73초에서 95초로 늘었다.

화면 테스트가 찍은 스크린샷은 결과 번들(`.xcresult`)에 남는다.

`PhotoScreenUITests`의 `testRapidSwipesKeepPhotoAndInfoTogether`(보이는 사진과 저장되는 사진이 같은지)와 `testGridKeepsPlaceAfterDateChange`(날짜를 바꾼 뒤 보던 자리)는 단위 테스트가 놓친 문제를 잡은 테스트라 지우거나 옮기지 않는다.

날짜를 다루는 코드를 바꿨으면 UTC로 한 번 더 돌린다. 시뮬레이터 안의 테스트 프로세스에는 `TZ`가 아니라 `TEST_RUNNER_TZ`로 넘겨야 전달된다.

```bash
TEST_RUNNER_TZ=UTC xcodebuild -project Chaenpics.xcodeproj -scheme Chaenpics -destination 'platform=iOS Simulator,name=iPhone 17' -only-testing:ChaenpicsTests test
```

`TZ를 정해 돌렸을 때` 테스트가 skipped가 아니라 passed여야 UTC가 실제로 적용된 것이다.

### api

Node 22.19 이상이 필요하다. Cloudflare 로그인은 하지 않는다.

```bash
cd api
npm ci
npm run typecheck
npm test
TZ=UTC npm test
```

`test`는 테스트마다 빈 로컬 서버를 띄우고 마이그레이션과 시드를 넣는다. R2 업로드도 서버가 준 서명된 주소로 실제로 요청한다.

스키마, 시드, 실행 방법을 바꿨으면 빈 DB에서 한 번에 되는지도 본다. `.wrangler/`는 로컬 목데이터다.

```bash
rm -rf .wrangler
npm run db:setup
npm run dev
```
