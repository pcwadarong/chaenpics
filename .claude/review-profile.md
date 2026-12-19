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
xcodebuild -project Chaenpics.xcodeproj -scheme Chaenpics -destination 'platform=iOS Simulator,name=iPhone 17' test
```

`test`는 번들 글꼴 이름이 실제로 조회되는지와 하단 탭 세 개가 눌리는지를 확인한다. 탭마다 찍은 스크린샷이 결과 번들(`.xcresult`)에 남는다.

날짜를 다루는 코드를 바꿨으면 UTC로 한 번 더 돌린다. 시뮬레이터 안의 테스트 프로세스에는 `TZ`가 아니라 `TEST_RUNNER_TZ`로 넘겨야 전달된다.

```bash
TEST_RUNNER_TZ=UTC xcodebuild -project Chaenpics.xcodeproj -scheme Chaenpics -destination 'platform=iOS Simulator,name=iPhone 17' -only-testing:ChaenpicsTests test
```

`TZ를 정해 돌렸을 때` 테스트가 skipped가 아니라 passed여야 UTC가 실제로 적용된 것이다.

### api

아직 코드가 없다. `api/`를 만드는 이슈에서 실제 명령을 여기에 적는다.
