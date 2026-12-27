# 웹 뷰어

맥에서 사진을 보는 웹페이지. 로컬에서 돌고, staging과 prod는 Cloudflare Pages에 올린다(docs/STAGING.md 9번, 아래 "prod에 올리기"). 배포한 웹은 Apple로 로그인해야 볼 수 있다(아래 "로그인"). 폴더 나무, 폴더 안의 사진, 검색, 사진 보기와 메모 복사, 끌어다 놓아 받은 편지함에 올리기(아이폰과 아이패드에서는 숨김), 고른 사진을 휴지통으로 보내기, ZIP 내보내기와 전체 빼내기가 된다. 계획은 이슈 #21에 있다.

Node 22.19 이상이 필요하다.

```bash
# 먼저 로컬 api를 띄운다 (api/README.md)
cd api && npm ci && npm run db:setup && npm run dev   # http://localhost:8787

# 다른 터미널에서
cd web
npm ci
npm run dev        # http://localhost:5173
# api를 다른 포트로 띄웠으면: LOCAL_API=http://localhost:8797 npm run dev
npm run lint
npm run typecheck
npm test
npm run build      # 빌드 뒤 가짜 로그인이 빠졌는지 확인한다
```

PR에서는 `.github/workflows/web.yml`이 위 네 개를 같은 순서로 돌린다(Node 22.19.0, UTC, 비밀 값 없음).

## api를 부르는 길

브라우저는 개발 서버의 `/api`로 부르고, 개발 서버가 `http://localhost:8787`로 넘긴다(`vite.config.ts`의 `server.proxy`). 같은 출처라서 api에 CORS를 더하지 않는다. `Host`를 바꾸지 않아 api의 `localhost` 검사를 그대로 통과한다. 이 검사는 인증이 아니다(api/README.md).

파일을 받을 서명된 주소는 로컬 api가 요청한 Host 아래의 `/cdn-cgi/local/r2/`로 준다. 그래서 개발 서버가 이 경로도 Host를 바꾸지 않고 로컬 api로 넘긴다. Host를 바꾸면 서명이 맞지 않는다.

### 배포한 웹에서

Pages에서는 개발 서버 대신 Pages Functions가 같은 일을 한다. `functions/api/[[path]].ts`가 `/api`와 그 아래 경로를 받아 `src/edge/apiProxy.ts`로 넘기고, 이 파일이 앞의 `/api`를 떼어 서비스 바인딩 `API`(`wrangler.jsonc`)로 Worker를 부른다.

| 무엇 | 하는 일 | 왜 |
| --- | --- | --- |
| 요청 | 메서드, 본문, 헤더(`Cookie`, `Origin`, `Authorization`)를 그대로 넘긴다. 출처(Host)도 그대로 둔다 | api가 쓰기 요청의 `Origin`을 `WEB_ORIGIN`과 견준다(api/src/auth/session.ts) |
| 응답 | 상태, 본문, 헤더를 고치지 않는다. `Set-Cookie`가 여러 줄이어도 그대로다 | 세션 쿠키 `__Host-session`은 `Path=/`, `Secure`, `Domain` 없음이라 웹 출처의 쿠키로 저장되고, 다음 `/api` 요청에 붙는다 |
| 302 | 따라가지 않고 브라우저에 돌려준다 | 따라가면 원본이 Pages를 거쳐 흐르고, 만료된 서명된 주소의 403이 api의 응답처럼 보인다 |
| 바인딩이 없음 | 502 `{"error":"api_unavailable"}` | Pages의 500 화면 대신 api와 같은 모양의 오류로 원인을 보이게 한다 |

`functions/` 안의 파일은 모두 주소가 되므로 로직과 테스트는 `src/edge/`에 둔다.

## prod에 올리기

prod Pages 프로젝트 `chaenpics-web-prod`는 `/api`를 Worker `chaenpics-api-prod`로 넘긴다. staging은 지금처럼 `web/`에서 올린다(docs/STAGING.md 9번의 명령이 그대로 된다).

| 환경 | 설정 파일 | `wrangler pages deploy`가 도는 폴더 | 올리는 명령 |
| --- | --- | --- | --- |
| staging | `wrangler.jsonc` | `web/` | `npm run deploy:staging` |
| prod | `wrangler.prod.jsonc` | `web/.pages-prod/`(`npm run pages:prod`가 만든다, 커밋하지 않음) | `npm run deploy:prod` |

```bash
cd web
npm ci --registry https://registry.npmjs.org
npm test

# 처음 한 번만. 이름이 겹친다고 하면 멈추고 wrangler.prod.jsonc의 name과 검사를 같이 바꾼다
../api/node_modules/.bin/wrangler pages project create chaenpics-web-prod --production-branch main

npm run deploy:prod    # .pages-prod를 지우고 → 빌드, 가짜 로그인 검사 → 설정 검사 → .pages-prod 만들기 → 그 폴더 설정을 다시 보고 올린다
```

`deploy:*`는 `scripts/pages-deploy.ts`로 `wrangler pages deploy --branch main`을 그 환경의 폴더에서 부른다. 다른 인자는 받지 않는다. 올리기 직전에 그 폴더의 `wrangler.jsonc`가 이 환경의 이름과 Worker인지 다시 보고, 틀리면 올리지 않는다. 검사만 보려면 빌드 뒤에 `node scripts/pages-deploy.ts prod --dry-run`이다.

처음 prod를 올린 뒤 Apple Services ID의 Domains에 `chaenpics-web-prod.pages.dev`, Return URLs에 `https://chaenpics-web-prod.pages.dev/login`을 더한다. staging 줄은 지우지 않는다([docs/APPLE.md](../docs/APPLE.md) 4번).

폴더를 따로 만드는 이유는 `wrangler pages deploy`가 다른 설정 파일을 받지 않아서다. 4.176.0에서 `--config`는 숨긴 옵션이고 넣으면 "Pages does not support custom paths"로 멈춘다. 설정 파일과 `functions/`는 명령을 친 폴더에서만 찾는다. 그래서 `.pages-prod`에 prod 설정, `dist`, `functions`, Functions가 부르는 `src`(테스트 제외), `package.json`을 모아 둔다.

