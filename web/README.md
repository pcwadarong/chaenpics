# 웹 뷰어

맥에서 사진을 보는 웹페이지. 지금은 로컬에서만 돌고, 폴더 목록까지 보인다. 계획은 이슈 #21에 있다.

Node 22.19 이상이 필요하다.

```bash
# 먼저 로컬 api를 띄운다 (api/README.md)
cd api && npm ci && npm run db:setup && npm run dev   # http://localhost:8787

# 다른 터미널에서
cd web
npm ci
npm run dev        # http://localhost:5173
npm run lint
npm run typecheck
npm test
npm run build      # 빌드 뒤 가짜 로그인이 빠졌는지 확인한다
```

## api를 부르는 길

브라우저는 개발 서버의 `/api`로 부르고, 개발 서버가 `http://localhost:8787`로 넘긴다(`vite.config.ts`의 `server.proxy`). 같은 출처라서 api에 CORS를 더하지 않는다. `Host`를 바꾸지 않아 api의 `localhost` 검사를 그대로 통과한다. 이 검사는 인증이 아니다(api/README.md).

## 나눠 받기와 시점 맞추기

`src/api/client.ts`가 api/README.md "나눠 받기"의 규칙을 따른다.

| 상황 | 하는 일 |
| --- | --- |
| `next_cursor`가 있음 | 서버가 준 값을 그대로 `?cursor=`에 넣어 다음 장을 받는다 |
| 409 `list_changed` | 받은 목록을 모두 버리고 첫 목록부터 다시 받는다 |
| 목록끼리 `revision`이 다름 | 위와 같다 |
| 3번 연달아 위 두 경우 | `SnapshotUnstableError`. 받은 것은 쓰지 않고 "다시 시도"를 보여준다 |
| 그 밖의 오류 | 다시 받아도 같으므로 바로 `ApiError`를 던진다 |

여러 목록은 README가 정한 순서(가리키는 목록 먼저, `/folders` 마지막)대로 `readSnapshot`에 넘긴다.

## 가짜 로그인

로컬 api에는 로그인이 없다. 개발 서버에서는 `src/auth/devLogin.ts`가 로그인한 것처럼 만들고 화면 아래에 표시를 띄운다. 헤더는 붙이지 않는다.

`main.ts`는 `import.meta.env.DEV`일 때만 이 파일을 불러서 배포 빌드에서는 빠진다. `npm run build`가 끝나면 `scripts/check-dist.ts`가 `dist`에서 그 표시와 이름을 찾고, 있으면 실패한다. 개발 모드로 빌드한 결과에 돌리면 실패하는 것까지 확인했다.

```bash
NODE_ENV=development npx vite build --outDir /tmp/web-dev-build
DIST=/tmp/web-dev-build node scripts/check-dist.ts   # 실패해야 한다
```

## 디자인 토큰

`src/styles/tokens.css`에 docs/DESIGN.md의 값을 CSS 변수로 두었다. 화면은 변수만 쓴다. 글꼴은 앱의 파일(`ios/Chaenpics/Resources/Fonts`)을 그대로 불러서 레포에 두 벌 두지 않는다.
