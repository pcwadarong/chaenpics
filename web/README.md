# 웹 뷰어

맥에서 사진을 보는 웹페이지. 지금은 로컬에서만 돈다. 폴더 나무, 폴더 안의 사진, 검색, 사진 보기와 메모 복사, 끌어다 놓아 받은 편지함에 올리기가 된다. 계획은 이슈 #21에 있다.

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

## api를 부르는 길

브라우저는 개발 서버의 `/api`로 부르고, 개발 서버가 `http://localhost:8787`로 넘긴다(`vite.config.ts`의 `server.proxy`). 같은 출처라서 api에 CORS를 더하지 않는다. `Host`를 바꾸지 않아 api의 `localhost` 검사를 그대로 통과한다. 이 검사는 인증이 아니다(api/README.md).

파일을 받을 서명된 주소는 로컬 api가 요청한 Host 아래의 `/cdn-cgi/local/r2/`로 준다. 그래서 개발 서버가 이 경로도 Host를 바꾸지 않고 로컬 api로 넘긴다. Host를 바꾸면 서명이 맞지 않는다.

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

> 실제 R2는 다른 출처라 fetch로 읽으려면 R2 버킷에 CORS가 필요하다. 로컬에서는 같은 출처라 확인하지 못했다. #18에서 배포할 때 확인한다.

## 올리기

창 어디에 파일을 놓거나 왼쪽 아래 "사진 올리기"로 고르면 받은 편지함에 올린다. `src/upload/`가 api/README.md "업로드"의 순서를 따른다.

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

> R2 직접 업로드의 CORS: 로컬에서는 서명된 주소가 개발 서버 아래의 `/cdn-cgi/local/r2/`라 같은 출처여서 CORS를 거치지 않는다. 실제 R2는 다른 출처라 버킷에 `PUT`과 `if-none-match`, `x-amz-checksum-sha256` 헤더를 허용하는 CORS가 필요하다. #18에서 배포할 때 확인한다.

## 검색

`src/search/search.ts`는 앱의 `ios/Chaenpics/Search/SearchLibrary.swift`의 이름 맞추기를 그대로 옮겼다. 규칙은 docs/PLAN.md "검색"이고, 테스트의 기대값은 앱의 `SearchTests.swift`와 같은 목데이터(`library.json`)에서 같다.

옮긴 것은 낱말을 이름으로 나누기, 띄어 쓴 이름의 통째와 나눠 읽기, 이름이 맞는 기준, 칩 끄기, 폴더 안에서 찾기, 이름이 아닌 말을 사진 메모에서 찾기다. 메모 카드 목록(하루 메모 포함), 비슷한 이름 권하기, 조건을 하나 뺀 결과 권하기는 옮기지 않았다.

## 폴더 안

`src/folders/folderDetail.ts`가 앱의 `FolderDetail`과 같은 규칙을 쓴다. 평소에는 그 폴더에 바로 든 사진만, 태그나 즐겨찾기 칩을 하나라도 고르면 하위 폴더까지 찾는다. 날짜 머리글은 찍은 곳의 시차로 정한 날짜다. 비슷한 사진 묶음은 아직 겹치지 않고 한 장씩 보인다.

## 가짜 로그인

로컬 api에는 로그인이 없다. 개발 서버에서는 `src/auth/devLogin.ts`가 로그인한 것처럼 만들고 화면 아래에 표시를 띄운다. 헤더는 붙이지 않는다.

`main.ts`는 `import.meta.env.DEV`일 때만 이 파일을 불러서 배포 빌드에서는 빠진다. `npm run build`가 끝나면 `scripts/check-dist.ts`가 `dist`에서 그 표시와 이름을 찾고, 있으면 실패한다. 개발 모드로 빌드한 결과에 돌리면 실패하는 것까지 확인했다.

```bash
NODE_ENV=development npx vite build --outDir /tmp/web-dev-build
DIST=/tmp/web-dev-build node scripts/check-dist.ts   # 실패해야 한다
```

## 디자인 토큰

`src/styles/tokens.css`에 docs/DESIGN.md의 값을 CSS 변수로 두었다. 화면은 변수만 쓴다. 글꼴은 앱의 파일(`ios/Chaenpics/Resources/Fonts`)을 그대로 불러서 레포에 두 벌 두지 않는다.