> **`.pages-prod/package.json`을 지우지 않는다.** wrangler는 가장 가까운 `package.json`의 폴더 아래에 Functions를 묶는다. 이 파일이 없으면 `web/`이 그 폴더가 되어, 2026-12-26 `wrangler pages dev`가 이름은 `chaenpics-web-prod`인데 바인딩은 `web/wrangler.jsonc`의 `chaenpics-api-staging`으로 떴다. 파일을 둔 뒤에는 `chaenpics-api-prod`로 떴다.

> **wrangler를 손으로 칠 때 `--project-name`을 붙이지 않는다.** 바꾸는 것은 올릴 프로젝트 이름뿐이고 바인딩은 그 폴더의 설정을 따른다. `web/`에서 `--project-name chaenpics-web-prod`를 붙이면 prod 화면이 staging Worker에 붙는다. `deploy:*`가 인자를 받지 않는 이유다.

두 설정이 엇갈리지 않았는지는 원격에 닿지 않는 검사가 본다.

| 언제 | 무엇을 |
| --- | --- |
| `npm test`(PR마다 CI) | `scripts/pagesConfig.ts`. 이름은 `chaenpics-web-<환경>`, 바인딩은 `API` 하나가 `chaenpics-api-<환경>`을 가리킨다. name과 services 말고는 두 파일이 같다 |
| `npm run pages:prod` | 맨 먼저 지난번 `.pages-prod`를 지운다. 위 검사를 다시 하고, 만든 `.pages-prod/wrangler.jsonc`를 읽어 prod인지 한 번 더 본다. 하나라도 틀리면 폴더가 없거나 덜 만든 채라 올라가지 않는다 |
| `npm run deploy:*` | 올리기 직전에 그 폴더의 `wrangler.jsonc`, `dist`, prod면 `.pages-prod/package.json`을 본다 |

올린 뒤에는 `curl -s -w ' %{http_code}\n' https://<prod 웹 주소>/api/folders`가 `{"error":"unauthorized"} 401`이어야 한다. 이 답은 staging Worker도 똑같이 주므로, 붙은 Worker는 대시보드 → Workers & Pages → `chaenpics-web-prod`의 설정에서 바인딩 `API`가 `chaenpics-api-prod`인지로 본다(메뉴 이름은 열어 보지 못했다).

환경마다 다른 값은 설정 파일의 두 이름뿐이다. 빌드 결과(`dist`)는 같다. Apple Services ID는 두 환경이 하나를 쓰고(`src/auth/appleId.ts`) 돌아올 주소는 지금 페이지의 출처를 쓴다. 보안 헤더(`public/_headers`)도 같다. R2 서명된 주소는 `https://<계정 id>.r2.cloudflarestorage.com/<버킷>/...` 꼴이라(`api/src/storage.ts`) `connect-src`의 `*.r2.cloudflarestorage.com`이 prod 버킷도 덮는다.

로컬에서 Functions까지 확인하려면 로컬 api를 띄운 채로 `npm run build && npm run pages:dev`를 하고 `http://localhost:8788`을 연다. 서비스 바인딩이 같은 맥의 `wrangler dev`(이름 `chaenpics-api`)에 붙는다. 이때 썸네일과 원본은 열리지 않는다. 로컬 api가 주는 `/cdn-cgi/local/r2/` 주소를 Functions가 넘기지 않아서다. 화면은 `npm run dev`로 보고, 이 명령은 프록시만 확인할 때 쓴다.

## 나눠 받기와 시점 맞추기

`src/api/client.ts`가 api/README.md "나눠 받기"의 규칙을 따른다.

| 상황 | 하는 일 |
| --- | --- |
| `next_cursor`가 있음 | 서버가 준 값을 그대로 `?cursor=`에 넣어 다음 장을 받는다 |
| 409 `list_changed` | 받은 목록을 모두 버리고 첫 목록부터 다시 받는다 |
| 목록끼리 `revision`이 다름 | 위와 같다 |
| 3번 연달아 위 두 경우 | `SnapshotUnstableError`. 받은 것은 쓰지 않고 "다시 시도"를 보여준다 |
| 그 밖의 오류 | 다시 받아도 같으므로 바로 `ApiError`를 던진다 |

여러 목록은 README가 정한 순서(가리키는 목록 먼저, `/folders` 마지막)대로 `readSnapshot`에 넘긴다. 화면은 `/photo-tags`, `/memos`, `/links`, `/people/hidden`, `/tags`, `/photos`, `/folders`를 모두 받은 뒤에 그린다. 하나라도 받지 못하면 그리지 않는다. 일부만 받은 채로 찾으면 빠진 사진을 없는 사진으로 보여주게 된다.

## 썸네일과 서명된 주소

`src/files/fileLoader.ts`가 api/README.md "파일 내려받기"를 따른다.

| 하는 일 | 왜 |
| --- | --- |
| 서버 주소(`/api/photos/:id/thumb_sm`)를 fetch로 부르고 받은 바이트를 `blob:` 주소로 바꿔 `<img>`에 넣는다 | 서명된 주소가 화면, 로그, 저장소, 주소창에 남지 않는다. `<img src>`에 서버 주소를 넣으면 로그인 헤더(#18)를 붙일 수 없다 |
| 403(`application/xml`)이면 서버 주소부터 한 번 더 부른다 | 만료된 서명된 주소는 다시 써도 403이다 |
| 404는 `application/json`이면 지워진 사진, 아니면 파일 없음으로 나눠 적는다 | 서버가 답했는지 R2가 답했는지가 다르다 |
| 사진 id와 종류로 최근 400개를 기억하고, 한꺼번에 6개까지 받는다 | 서명된 주소는 부를 때마다 달라 브라우저 캐시가 다시 찾지 못한다 |
| 400개를 넘으면 오래된 `blob:` 주소를 풀고, 이미 그려진 칸은 그대로 둔다 | 풀어도 `<img>`가 받은 그림은 남는다. 2026-12-21 Chrome에서 목데이터를 490장으로 늘린 폴더를 끝까지 내렸다 올렸을 때, 화면의 24칸이 모두 푼 주소를 가진 채 그대로 보였다 |

> 로그인(#18)을 붙일 때: 다른 출처로 넘어갈 때 브라우저가 빼는 헤더는 `Authorization` 하나뿐이다(Fetch 표준). 로그인 토큰을 다른 이름의 헤더에 넣으면 서명된 주소와 함께 R2로 간다. `Authorization`만 쓰거나, 넘기기를 fetch에 맡기지 말고 직접 따라가야 한다. 브라우저의 `redirect: "manual"`은 `Location`을 읽을 수 없어서, 직접 따라가려면 서버가 서명된 주소를 응답 본문으로 줘야 한다.

> 실제 R2는 다른 출처라 fetch로 읽으려면 R2 버킷에 CORS가 필요하다. 로컬에서는 같은 출처라 확인하지 못했다. 규칙은 `api/staging/r2-cors.json`에 있고 거는 방법과 확인은 [docs/STAGING.md 9-1](../docs/STAGING.md)에 있다. prod 버킷의 규칙은 이 파일에서 출처만 바꿔 `api`의 `npm run prod:config`가 만든다([api/README.md](../api/README.md)).

## 올리기

창 어디에 파일을 놓거나 왼쪽 아래 "사진 올리기"로 고르면 받은 편지함에 올린다. `src/upload/`가 api/README.md "업로드"의 순서를 따른다.

> **아이폰과 아이패드에서는 올리기를 숨긴다**(`src/upload/device.ts`, 소유자 결정 2026-12-26). iOS 사파리가 HEIC 원본을 JPEG로 바꿔 넘길 수 있어, 원본이 아닌 사진이 저장되고 앱에서 올린 같은 사진과 두 장이 된다. 폰에서는 앱으로 올린다. 폭이 아니라 기기로 가려서 컴퓨터의 좁은 창에서는 보인다. 아이패드 사파리는 맥으로 자기를 알리므로 `maxTouchPoints`까지 본다.

```
앞 32바이트로 형식 판별 → (2장 이상이면 장 수 확인) → 브라우저가 열어 보고 썸네일 두 장
  → SHA-256·md5 → POST /uploads → 서명된 주소로 PUT(작은 썸네일, 큰 썸네일, 원본) → POST /photos
```

### 받는 형식 (Q15)

브라우저가 열 수 있는 것만 받는다. 확장자와 브라우저가 붙인 형식은 믿지 않고 파일의 첫 바이트로 정한 뒤, 실제로 열어 봐서 열리지 않으면 올리지 않는다.

| 형식 | 결과 | 이유 |
| --- | --- | --- |
| JPEG, PNG, WebP, GIF, AVIF | 받는다 | 열리면 |
| MP4, MOV | 받는다 | 첫 화면이 열리면. 크롬의 일부 HEVC처럼 소리만 열리면 거절 |
| HEIC, HEIF | 거절, "폰에서 올려 주세요" | 사파리는 열지만 크롬은 못 연다. 브라우저마다 결과가 갈리지 않게 늘 거절한다 |
| RAW(DNG, CR2, CR3, NEF, ARW, RAF, ORF, RW2 등), TIFF | 거절, "폰에서 올려 주세요" | 썸네일을 만들 수 없다 |
| WebM | 거절 | 브라우저는 열지만 앱(AVPlayer)이 재생하지 못하고 api가 형식을 그대로 내주지 않는다 |

내용과 다른 확장자는 고쳐서 보낸다(`사진.png`가 JPEG이면 `사진.jpg`). api가 이름의 확장자로 R2 키를 정하기 때문이다.

### 앱과 같게 맞춘 것

| 무엇 | 값 | 어디와 같나 |
| --- | --- | --- |
| 썸네일 | 긴 변 512px, 1600px, 더 작으면 키우지 않음, JPEG 품질 0.85 | docs/PLAN.md "업로드 흐름", `ThumbnailSize.maxEdge`, `ImageCopy.jpegQuality` |
| 가로세로 | EXIF 방향을 적용한 뒤의 크기 | PhotoKit의 `pixelWidth`, `pixelHeight` |
| 확인 값 | SHA-256(키, 중복)과 md5(R2의 원본 확인)를 올리는 바로 그 파일에서 | api/README.md "폰의 원본을 지우기 전에 지킬 것" |

투명한 PNG는 썸네일에서 흰색으로 채운다. 원본은 그대로 올린다.

### 큰 영상의 해시

`crypto.subtle.digest`는 파일 전체를 한 버퍼로 받아야 해서 몇 GB짜리 영상에서 쓸 수 없고, md5는 아예 없다. 그래서 `hash-wasm`(MIT, 의존성 없음)으로 8MB씩 읽으며 두 해시를 같이 만든다. 메모리에는 한 조각만 있다. 원본 PUT은 `File`을 본문으로 넘겨 브라우저가 디스크에서 흘려 보낸다.

### 찍은 시각

| 파일 | `taken_at_original` | `tz_offset` |
| --- | --- | --- |
| JPEG, EXIF에 `DateTimeOriginal`과 `OffsetTimeOriginal` | EXIF | EXIF |
| JPEG, `DateTimeOriginal`만 | EXIF를 이 맥의 시간대로 읽음 | 이 맥의 그날 시차 |
| 그 밖(PNG, WebP, GIF, AVIF, 영상) | 파일의 수정 시각 | 이 맥의 그때 시차 |

위치, `exif_json`, 장소 이름은 보내지 않는다(`null`). 틀린 날짜는 앱에서 `taken_at_override`로 고친다. `source`는 api가 받는 두 값 중 `photo_library`, `source_asset_id`는 `null`이다. 폰의 사진 앱에서 지울 대상이 없다는 뜻이다.

### 여러 장

- 두 장 이상이면 "받은 편지함에 N장을 올릴까요?"를 확인받은 뒤 올린다(AGENTS.md 0-6). 거절한 파일은 이유와 함께 같은 자리에 보인다.
- 한 장씩 차례로 올린다. 실패한 장은 이유를 남기고 다음 장으로 간다. 앞에서 올린 것은 되돌리지 않는다.
- 이미 기록된 사진은 "이미 있어요", 휴지통에 있으면 30일 뒤 지워진다고 알린다.
- 올리는 중에 탭을 닫으려 하면 브라우저가 묻는다. 끝나면 "목록 새로 읽기"로 그리드를 다시 받는다. 보던 화면을 저절로 바꾸지 않으려고 자동으로 다시 받지 않는다.

> 서명된 주소는 `uploader.ts` 안에서만 쓰고 화면, 오류 문구, 로그, 저장소, 주소창에 남기지 않는다. 실패 이유에는 상태 코드만 담는다.

> R2 직접 업로드의 CORS: 로컬에서는 서명된 주소가 개발 서버 아래의 `/cdn-cgi/local/r2/`라 같은 출처여서 CORS를 거치지 않는다. 실제 R2는 다른 출처라 버킷에 `PUT`과 `if-none-match`, `x-amz-checksum-sha256`, `content-type` 헤더를 허용하는 CORS가 필요하다. 규칙 파일과 거는 방법은 [docs/STAGING.md 9-1](../docs/STAGING.md)에 있다.

## 휴지통으로 보내기

웹에서 지우기는 휴지통으로 보내기만 한다(소유자 결정 2026-12-26). 휴지통 화면, 복구, 지금 비우기는 앱에만 있다. `src/trash/`가 맡는다.

```
폴더 화면이나 검색 결과에서 "선택" → 칸을 눌러 고르기 → 아래 막대의 "휴지통으로 보내기"
  → 장 수 확인 창(한 장이어도) → POST /photos/trash → 그리드에서 빼고 "사진 3장을 휴지통으로 보냈어요 · 되돌리기"
  → (10초 안에) 되돌리기 → 장 수 확인 → POST /changes/:id/undo → 그리드에 다시 넣기
```

| 무엇 | 하는 일 | 왜 |
| --- | --- | --- |
| RAW와 JPEG 묶음 | 화면에 보이는 칸의 사진만 보낸다. 짝이 둘 다 보이면 한 장을 누를 때 함께 골라지고 함께 풀린다. 메모 검색이나 태그로 거른 폴더처럼 화면에 없는 짝은 보내지 않는다 | 앱도 보이는 칸 기준이다(`PhotoSelection`). 앱의 그리드는 묶음을 한 칸으로 보여 두 장이 함께 가고, 웹 그리드는 짝을 두 칸으로 보여서 보이는 두 칸을 함께 칠한다. 묶음에서 하나만 지우기는 앱에만 있다 |
| 라이브 포토 | 따로 하는 일이 없다 | 사진과 영상이 한 줄이라 그 줄이 휴지통에 가면 영상도 같이 간다 |
| 장 수 | `confirmed_count`로 창에 보인 장 수를 보낸다 | 서버의 장 수와 다르면 아무것도 바꾸지 않는다(AGENTS.md 0-6) |
| `change_id` | 창을 열 때 한 번 만들고 다시 시도해도 같은 값을 보낸다 | 답을 못 받았을 때 두 번 바뀌지 않는다(api/README.md "응답을 못 받았을 때") |
| 되돌리기 | `/photos/restore`가 아니라 그 변경의 `POST /changes/:id/undo` | 그사이 다른 기기가 꺼냈거나 다시 버렸거나 완전히 지운 사진이 있으면 하나도 되돌리지 않는다(`changed_later`). 앱과 같은 길이다 |
| 알림 | 10초 뒤 닫힌다. 마우스를 올리거나 초점이 있거나 되돌리기 창이 떠 있으면 멈춘다 | 방금 한 일을 되돌리는 것이라 짧게 둔다. 그 뒤는 앱의 휴지통에서 복구한다 |
| 화면 | 목록을 다시 받지 않고 사진 목록만 바꿔 끼워 보던 화면을 다시 그린다 | 다시 받으면 폴더 홈으로 돌아간다 |

실패하면 창이 열린 채로 이유를 보이고 고른 사진도 그대로다. "목록 새로 읽기"를 누르면 창을 닫고 고른 것을 푼 뒤 처음부터 다시 받는다.

| 답 | 화면 |
| --- | --- |
| 답을 못 받음, 5xx, `write_conflict` | "휴지통에 갔는지 확인하지 못했어요"와 "다시 시도"(같은 요청), "목록 새로 읽기" |
| 404 `photo_not_found`, 409 `photo_purging`, `confirmation_required` | 아무것도 보내지 않았다고 알리고 "목록 새로 읽기"만 둔다. 같은 요청을 다시 보내도 같다 |
| 그 밖의 4xx(400 등) | 상태와 코드를 적어 이유만 보인다. 다시 보내도 같아 "다시 시도"를 주지 않는다 |
| 401 | 다른 요청처럼 로그인 화면으로 간다(`main.ts`) |

> 웹은 R2를 지우지 않는다. `POST /photos/trash`와 되돌리기는 `deleted_at`만 바꾼다. 원본을 지우는 길은 서버의 휴지통 비우기(`api/src/jobs/purgeTrash.ts`) 하나뿐이다(AGENTS.md 0-2). 쓰기 요청은 다른 요청과 같은 `/api` 길로 가서, 배포한 웹에서는 세션 쿠키와 `Origin` 검사를 그대로 탄다.

## 내보내기와 전체 빼내기

`src/export/`가 원본을 ZIP으로 묶는다. 앱의 내보내기 중 "원본, ZIP, 폴더 구조 유지"만 옮겼다. JPG로 줄이기, 각각 저장, 날짜 쓰기, 위치 빼기는 앱에만 있다.

| 누르는 곳 | 담는 것 |
| --- | --- |
| 폴더 화면의 "ZIP으로 내보내기" | 그 폴더와 하위 폴더의 원본. 칩으로 거르는 중이면 보이는 사진만 |
| 검색 결과의 "ZIP으로 내보내기" | 결과의 원본 |
| 사이드바 아래 "전체 빼내기" | 모든 원본, 사진마다 정보 JSON, 맨 위 `chaenpics.json`. 휴지통 사진은 넣지 않는다 |

내보내기는 그리드에서 고른 사진을 쓰지 않고 "지금 화면에 보이는 사진"을 담는다. 웹의 고르기는 휴지통 보내기에만 쓴다.

라이브 포토는 어느 내보내기든 영상도 사진 옆에 같은 이름의 `.mov`로 넣는다(`20261002_1437.heic`, `20261002_1437.mov`). 앱의 원본 ZIP과 같은 규칙이다(docs/PLAN.md "내보내기"). 이름이 겹쳐 사진에 `_2`가 붙으면 영상에도 `_2`가 붙고, 다른 사진의 이름(예: 같은 분에 찍은 동영상 `.mov`)과도 겹치지 않게 세 이름(사진, 정보 JSON, 영상)이 함께 비어 있는 번호를 고른다. 라이브를 끈 사진은 목록에서 보통 사진으로 오므로 사진만 넣는다.

### 순서

```
목록을 같은 시점으로 다시 받기 → 사진마다: 머리말 쓰기 → 원본을 조각으로 받으며 SHA-256·크기·CRC 재기 → ZIP에 흘려 쓰기
  → 다시 받은 목록의 SHA-256·크기와 같으면 머리말의 CRC를 고쳐 쓰기, 다르면 머리말부터 잘라 내기
  → 라이브 포토면 영상을 먼저 메모리에 받아 영상 키의 SHA-256과 견주고, 사진을 넣은 뒤 `.mov`로 넣기
→ 담은 장 수 + 뺀 장 수 = 대상 장 수, 담은 영상 + 뺀 영상 = 라이브 포토 수인지 확인 → (전체 빼내기면) chaenpics.json → 목차
```

- 원본은 그 사진 id로 받은 바이트를 그 사진의 SHA-256과 견줘서만 넣는다. 한 번에 한 장씩 받으므로 다른 사진의 바이트가 섞일 자리가 없다. 다른 사진의 원본이 와도 해시가 달라 빠진다(`exporter.test.ts`).
- 기록보다 큰 원본은 더 받지 않고 그 자리에서 뺀다. 머리말에 적은 크기를 넘겨 쓰지 않기 위해서다.
- 시트를 열 때 화면이 본 사진 목록을 함께 넘겨 다시 읽은 목록과 견준다. 그사이 휴지통으로 갔거나 지워진 사진은 `gone`, 폴더 밖으로 옮겨진 사진은 `moved`로 결과와 `chaenpics.json`에 남는다. 그사이 새로 들어온 사진은 담고 `added`로 센다.
- 받는 사이에 지워진 사진(404 JSON), 파일이 없는 사진(404 XML)은 이유와 함께 빠진다. 서명된 주소가 만료되면(403 XML) 서버 주소부터 한 번 더 받는다. 네트워크 오류, 받다 끊김, 5xx는 잘라 낸 뒤 1초, 3초 쉬고 두 번까지 다시 받는다. 해시나 크기가 다른 것은 다시 받지 않는다.
- 라이브 영상은 영상 키(`live/{sha256}.mov`)의 SHA-256과 견준다. 서버가 영상의 크기는 적어 두지 않아 크기는 견주지 못하고, 시트의 원본 용량과 진행 막대에도 영상은 들지 않는다. 진행 글은 사진과 영상을 따로 센다(`12/100장 · 라이브 영상 3/20개`).
- 영상은 몇 MB라 메모리에 다 받은 뒤 넣는다. 크기를 알아야 사파리 묶음을 나눌 때 사진과 같은 묶음에 둘 수 있다. 다시 받기와 이유는 원본과 같다. 받지 못한 영상은 사진은 담고 영상만 결과와 `chaenpics.json`의 `excluded_live_videos`에 이유와 함께 남는다. 사진을 넣지 못하면 영상도 넣지 않고 `photo_excluded`로 센다. 영상이 하나라도 빠지면 시트는 "모두 담았어요"라고 쓰지 않는다.
- 시드는 파일을 만든 뒤 그 바이트의 해시와 크기를 DB에 넣으므로(api/README.md "시드") 시드 사진과 라이브 포토 두 장(`photo-03`, `photo-35`)의 영상도 그대로 담긴다. 예전 시드로 만든 `.wrangler/`는 해시가 지어낸 값이라 모두 빠지니 지우고 `db:setup`을 다시 실행한다.

> 서명된 주소는 `originals.ts`의 fetch 넘기기 안에만 있다. 응답의 `url`을 읽지 않고, 오류와 화면에는 상태 코드와 이유만 남는다.

### 2만 장을 메모리에 담지 않는 방법

| 브라우저 | 적는 곳 | 메모리에 있는 것 |
| --- | --- | --- |
| 크롬, 엣지 | 저장 창(`showSaveFilePicker`)에서 고른 파일 하나에 바로 쓴다. 자르기와 고쳐 쓰기도 디스크에서 한다 | 받는 조각 하나 |
| 사파리, 파이어폭스 | 1GB씩 묶음(각각 온전한 ZIP)으로 나누고, 묶음마다 "받기"를 눌러 내려받는다 | 받는 중인 묶음 하나와 만드는 묶음 하나 |

사파리에는 파일이나 폴더에 쓰는 API가 없어서, 한 파일로 만들려면 전부를 메모리에 모아야 한다. 그래서 크기로 나눈다. 묶음 이름은 겹치지 않게 전체에서 한 번에 정해서, 모든 묶음을 한 폴더에 풀면 폴더 구조가 하나로 합쳐진다. `chaenpics.json`은 마지막 묶음에 있고 사진마다 든 묶음 번호를 적는다. 1GB보다 큰 영상 한 개는 그 영상만 든 묶음이 되어 그만큼 메모리에 든다. 그런 파일이 있으면 시트가 크롬을 권한다. 2만 장(약 100GB)이면 100번쯤 눌러야 해서 전체 빼내기는 크롬을 권한다.

고르지 않은 방법:

| 방법 | 고르지 않은 이유 |
| --- | --- |
| 폴더에 바로 풀어 쓰기(`showDirectoryPicker`) | 사파리에 없다. 크롬만 되는 길을 하나 더 두게 된다 |
| 서비스 워커로 스트리밍 내려받기 | 이미 내려보낸 바이트를 되돌릴 수 없어서, 받은 원본이 서버 기록과 다를 때 그 파일만 뺄 수 없다 |
| 압축 라이브러리 | 사진과 영상은 이미 압축돼 있어 묶기만 하면 된다. CRC는 이미 쓰는 `hash-wasm`에 있어 의존성을 더하지 않았다 |

### ZIP

기본 파일 이름은 `chaenpics 2026-12-22 1530.zip`처럼 이 맥의 시각을 분까지 넣는다. 같은 날 다시 빼낼 때 아까 만든 백업을 골라 덮어쓰지 않게 하려는 것이다. 크롬의 저장 창은 고른 파일을 그 자리에서 만들거나 비우는 것으로 알려져 있어서(실제 창은 눌러 보지 못했다), 쓰다 멈추면 고른 파일이 비어 있을 수 있다고 알린다.

앱의 `ZipWriter.swift`와 같다. 압축하지 않고, 이름이 UTF-8이라는 표시를 남기고, 4GB를 넘는 파일과 위치는 ZIP64로 적는다. 파일 이름은 찍은 곳의 시각(`20261002_1437.jpg`), 같은 폴더에서 겹치면 `_2`, 경로는 맨 위 폴더부터다(`ExportNames.swift`와 같은 규칙).

내용 뒤에 CRC를 붙이는 방식(data descriptor)을 쓰지 않고 머리말을 고쳐 쓴다. 맞지 않는 원본을 통째로 빼려면 어차피 되돌아가 잘라야 하고, 그러면 머리말을 고쳐 쓰는 편이 압축 프로그램마다 덜 갈린다.

### 사진 정보 JSON

원본 옆의 `<파일 이름>.json`에 서버의 키 이름 그대로 날짜(`taken_at_original`, `taken_at_override`, `tz_offset`, 사람이 읽는 `taken_at_local`), 위치, 필름 종류와 롤 번호, 태그, 사진 메모, 링크, 폴더 경로, 함께 담은 라이브 영상(`live_video`: 경로, SHA-256, 크기. 없거나 넣지 못했으면 `null`)을 적는다. 원본 파일은 고치지 않는다(AGENTS.md 0-4). `chaenpics.json`에는 장 수(시트를 열 때 본 `seen`, 그 뒤 들어온 `added`, 다시 읽은 서버 목록의 `server`, `included`, `excluded`. `seen + added = included + excluded`), 라이브 영상 수(`live_videos`의 `total = included + excluded`), 담은 사진의 경로와 SHA-256과 영상(`live_video`), 뺀 사진과 이유, 넣지 못한 영상과 이유(`excluded_live_videos`), 폴더 나무, 하루 메모, 쓰이지 않는 것까지 태그 전체(그룹, 임시 여부), 인물 탭에서 숨긴 목록이 있다.

### 확인한 것

| 무엇 | 결과 |
| --- | --- |
| 크롬 경로, 2.5GB 가짜 원본 한 장(`exporter.memory.test.ts`, Node) | 늘어난 메모리 6MB |
| 사파리 경로, 40·40·40·150·30MB, 한도 100MB | 묶음 4개, 가장 많이 쥔 양 190MB |
| 4GB보다 큰 파일이 든 ZIP(2026-12-22, 맥에서 한 번) | `unzip -t`, 파이썬 `zipfile`, `ditto -x -k`가 한글 이름과 크기를 그대로 풀었다 |
| 크롬에서 로컬 api로 받은 편지함 내보내기와 전체 빼내기(2026-12-22) | 웹으로 올린 3장은 담기고 SHA-256이 서버와 같았다. 시드 사진은 모두 빠졌다 |
| 헤드리스 크롬에서 로컬 api로 전체 빼내기(2026-12-26, 새로 만든 시드) | 60장과 라이브 영상 2개, 정보 JSON 60개, 목록 하나. 원본은 서버의 SHA-256과 크기, 영상은 영상 키의 SHA-256과 같고 `/photos/:id/live_video`로 따로 받은 바이트와도 같았다. 영상은 사진과 같은 폴더, 같은 이름의 `.mov`였다. `photo-03`의 영상 요청만 500으로 막으면 사진은 담기고 시트와 `chaenpics.json`에 그 영상이 "받지 못함"으로 남았다 |

크롬의 저장 창은 자동화로 누를 수 없어서, 확인할 때는 같은 `FileSystemFileHandle`을 주는 브라우저 저장소(OPFS) 파일로 바꿔 끼웠다. 사파리에서는 열어 보지 못했다.

## 검색

`src/search/search.ts`는 앱의 `ios/Chaenpics/Search/SearchLibrary.swift`의 이름 맞추기를 그대로 옮겼다. 규칙은 docs/PLAN.md "검색"이고, 테스트의 기대값은 앱의 `SearchTests.swift`와 같은 목데이터(`library.json`)에서 같다.

옮긴 것은 낱말을 이름으로 나누기, 띄어 쓴 이름의 통째와 나눠 읽기, 이름이 맞는 기준, 칩 끄기, 폴더 안에서 찾기, 이름이 아닌 말을 사진 메모에서 찾기다. 메모 카드 목록(하루 메모 포함), 비슷한 이름 권하기, 조건을 하나 뺀 결과 권하기는 옮기지 않았다.

## 폴더 안

`src/folders/folderDetail.ts`가 앱의 `FolderDetail`과 같은 규칙을 쓴다. 평소에는 그 폴더에 바로 든 사진만, 태그나 즐겨찾기 칩을 하나라도 고르면 하위 폴더까지 찾는다. 날짜 머리글은 찍은 곳의 시차로 정한 날짜다. 비슷한 사진 묶음은 아직 겹치지 않고 한 장씩 보인다.

## 주소와 뒤로가기

화면을 옮길 때마다 주소가 바뀌고 히스토리에 쌓인다. 브라우저의 뒤로가기, 앞으로가기가 바로 앞뒤 화면으로 가고, 새로고침하거나 주소를 다시 열어도 같은 화면이다. 라우터 라이브러리 없이 History API로 만들었다(`src/ui/route.ts`, `src/ui/history.ts`). 화면이 넷뿐이고 화면 위의 창까지 히스토리에 잇는 규칙은 어차피 직접 써야 해서, 라이브러리를 더하면 의존성만 늘고 이 규칙은 그대로 남는다.

| 주소 | 화면 | 히스토리 |
| --- | --- | --- |
| `/` | 모든 폴더 | 쌓는다 |
| `/folders/:id` | 폴더 안(하위 폴더도 같다) | 쌓는다 |
| `/search` | 검색 | 쌓는다 |
| `/photos/:id` | 사진 크게 보기. 연 목록 위에 뜬다 | 쌓는다. 앞뒤 사진으로 넘기면 주소만 바꾼다 |

| 같은 화면에서 바뀌는 것 | 히스토리 | 왜 |
| --- | --- | --- |
| 거르기 칩, 검색어, 검색 칩 | 쌓지 않고 state에 적는다 | 칩을 여러 번 눌러도 뒤로가기 한 번에 앞 화면이다. 돌아오면 고른 칩과 검색어가 그대로다 |
| 크게 보기에서 넘기기 | 주소만 바꾼다(replace) | 20장을 넘겨도 뒤로가기 한 번이면 목록이다 |
| 화면 위에 뜬 창(확인 창, 내보내기, 로그아웃 확인, 좁은 창의 폴더 서랍)과 고르는 중 | 같은 주소로 한 칸 쌓는다 | 뒤로가기가 창만 닫고, 고르는 중이면 고르기만 푼다 |

- **주소에는 폴더와 사진의 id만 둔다.** 폴더 이름, 검색어, 거르기는 히스토리 state에만 있다. 서명된 주소와 로그인 값은 어디에도 넣지 않는다.
- **닫기 버튼과 Esc는 뒤로가기와 같다.** 사진, 검색 취소 모두. 주소로 바로 들어와 앞 화면이 없으면 사이트 밖이 아니라 사진이면 그 사진의 폴더, 검색이면 모든 폴더로 간다.
- **돌아오면 보던 자리다.** 사진은 목록 위에 뜨는 창이라 닫아도 목록을 다시 그리지 않는다. 다른 화면에서 돌아오면 떠날 때의 스크롤로 간다. 스크롤은 멈춘 뒤 state에 적어서 새로고침이나 목록 다시 받기 뒤에도 같다.
- **없는 곳.** 없는 사진의 주소면 모든 폴더(뒤로 온 것이면 그 목록)에 "이 사진이 없어요" 알림을 띄운다. 없는 폴더면 이유와 경로 줄의 "folders"를 보인다.
- **로그인.** 로그인 화면은 주소를 바꾸지 않고 그 자리에 뜬다. 로그인하면 페이지를 다시 불러 같은 주소, 같은 state로 돌아온다. 돌아갈 곳을 따로 적어 두지 않으니 밖의 주소로 보낼 길도 없다.

> **뒤로가기만으로 저장이 다시 일어나지 않는다.** 뒤로가기는 창을 닫기만 하고, 앞으로가기로 이미 닫힌 창의 칸에 오면 창을 다시 열지 않고 그 칸을 지나친다. 보내는 중이라 닫을 수 없는 창(휴지통 확인, 만드는 중의 내보내기)은 Esc처럼 막혀 열린 채로 남고, 히스토리도 그 창의 칸으로 되돌린다.

> **히스토리 쓰기는 사파리의 한도 안에서 한다.** 사파리는 `pushState`와 `replaceState`를 합쳐 30초에 100번 넘게 부르면 오류를 낸다. 넘기기, 검색어, 스크롤처럼 같은 화면의 바뀜은 첫 번째만 바로, 그 뒤는 350ms마다 모아 적고, 30초에 80번을 넘으면 창이 빌 때까지 미뤄 화면을 옮기는 push의 몫을 남긴다. 적기 전에 떠나도 메모리의 마지막 곳으로 그리고, 그 칸에 돌아오면 고쳐 적는다.

> **브라우저가 칸 넣기를 거절해도 칸 번호는 앞서 가지 않는다.** 앱은 `pushState`가 성공한 뒤에만 자기가 믿는 자리를 옮긴다. 화면 칸이 거절되면 지금 칸을 새 화면으로 바꿔 적고(그때 뒤로가기는 앞의 앞 화면으로 간다), 창 칸이 거절되면 칸 없이 연다. 칸 없이 연 창은 뒤로가기나 앞으로가기에 닫힌다. 이렇게 해야 닫기와 Esc가 한 칸 더 뒤로, 사이트 밖까지 가지 않는다.

Pages는 `dist`에 `404.html`이 없으면 모르는 경로에 `index.html`을 준다(SPA). 그래서 `/folders/:id`를 새로고침해도 앱이 뜬다. `/api`는 Functions가 먼저 받아 이 대체에 걸리지 않는다. `_headers`는 `/*`에 붙어 새 주소에도 같은 CSP가 간다. 개발 서버(vite)도 같은 대체를 한다.

## 로그인

배포한 웹은 서버가 준 세션 쿠키(`__Host-session`, HttpOnly)로 들어간다. JS는 쿠키를 읽을 수 없어서 로그인했는지는 목록을 받아 봐야 안다. 401이면 로그인 화면(시안 `docs/mockups/WebLogin.dc.html`)을 띄운다. 파일은 `src/auth/`에 있다.

```
로그인 화면 → Apple JS를 불러 공식 버튼을 그림 → 새 nonce, state로 init
  → 버튼 → Apple 창(popup) → 성공 이벤트 → state 확인 → POST /api/auth/apple {identity_token, 원래 nonce}
  → 서버가 Set-Cookie → 페이지를 다시 불러 처음부터
```

| 무엇 | 어떻게 | 왜 |
| --- | --- | --- |
| Apple JS | 로그인 화면에서만 `appleid.cdn-apple.com`의 한국어판을 넣는다 | 버튼 글자가 시안의 "Apple로 로그인"이 된다. 로그인한 뒤의 화면에는 남의 스크립트가 없다 |
| 창(popup) | 돌아올 주소는 `지금 출처 + /login`. Apple이 그 주소로 넘어오지 않는다 | 정적 Pages에 POST를 받는 길을 만들지 않아도 된다. `<해시>.` 주소에서는 Apple이 거절한다 |
| nonce | 시도마다 32바이트 난수. Apple에는 SHA-256 16진수 소문자, 서버에는 원래 값 | 토큰만 빼 간 사람은 원래 값을 몰라 서버를 넘지 못한다(docs/APPLE.md "조각 1의 규칙") |
| state | 시도마다 난수. 돌아온 것과 다르면 서버에 보내지 않는다 | 다른 시도의 응답을 이 nonce로 보내지 않게 한다 |
| scope | 넣지 않는다 | 이름과 메일을 받지 않는다 |
| 쓰는 중의 401 | "로그인이 풀렸어요"를 남기고 묻지 않고 페이지를 다시 불러 로그인 화면으로 | 세션이 없어 남은 올리기와 내보내기는 어차피 401로 실패한다. 올리지 못한 사진은 맥에 있고, 다시 올리면 올라간 것은 "이미 있어요"로 건너뛴다 |
| 로그아웃 | 사이드바 아래 "로그아웃". `POST /api/auth/logout`으로 서버가 이 브라우저의 쿠키만 비운다. 올리거나 내보내는 중이면 쿠키를 지우기 전에 앱 안의 작은 창으로 묻고, "계속하기"를 고르면 아무것도 바뀌지 않는다 | HttpOnly 쿠키는 JS가 지울 수 없다. 앱과 다른 브라우저는 그대로다 |
| Apple 창이 열린 동안 | 버튼을 흐리게 하고 누를 수 없다. 창이 끝나면(닫음 포함) 풀린다 | 열린 채 다시 누르면 Apple이 새 창을 어느 nonce와 state로 여는지 확인하지 못했다. 창 하나에 준비한 값 하나만 쓴다 |

안내 문구는 앱의 `LoginModel.Notice`와 같다. 시안의 두 경우(서버에 닿지 못함, 들어올 수 없는 계정)에 앱처럼 실패와 풀린 세션을 더했다. Apple 스크립트를 받지 못하면 누를 버튼이 없어 새로고침을 권한다. 창을 닫으면 알리지 않는다.

> **앱이 정해 떠날 때는 브라우저의 "떠날까요?" 창을 띄우지 않는다.** 그 창에서 머무르기를 골라도 앱은 알 수 없어서, 쿠키는 지웠는데 화면은 그대로인 상태가 남는다. 묻는 것은 앱 안에서 먼저 하고, 떠나기로 정한 뒤에는 막지 않는다(`src/ui/leaving.ts`). 사용자가 직접 탭을 닫거나 새로고침할 때는 올리기와 내보내기가 도는 동안 브라우저가 묻는다.

> 실제 Apple 로그인은 Services ID가 있어야 해서 이 PR에서 해 보지 못했다. 확인한 것은 401을 주는 가짜 api 앞에서 띄운 배포 빌드다. 공식 버튼이 그려지고, 실패와 state가 다른 응답과 풀린 세션의 안내가 시안의 칸에 뜨고, 안내가 떠도 버튼이 움직이지 않았다. 실제 확인 순서는 docs/APPLE.md "웹 로그인 켜기"다.

## 보안 헤더

`public/_headers`가 배포한 웹(Pages)에 CSP를 붙인다. 개발 서버에는 붙지 않는다. 허용한 것은 지금 쓰는 출처뿐이다.

| 무엇 | 허용 | 왜 |
| --- | --- | --- |
| 스크립트 | 우리 파일, `appleid.cdn-apple.com`, `'wasm-unsafe-eval'` | Apple JS(로그인 화면에서만 넣는다), hash-wasm의 WebAssembly |
| 스타일 | 우리 파일, `'unsafe-inline'` | Apple JS가 공식 버튼을 인라인 스타일로 그린다 |
| 글꼴 | 우리 파일, `data:` | Apple JS가 버튼 글꼴을 `data:`로 넣는다 |
| 그림, 영상 | 우리 파일, `blob:` | 썸네일과 영상은 받은 바이트로 만든 `blob:` 주소다 |
| 연결 | 우리 출처, `https://*.r2.cloudflarestorage.com` | `/api`와, 서버가 넘기는 R2 서명된 주소(받기의 302, 직접 올리기의 PUT). 하위 도메인에 계정 id가 있어 *로 적는다 |
| 프레임 | `https://appleid.apple.com` | 창은 popup이라 쓰지 않을 수도 있다. 실제 로그인 전이라 Apple 출처 하나만 열어 둔다 |

2026-12-26 헤드리스 Chrome에서 빌드한 `dist`를 이 CSP로 내주고 가짜 api 앞에서 띄웠다. 로그인 화면(Apple 버튼)과 로그인한 화면에 CSP 위반 로그가 없었고, WebAssembly 컴파일, `blob:` 그림, R2 하위 도메인으로의 302가 막히지 않았다. 스타일에서 `'unsafe-inline'`을 빼면 버튼의 인라인 스타일 9개가, 글꼴에서 `data:`를 빼면 버튼 글꼴 2개가 막혔다.

## 가짜 로그인

로컬 api에는 로그인이 없다. 개발 서버에서는 `src/auth/devLogin.ts`가 로그인한 것처럼 만들고 화면 아래에 표시를 띄운다. 헤더는 붙이지 않는다.

`main.ts`는 `import.meta.env.DEV`일 때만 이 파일을 불러서 배포 빌드에서는 빠진다. `npm run build`가 끝나면 `scripts/check-dist.ts`가 `dist`에서 그 표시와 이름을 찾고, 있으면 실패한다. 개발 모드로 빌드한 결과에 돌리면 실패하는 것까지 확인했다.

```bash
NODE_ENV=development npx vite build --outDir /tmp/web-dev-build
DIST=/tmp/web-dev-build node scripts/check-dist.ts   # 실패해야 한다
```

## 디자인 토큰

`src/styles/tokens.css`에 docs/DESIGN.md의 값을 CSS 변수로 두었다. 화면은 변수만 쓴다. 글꼴은 앱의 파일(`ios/Chaenpics/Resources/Fonts`)을 그대로 불러서 레포에 두 벌 두지 않는다.
