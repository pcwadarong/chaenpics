# 로컬 서버

Cloudflare Worker + D1 + R2. 로그인 세션이 없는 요청은 모두 401로 거절한다(아래 "로그인"). 로컬 설정(`wrangler.jsonc`의 `LOCAL_DEV`)으로 띄운 서버만 `localhost`로 온 요청을 로그인 없이 받는다.

staging을 Cloudflare에 만드는 순서와 설정은 [docs/STAGING.md](../docs/STAGING.md)에 있다. 원격 없이 staging 설정만 검사하려면 `npm run staging:check`를 돌린다.

prod 설정(`wrangler.jsonc`의 `env.prod`)은 같은 방식이다. `npm run prod:check`가 원격 없이 검사하고, `npm run prod:config`가 `CHAENPICS_PROD_D1_ID`, `CHAENPICS_PROD_BUCKET`으로 커밋하지 않는 `wrangler.prod.local.jsonc`를 만든다. `prod:config`는 시작할 때 지난번에 만든 두 파일을 먼저 지워서, 검사에 걸리면 옛 파일이 남지 않는다. 셸에 `CHAENPICS_STAGING_D1_ID`도 있고 값이 prod와 같으면 거절한다. 버킷 이름은 prod에는 `prod`만, staging에는 `staging`만 들어가야 받는다. prod 버킷의 R2 CORS 규칙은 커밋하지 않고 `prod:config`가 `staging/r2-cors.json`에서 출처만 prod `WEB_ORIGIN`으로 바꿔 `r2-cors.prod.local.json`으로 만든다. 그래서 staging 규칙(메서드, 헤더)을 고치면 prod 규칙도 같이 바뀌니, 고친 뒤 `prod:config`를 다시 돌리고 prod 버킷에 다시 건다. prod를 만드는 순서는 [docs/PROD.md](../docs/PROD.md)에 있다.

이 주소 검사는 인증이 아니다. `wrangler dev`에서는 `MF-Original-URL` 헤더로 Worker가 보는 주소를 바꿀 수 있어서, 포트에 닿는 사람은 검사를 통과한다. 그래서 `LOCAL_DEV`는 로컬 설정에만 두고 staging과 prod의 설정에는 넣지 않는다(`test/stagingConfig.test.ts`가 확인한다).

```bash
npm ci
npm run db:setup   # 마이그레이션과 시드. 이미 있는 행과 파일은 그대로 둔다
npm run dev        # http://localhost:8787
npm test
```

PR과 `main` push에서는 `.github/workflows/api.yml`이 같은 `npm ci`, `npm run typecheck`, `npm test`를 ubuntu에서 돌린다. 시험은 `vitest --shard`로 3묶음에 나눠 동시에 돌고, 타입 검사는 따로 한 번만 돈다. 모든 job이 성공해야 성공하는 마지막 job이 검사 이름 `test`를 맡는다. 시드 이미지 시험은 swift가 필요해 macOS에서만 돌고 CI에서는 건너뛴다.

받은 편지함은 시드가 아니라 마이그레이션이 만든다. 실제 DB에도 처음부터 있어야 해서다. 그래서 로컬에서 받은 편지함의 `updated_at`은 목데이터가 아니라 마이그레이션한 시각이다.

처음 상태로 돌리려면 `.wrangler/`를 지우고 `db:setup`을 다시 실행한다.

마이그레이션 `0008`은 RAW 칸(`0008_raw_file.sql`)에서 묶음 칸(`0008_photo_bundle.sql`)으로 바뀌었다. 예전 것을 적용한 `.wrangler/`에는 지운 RAW 칸이 남아 `GET /photos/:id`에 섞여 나오니, 지우고 `db:setup`을 다시 실행한다.

### 시드

시드는 `ios/Chaenpics/Resources/MockData/library.json`을 그대로 읽는다. 목데이터는 그 파일에서만 고친다.

사진마다 원본과 썸네일 두 장도 로컬 R2에 넣고, 라이브 포토(`photo-03`, `photo-35`)는 1.5초짜리 작은 목 영상(`live/{해시}.mov`)도 넣는다. 크기, 비율, 형식, 동영상 길이는 목데이터를 따르고 색은 앱의 목데이터와 같다. 파일은 레포에 두지 않고 `seed/images.swift`가 만들어서 macOS와 Xcode가 필요하다.

> 시드 사진의 `sha256`, `bytes`, 파일 키는 목데이터(`library.json`)의 값이 아니다. 시드가 파일을 만든 뒤 그 바이트의 해시와 크기로 정해서 DB에 넣는다. 목데이터의 값은 지어낸 것이라 R2의 파일과 맞지 않아서, 앱의 내보내기가 "받은 파일이 저장한 원본과 달라요"로 거절했다. 동영상은 실행마다 다른 바이트가 나와서(mov에 만든 시각이 든다) 목데이터에 맞는 값을 미리 적어 둘 수 없다. 그래서 `GET /photos`가 주는 이 세 값과 `live_video_key`는 `library.json`과 다르다. 나머지 열은 같다.
>
> 이미 DB에 있는 사진은 그대로 두고 파일도 새로 만들지 않는다. 예전 시드로 만든 `.wrangler/`는 해시가 지어낸 값 그대로이니, 지우고 `db:setup`을 다시 실행한다.

시드는 로컬에만 들어간다. 받는 인자는 `--persist-to <폴더>` 하나뿐이고 나머지는 거절한다. 마이그레이션은 따로 같은 폴더에 먼저 적용해야 한다.

```bash
npx wrangler d1 migrations apply DB --local --persist-to <폴더>
node seed/run.ts --persist-to <폴더>
```

시드와 같은 위치에 같은 이름의 폴더를 만들어 두었거나, 목데이터 사진을 휴지통에서 완전히 지웠으면 시드는 무엇이 문제인지 알리고 아무것도 넣지 않는다.

시드는 끝에 환경 이름 `local`을 로컬 DB의 `environment` 표와 로컬 R2의 `meta/environment` 파일에 적는다(아래 "환경 이름 확인"). 이미 있으면 어느 쪽도 고치지 않는다. 이 전에 만든 `.wrangler/`는 `npm run db:setup`을 한 번 더 돌리면 마이그레이션 `0015`와 이름이 들어간다. 다만 목데이터 사진을 휴지통에서 완전히 지운 적이 있으면 시드가 위의 검사에서 먼저 멈춰 이름까지 가지 않는다. 그때는 `.wrangler/`를 지우고 `db:setup`을 다시 돌린다. 이름이 들어가기 전에는 로컬의 휴지통 비우기가 멈춘다. 시험 서버(`test/server.ts`)도 테스트마다 두 쪽에 `local`을 적는다.

## 로그인

규칙과 그렇게 정한 이유는 [docs/APPLE.md](../docs/APPLE.md) "조각 1의 규칙"에 있다. 코드는 `src/auth/`(검증과 세션)와 `src/routes/auth.ts`(로그인 라우트)다.

| 누가 | 보내는 것 | 통과하는 곳 |
| --- | --- | --- |
| 앱 | `Authorization: Bearer <세션 토큰>` | 모든 라우트 |
| 웹 | 쿠키 `__Host-session`. 쓰기 요청(GET, HEAD, OPTIONS 밖)은 `Origin`이 `WEB_ORIGIN`과 같아야 한다 | 모든 라우트 |
| 맥의 백업 스크립트 | `Authorization: Bearer <BACKUP_TOKEN>` | `POST /backups` 하나 |
| 로컬 설정의 `localhost` | 아무것도. 앱의 Local 빌드가 붙이는 `Bearer local`도 보지 않는다 | 모든 라우트 |

`POST /auth/apple`은 `{identity_token, nonce}`를 받는다. `nonce`는 앱이나 웹이 로그인마다 새로 만든 16~256자의 값이고, Apple에는 그 SHA-256(16진수 소문자)을 넘긴다. 서버는 받은 값을 해시해 토큰의 `nonce`와 비교한다. 토큰의 `aud`가 번들 id(`APPLE_BUNDLE_ID`)면 앱 세션을 본문 `{client: "app", session_token}`으로, Services ID(`APPLE_SERVICES_ID`)면 웹 세션을 `Set-Cookie`로 주고 본문은 `{client: "web"}`이다.

| 응답 | 언제 |
| --- | --- |
| 401 `login_rejected` | identity token이 검사 하나라도 어긋났을 때. 어느 검사인지는 싣지 않는다 |
| 401 `unauthorized` | 세션이 없거나, 서명이 틀렸거나, 만료됐거나, 앱 토큰을 쿠키로(웹 토큰을 헤더로) 보냈을 때 |
| 403 `origin_mismatch` | 웹 세션의 쓰기 요청, 웹 로그인에서 `Origin`이 다르거나 없을 때 |
| 502 `apple_keys_unavailable` | Apple의 키 목록을 받지 못했을 때 |
| 500 `session_not_configured` | `SESSION_SECRET`이 비었거나 32자보다 짧을 때. 이때는 세션도 받지 않는다 |

세션은 `{c: "app"|"web", exp}`와 그 HMAC-SHA256이고 DB에 남기지 않는다. 앱은 1년, 웹은 30일이고, 남은 기간이 절반 아래면 응답에 같은 쪽의 새 토큰을 붙인다. 앱은 응답 헤더 `X-Session-Token`으로, 웹은 `Set-Cookie`로 받는다. 라우트가 4xx로 거절한 응답에도 붙는다.

> **`OWNER_APPLE_SUB`가 비어 있으면 모든 로그인이 401이다.** 서명, `iss`, `aud`, `exp`, `nonce`를 모두 넘은 토큰의 `sub`만 Worker 로그에 한 줄 남긴다(docs/APPLE.md 8번). 값을 넣은 뒤에는 남기지 않는다.

## 라우트

응답의 키와 형식은 `library.json`과 같다. 사진 목록과 변경 응답에는 `exif_json`이 없다. 시각은 초까지만 있는 UTC(`2026-10-02T14:30:00Z`)로 주고받는다.

사진 응답에는 DB에 없는 `taken_at_from_exif`(true/false)가 붙는다. `taken_at_original`이 EXIF(영상은 QuickTime)의 촬영 시각에서 왔으면 참이다. `taken_at_original`만 말하고, 소유자가 고친 날짜(`taken_at_override`)는 보지 않는다. 앱은 고친 날짜가 있는 사진을 이 값과 상관없이 근거로도 추천 대상으로도 쓰지 않는다.

- 사진은 `DateTimeOriginal`, 영상은 그것과 `CreationDate`, 시차가 붙은 `CreateDate`를 본다. 시차가 없는 시각 글자는 `tz_offset`의 시간대로 읽어 견준다(올리기 스크립트가 넣은 방식, `src/exifTakenAt.ts`).
- 시차 없는 `CreateDate`는 모두 거짓이다. 스크립트가 UTC로 읽었는지 현지 시각으로 읽었는지, 몇 시간 틀릴 수 있는 카메라 영상인지는 파일의 시간대까지 봐야 가르는데 그 값은 EXIF 원문에 남지 않는다. 틀린 참보다 잃는 참이 낫다.
- EXIF에 시각이 있어도 `taken_at_original`과 다르면, 1970년이나 1904년의 시작점이면(시차 없는 글자는 스크립트처럼 UTC로 읽어 견준다), 시차가 -12~+14시간 밖이면, EXIF가 없거나 깨졌으면 거짓이다.
- `taken_at_original`이 `imported_at`보다 뒤이거나 1900년 전이면 EXIF와 같아도 거짓이다. 시계가 틀린 카메라는 파일 수정 시각도 같은 값으로 남겨, 스크립트가 EXIF를 버리고 쓴 수정 시각이 EXIF와 같아진다. 스크립트는 훑은 때 + 하루까지 믿고 서버는 올린 때까지만 본다. 올리기가 훑은 뒤 하루 안에 끝나면 올린 때가 그보다 일러서, 스크립트가 버린 시각은 모두 거짓이 된다.

목록은 EXIF 원문을 싣지 않고 그 행에서 시각 칸만 꺼내 계산한다. 사진 1만 3천 장에서 D1이 읽은 행은 그대로였고, 전체 목록은 249ms에서 274ms, 12.49MB에서 12.84MB로 늘었다(로컬 서버, EXIF 3KB인 사진 3분의 2, 5번의 가운데 값). 앱은 칸이 없으면 모름으로 본다.

| 요청 | 하는 일 |
| --- | --- |
| `POST /auth/apple` | `{identity_token, nonce}`. Sign in with Apple의 토큰을 세션으로 바꾼다. 세션 없이 받는 유일한 라우트다(위 "로그인") |
| `POST /auth/logout` | `{}`. 웹 세션이면 같은 속성의 빈 쿠키(`Max-Age=0`)로 이 브라우저의 쿠키를 비운다. 이 응답에는 갱신 쿠키를 붙이지 않는다. 앱 세션은 아무것도 하지 않고 200이다(앱은 Keychain에서 지운다) |
| `GET /folders` | 폴더 전체. 나눠 준다 |
| `GET /folders/inbox` | `{id}`. 새로 가져온 사진이 들어오는 폴더 |
| `POST /folders` | `{name, parent_id}`. 맨 위 폴더는 `parent_id`가 `null`이다 |
| `PATCH /folders/:id` | `{name}`. 이름만 바꾼다. 이름 규칙과 409 `folder_name_taken`은 만들기와 같고, 받은 편지함은 409 `inbox_rename_forbidden`, 지운 폴더는 404 `folder_not_found`이다. 겹침은 살아 있는 폴더끼리만 본다. 지금 이름과 같으면 바꾸지 않고 그대로 준다. `photo_changes`에 사진 없는 줄(`folder_rename`)을 남겨 `revision`과 `/sync`가 알아본다. 되돌리기는 없다 |
| `POST /folders/:id/remove` | `{change_id, confirmed_photo_count, confirmed_folder_count}`. 폴더만 지우기. 빈 폴더도 이 길이다. 아래 "폴더만 지우기" |
| `POST /folders/:id/trash` | `{change_id, confirmed_photo_count, confirmed_folder_count}`. 안의 것까지 휴지통으로. 아래 "안의 것까지 휴지통으로와 복구" |
| `GET /folders/trash` | 휴지통의 폴더 칸. 나눠 주지 않는다 |
| `POST /folders/:id/restore` | `{change_id, confirmed_photo_count, confirmed_folder_count}`. 휴지통의 폴더 칸을 복구한다 |
| `POST /folders/:id/trash/clear` | `{}`. 사진이 남지 않은 폴더 칸을 휴지통에서 뺀다 |
| `PATCH /folders/:id/blog_url` | `{change_id, url}`. 여행 폴더의 블로그 글 주소를 붙이고, 바꾸고, 뺀다(`url`이 `null`). 아래 "여행 폴더의 블로그 글 주소" |
| `GET /folders/:id/photos` | 그 폴더에 바로 든 사진. 휴지통 사진은 뺀다. 나눠 준다 |
| `GET /photos` | 모든 폴더의 사진. 휴지통 사진은 뺀다. 나눠 준다 |
| `GET /photos/trash` | 휴지통 사진 전체. 최근에 버린 것부터. 나눠 준다. 폴더 칸에 든 사진은 `trash_folder_id`에 그 칸의 맨 위 폴더 id가 있다 |
| `GET /photos/:id` | 사진 한 장. 휴지통 사진도 준다. 목록과 달리 `exif_json`도 준다 |
| `GET /photos/:id/original` | 원본을 받을 R2 주소로 넘긴다 |
| `GET /photos/:id/thumb_sm`, `/thumb_lg` | 긴 변이 512px, 1600px인 썸네일을 받을 R2 주소로 넘긴다 |
| `GET /photos/:id/live_video` | 라이브 포토의 짧은 영상을 받을 R2 주소로 넘긴다 |
| `GET /tags` | 태그 전체. 사람, 반려동물, 안 쓴 태그도 있다. `created_at`(만든 시각)은 비어 있을 수 있다. 나눠 준다 |
| `GET /photo-tags` | 사진에 붙은 태그 전체. 나눠 준다 |
| `GET /memos` | 사진 메모와 하루 메모 전체. 나눠 준다 |
| `GET /links` | 사진에 붙은 링크 전체. 나눠 준다 |
| `GET /similar-groups`, `/similar-members` | 비슷한 사진 묶음과 구성원. 푼 묶음도 있다. 묶음의 `origin`은 `auto`(폰이 계산)나 `manual`(사용자가 만들거나 손댐)이다. 나눠 준다 |
| `GET /faces` | 모든 사진의 얼굴. 휴지통에 있는 사진의 얼굴도 있다. 나눠 준다. `?embedding=0`이면 벡터 대신 `has_embedding`만 준다(아래 "인물") |
| `GET /people/hidden` | 인물 탭에서 숨긴 사람과 얼굴. 나눠 준다 |
| `GET /cleanup/dismissed` | 정리 화면에서 다시 추천 안 하기로 한 것. 휴지통 사진의 것도 준다. 나눠 준다 |
| `GET /copy-groups` | `?min_method=<번호>`. 찍은 날이 달라진 똑같은 사진(사본)의 묶음. 정리 탭에서만 쓴다. 한 번에 다 준다(아래 "사본 짝") |
| `POST /faces/embeddings` | `{ids}`. 얼굴 id 1,000개까지의 벡터만 준다. 바꾸는 것이 없는 읽기다(아래 "인물") |
| `GET /sync` | `?since=<토큰>`. 토큰 뒤에 바뀐 것과 새 토큰을 준다. `since`가 없으면 지금의 토큰만 준다(아래 "바뀐 것만 받기") |
| `PATCH /photos` | `{photos: [{id, set}], confirmed_count}`. 사진마다 다른 값을 줄 수 있다 |
| `POST /photos/trash` | `{photo_ids, confirmed_count}`. 비슷한 사진 묶음 하나에서 지울 때는 `keep_photo_id`(남길 사진)를, 여러 묶음이면 `kept_groups`를 더한다 |
| `POST /photos/restore` | `{photo_ids, confirmed_count}` |
| `POST /photos/purge` | `{photos: [{id, deleted_at}], confirmed_count}`. "비우기". 처음 보내면 요청만 남기고, 24시간 뒤 다시 보내면 지운다. 지운 뒤에는 되돌릴 수 없다 |
| `POST /photos/live-off` | `{photo_ids, confirmed_count}`. 라이브 포토의 영상을 끈다. 30일 동안은 다시 켤 수 있다(아래 "영상 끄기") |
| `POST /photos/live-on` | `{photo_ids, confirmed_count}`. 끈 영상을 다시 켠다 |
| `POST /photos/blur` | `{photos: [{id, blur_score}]}`. 폰이 잰 선명도를 쓴다(아래 "흐림 점수") |
| `POST /copy-pairs` | `{method, pairs: [{photo_ids: [a, b], distance}]}`. 폰이 찾은 사본 짝을 더한다(아래 "사본 짝") |
| `POST /memos` | `{photo_id, body}` 또는 `{day, body}`. 사진이나 하루(`2026-10-02`)에 메모를 더한다 |
| `PATCH /memos/:id` | `{body}` |
| `POST /memos/:id/remove` | `{}`. 메모를 없앤다 |
| `POST /links` | `{photo_id, url, label, app}`. `label`과 `app`은 `null`일 수 있다 |
| `PATCH /links/:id` | `{url, label, app}` 중 바꿀 것만 |
| `POST /links/:id/remove` | `{}`. 링크를 없앤다 |
| `POST /tags` | `{kind, name}`. 새 태그는 `temporary`다. `kind`는 `topic`, `occasion`, `mood` 중 하나다 |
| `PATCH /photo-tags` | `{photo_ids, add_tag_ids, remove_tag_ids, confirmed_count}`. 고른 사진 모두에 같은 태그를 붙이고 뗀다 |
| `POST /temporary-tags/keep` | `{tag_ids}`. 정리 화면에서 남기기로 한 임시 태그를 고정 태그로 바꾼다 |
| `POST /temporary-tags/remove` | `{change_id, tags: [{id, photo_ids}], confirmed_count}`. 임시 태그를 없애고 붙어 있던 사진에서 뗀다. 사진은 그대로다 |
| `POST /people` | `{kind: "pet", name}`. 반려동물을 더한다. 사람은 얼굴에 이름을 붙여 만든다 |
| `PATCH /people/:id` | `{name}`. 사람이나 반려동물의 이름만 바꾼다 |
| `POST /people/hidden` | `{kind, target_ids, hidden}`. 인물 탭에서 숨기거나 다시 보이게 한다 |
| `POST /faces` | `{change_id, faces: [{id, photo_id, bbox, embedding}]}`. 폰이 찾은 얼굴을 더한다. 이미 있는 id는 건너뛰고, 벡터가 빈 얼굴이면 벡터만 채운다(아래 "얼굴 올리기") |
| `POST /faces/name` | `{change_id, face_ids, name 또는 tag_id, confirmed_count}`. 이름 없는 얼굴에 이름을 붙인다 |
| `POST /faces/unname` | `{change_id, face_ids, tag_id, confirmed_count}`. "이 사람이 아니에요". 그 사람의 얼굴에서 이름을 뗀다(아래 "얼굴에서 이름 떼기") |
| `POST /cleanup/dismissed` | `{kind, target_id}`. 정리 화면에서 다시 추천 안 함으로 한다 |
| `POST /cleanup/dismissed/remove` | `{kind, target_id}`. 다시 추천 안 함을 되돌린다 |
| `POST /similar-groups` | `{change_id, photo_ids, groups: [{members: [{photo_id, distance, keep}]}]}`. 폰이 계산한 묶음을 올린다(아래 "비슷한 사진 묶음 쓰기") |
| `POST /similar-groups/manual` | `{change_id, photo_ids, cover_photo_id}`. 고른 사진을 직접 묶는다 |
| `PATCH /similar-groups/:id` | `{change_id, stacked, cover_photo_id}` 중 바꿀 것만. 묶음을 풀거나 다시 겹치고, 대표 사진을 바꾼다 |
| `POST /similar-groups/:id/members/remove` | `{change_id, photo_id}`. 묶음에서 한 장을 뺀다 |
| `POST /people/:id/merge` | `{change_id, into, confirmed_count}`. 두 사람을 합친다 |
| `POST /changes/:id/undo` | `{confirmed_count}`. 위의 변경을 `change_id`로 되돌린다. `POST /faces`, `POST /similar-groups`, `POST /tags`, `POST /temporary-tags/keep`, `POST /people`, `PATCH /people/:id`, `POST /people/hidden`, `POST /cleanup/dismissed`, `/cleanup/dismissed/remove`는 빼고. 한 장이면 `{}`를 보낸다. 완전히 지운 것은 되돌릴 수 없다 |
| `POST /uploads` | `{sha256, file_name}`. 올릴 주소를 준다. 라이브 포토는 `live_video_sha256`를 더한다 |
| `POST /photos` | 업로드가 끝난 사진을 기록한다. 라이브 포토는 `live_video: {sha256, bytes, md5}`를, 함께 찍은 RAW와 JPEG는 `bundle_id`를 더한다. "새 사진으로 저장"은 `edited_from_id`, `edit_save_id`, `place_detail`을 더한다(모두 생략할 수 있다, 아래 "새 사진으로 저장") |
| `POST /backups` | `{}`. 맥의 백업이 끝났다고 남긴다. 201과 `{backup_run: {id, finished_at}}`을 준다(아래 "백업") |
| `POST /devices/:id` | `{apns_token, apns_env, notify_backup, notify_blog_waiting}`. 서버 푸시를 받을 기기를 등록하거나 고친다. 앱 세션으로만 받는다(아래 "기기") |
| `POST /devices/:id/remove` | `{}`. 로그아웃할 때 이 기기를 없앤다. 없는 id도 200이다 |

사진에 붙은 태그, 메모, 링크, 묶음에는 휴지통에 있는 사진의 것도 들어 있다.

없애는 요청이 `DELETE`가 아니라 `POST .../remove`인 이유는, 파일을 지우는 코드가 새로 생겼는지를 `delete`라는 낱말로 찾기 때문이다(`test/safety.test.ts`).

`set`으로 바꿀 수 있는 값은 `folder_id`, `favorite`, `film_stock`, `roll_no`, `taken_at_override`, `location_override`, `place_name`, `place_detail`, `edit_json`이다.

장소 이름은 두 칸이다. `place_name`은 날짜 옆에 붙는 짧은 이름(`애월`)이고, `place_detail`은 지도에 쓰는 긴 이름(`애월읍 · 제주`, 읍·면·동과 시·도)이다. 서버는 형식을 확인하지 않고, 둘 중 하나만 보내면 다른 하나는 그대로다. 사진 앱에서 가져온 사진은 `place_detail` 없이 기록하고, 앱이 좌표로 이름을 찾은 뒤 `PATCH /photos`로 채운다(#19). `POST /photos`는 "새 사진으로 저장"이 바탕 사진의 이름을 옮길 수 있게 `place_detail`을 받지만 보내지 않아도 된다.

### 편집

`edit_json`은 사진 편집을 담은 JSON 글자이고 null이면 원래대로다. 모양과 정규화 규칙은 `docs/PHOTO_EDIT.md` 1-2, 1-3, 예시는 `docs/fixtures/photo-edit-v1.json`이다. 서버가 정규화한 글자로 저장하고 목록과 응답에도 글자 그대로 준다(`location_override`처럼 객체로 풀지 않는다).

```json
{"change_id":"…","photos":[{"id":"p1","set":{"edit_json":"{\"v\":1,\"turns\":1}"},"if_edit_json":null}]}
```

- `set`에 `edit_json`이 있으면 그 사진 칸에 `if_edit_json`(편집 화면을 열 때 본 값, 없었으면 null)을 꼭 보내고, 없으면 보내지 않는다. 어기면 400 `invalid_body`다.
- `if_edit_json`도 같은 정규화를 거쳐 견준다. 같은 편집이면 글자가 달라도 같다.
- 지금 값이 `if_edit_json`과 다르면 아무것도 바꾸지 않고 409 `edit_conflict`와 `photos: [{id, edit_json}]`(지금 값)를 준다. 비교는 쓰는 트랜잭션 안에서 해서, 두 기기가 같은 값을 보고 저장하면 뒤에 온 쪽이 409다. 그래도 저장하려면 새 `change_id`와 새로 읽은 값으로 보낸다. 답을 못 받아 같은 `change_id`로 다시 보낸 요청은 자기 편집 때문에 409가 되지 않고 200 replay다.
- 사진인지 동영상인지는 DB의 `kind`로 나눈다(`video`, `screen_recording`이 동영상). 사진의 `trim`, 동영상의 `angle`과 `color`, 범위 밖이나 모르는 키, `v`가 1이 아닌 값은 400 `edit_invalid`와 `photo_ids`, `issues`다.
- `trim.end_ms`가 영상 길이(`duration_ms`)보다 길거나 길이를 모르면 409 `trim_out_of_range`와 `photos: [{id, duration_ms}]`다. 이것도 쓰는 트랜잭션 안에서 본다.
- 조건은 `if_edit_json`이 있는 사진에만 건다. 편집이 있는 사진에 장소 이름, 폴더 같은 값만 보내면 그대로 바뀐다. 여러 장 중 한 장이라도 막히면 아무 사진도 바뀌지 않는다.
- 변경 기록에 `edit_json`의 전과 후가 남아 다른 값처럼 되돌린다. 그 뒤에 다시 고쳤으면 `changed_later`다.

되돌리기를 포함해 두 장 이상이면 사용자가 확인한 장 수를 `confirmed_count`로 보낸다. 없거나 실제 장 수와 다르면 아무것도 바꾸지 않고 409와 `target_count`를 준다.

되돌리려는 사진 중 지금 값이 그 변경을 한 직후와 다른 것이 있으면 전부 되돌리지 않고 409 `changed_later`와 그 사진의 id를 준다. 장 수 확인보다 먼저 알린다. 그사이의 변경 기록은 보지 않는다. 태그를 붙이고, 떼고, 다시 붙인 뒤 첫 붙이기를 되돌리면 거절하지 않고 태그를 뗀다.

폴더 이름은 앞뒤 공백을 빼고 NFC로 맞춰 저장한다. 같은 위치에 그 이름이 있으면 409 `folder_name_taken`, 비었으면 400 `folder_name_empty`다.

이름은 맞춘 뒤 100자까지다. 유니코드 코드 포인트로 세고(Swift의 `unicodeScalars.count`), 넘으면 400 `folder_name_too_long`과 `max_length`를 준다. 맞추기 전 이름이 UTF-16으로 1,000을 넘어도 같은 오류다. 앱이 이름을 맞춰서 보내면 100자만 확인하면 된다.

사진이 폴더에 들어오거나 나가면 그 폴더의 `updated_at`이 바뀐다. 휴지통에 있는 사진은 폴더에 없는 것으로 본다. 부모 폴더의 시각은 바꾸지 않는다.

지운 폴더(`deleted_at`이 있는 줄, migrations/0017)는 없는 폴더로 본다. 목록과 `/sync`에 나오지 않고, 그 폴더로 사진을 기록하거나 옮기거나 그 안에 폴더를 만들면 404 `folder_not_found`와 `folder_ids`다. 확인한 뒤 쓰기 전에 지워져도 쓰는 문장이 다시 봐서 같은 404다. 되돌리면 휴지통 밖의 사진이 지운 폴더에 들게 되면 409 `changed_later`다.

#### 폴더만 지우기

`POST /folders/:id/remove`는 그 폴더에 바로 든 휴지통 밖의 사진과 살아 있는 바로 아래 폴더를 한 칸 위로 올리고, 그 폴더에 지운 시각을 적는다. 줄은 지우지 않는다.

| | 위 폴더가 있을 때 | 맨 위 폴더일 때 |
| --- | --- | --- |
| 바로 든 사진 | 위 폴더로 | 받은 편지함으로 |
| 바로 아래 폴더 | 위 폴더의 맨 뒤로 | 맨 위의 맨 뒤로 |
| 휴지통에 있던 사진, 그 아래 폴더의 사진 | 그대로 | 그대로 |

- 올라간 자리에 같은 이름의 살아 있는 폴더가 있으면 비는 가장 작은 번호를 붙인다(`1일차 (2)`). 100자를 넘으면 원래 이름의 뒤를 자른다.
- 맨 뒤는 새 폴더(`POST /folders`)와 같이 그 자리의 지운 폴더 줄까지 센 가장 큰 순서의 다음이다. 지운 폴더를 되살려도 순서가 겹치지 않는다. 계획한 뒤 쓰기 전에 그 자리에 폴더가 생기거나 사진이 갈 폴더가 지워지면 다시 계획한다.
- 앱은 고르기 시트에 보인 수를 보낸다. 사진 수는 휴지통 밖의 바로 든 사진, 폴더 수는 살아 있는 바로 아래 폴더다. 빈 폴더는 0, 0이다. 서버가 쓰는 트랜잭션에서 다시 세어 다르면 아무것도 바꾸지 않고 409 `confirmation_required`와 지금의 `photo_count`, `folder_count`를 준다. 사진 id는 받지 않아서 1,000장을 넘는 폴더도 된다.
- 답은 `{change_id, folder_id, photo_count, folder_count, parent_id, photo_folder_id}`다. `parent_id`는 하위 폴더가 올라간 자리(맨 위면 null), `photo_folder_id`는 사진이 들어간 폴더다. 사진 목록은 주지 않으니 앱은 `/sync`로 맞춘다.
- 받은 편지함은 400 `folder_not_removable`, 없거나 이미 지운 폴더는 404 `folder_not_found`다. 같은 `change_id`로 다시 보내면 다시 지우지 않고 처음 답에 `replayed: true`, `undone`을 붙여 준다.
- 기록은 `person_changes`(`folder_remove`, 폴더의 자리, 이름, 순서, 지운 시각)와 같은 `change_id`의 `photo_changes`(사진의 `folder_id`)에 남는다. `/sync`는 이 기록으로 폴더를 통째로 다시 줘서, 빈 폴더를 지워도 다른 기기의 목록에서 빠진다.

`POST /changes/:id/undo`로 되돌리면 폴더, 하위 폴더의 자리와 이름, 사진의 자리가 원래대로다. 사진이 둘 이상이면 `confirmed_count`에 `photo_count`를 보낸다. 사진이 1,000장을 넘으면 답의 `photos`는 빈 목록이다.

| 그사이에 | 되돌리면 |
| --- | --- |
| 옮긴 사진이 있다 | 409 `changed_later`와 그 `photo_ids`. 아무것도 바꾸지 않는다 |
| 올라간 하위 폴더의 이름을 바꾸거나 지웠다 | 409 `changed_later`와 `photo_ids: []`, `folder_ids` |
| 위 폴더도 지웠다 | 409 `changed_later`와 그 위 폴더가 든 `folder_ids`. 지운 폴더 안에 되살리면 아무 데도 보이지 않는다 |
| 되살릴 자리에 같은 이름의 폴더를 새로 만들었다 | 되살린 폴더에 번호를 붙인다(`2026.10 제주 (2)`). 새로 만든 폴더는 그대로다 |

#### 안의 것까지 휴지통으로와 복구

`POST /folders/:id/trash`는 폴더와 그 아래 살아 있는 폴더 전부에 지운 시각과 묶음 표시(`trash_change_id`, 이번 `change_id`)를 적고, 그 안의 휴지통 밖 사진을 모두 휴지통에 넣는다. 폴더의 자리와 이름은 그대로다. 휴지통에는 폴더 한 칸으로 보인다.

- 수는 하위 폴더까지 휴지통 밖의 사진 전부와, 자기를 넣은 살아 있는 폴더 전부다. 다르면 409 `confirmation_required`와 지금 수다. 사진 id는 받지 않는다.
- 이미 휴지통에 있던 사진은 건드리지 않아 따로 30일을 센다. 먼저 따로 버린 하위 폴더는 자기 칸으로 남는다.
- 답은 `{change_id, folder_id, photo_count, folder_count}`다. 받은 편지함은 400 `folder_not_removable`, 없거나 지운 폴더는 404 `folder_not_found`다. 영상을 지우는 중인 사진(`purge_run_id`)이 있으면 409 `photo_purging`이다.
- `POST /changes/:id/undo`로 되돌리면 폴더와 사진이 버리기 전으로 돌아온다. 그사이 칸에서 하나씩 꺼낸 사진이 있으면 409 `changed_later`다.

`GET /folders/trash`는 칸마다 `{id, name, parent_id, deleted_at, change_id, folder_count, photo_count}`를 준다. `id`는 칸의 맨 위 폴더, `parent_id`는 버릴 때의 위 폴더, `photo_count`는 칸에 남은 휴지통 사진이다. 사진이 남았거나 버린 지 30일이 안 된 칸만 나온다. 휴지통 사진의 `trash_folder_id`가 이 `id`면 그 칸의 사진이고, null이면 낱장이다. 칸에 드는 사진은 사진의 폴더가 그 묶음이고 그 묶음의 기록이 그 사진을 휴지통에 넣은 것이다.

`POST /folders/:id/restore`는 칸을 복구한다. 수는 칸에 남은 사진과 묶음의 폴더 전부다.

- 묶음의 폴더를 모두 살리고 그 묶음이 버린 사진만 꺼낸다. 버리기 전부터 휴지통에 있던 사진과 그 뒤 하나씩 꺼낸 사진은 건드리지 않는다. 꺼낸 사진의 비우기 요청은 취소된다.
- 맨 위 폴더는 원래 위 폴더가 살아 있으면 그 자리의 원래 순서로, 아니면 위로 따라 올라가 처음 만나는 살아 있는 폴더(없으면 맨 위)의 맨 뒤로 간다. 그 자리에 같은 이름이 있으면 묻지 않고 번호를 붙인다. 하위 폴더는 그대로다.
- 답은 `{change_id, folder_id, photo_count, folder_count, parent_id, name, purged_count}`다. `parent_id`와 `name`은 들어간 자리와 이름, `purged_count`는 그 묶음이 버린 사진 중 이미 완전히 지운 수다.
- 칸의 맨 위 폴더가 아니면 404 `folder_not_found`, 지우는 중인 사진이 있으면 아무것도 바꾸지 않고 409 `photo_purging`이다.
- 되돌리면 같은 칸으로 다시 휴지통에 들고 30일은 지금부터 센다. 그사이 살린 폴더에 하위 폴더를 만들었거나 사진을 옮겨 왔으면 409 `changed_later`와 그 `folder_ids`다. 되돌리면 그 폴더와 사진이 지운 폴더 안에 갇힌다.
- 복구한 뒤 칸의 사진을 다른 폴더로 옮겼으면 복구를 되돌려도 막지 않는다. 그 사진은 옮긴 폴더에서 낱장으로 휴지통에 들고 칸에는 들지 않는다.

`POST /folders/:id/trash/clear`는 칸을 비운 뒤(`POST /photos/purge`) 남은 사진이 0장일 때 앱이 부른다. 묶음 표시만 비우고 폴더 줄은 지운 채 남는다. 남은 사진이 있으면 409 `trash_folder_not_empty`와 `photo_count`, 칸이 아니거나 이미 뺐으면 404 `folder_not_found`다. 되돌리지 않는다.

비우기는 지금의 `POST /photos/purge` 그대로다. 앱이 칸의 사진 id와 `deleted_at`을 모아 보낸다. 비우기를 요청한 뒤 24시간 안에 칸을 복구하면 요청이 취소되고, 24시간 뒤 같은 사진으로 다시 보낸 비우기는 409 `not_in_trash`로 아무것도 지우지 않는다. 지우는 중이면 복구가 막힌다.

#### 여행 폴더의 블로그 글 주소

`PATCH /folders/:id/blog_url`은 폴더의 `blog_url`을 쓴다. 붙이기, 바꾸기, 빼기가 이 하나다. `change_id`는 꼭 보낸다.

- 여행 폴더는 맨 위의 살아 있는 `여행` 폴더 바로 아래 폴더다. 앱의 여행 폴더 추천처럼 이름으로 찾는다. `1일차`처럼 그 아래 폴더와 `여행` 자신은 아니다.
- 붙이기와 바꾸기는 여행 폴더에서만 된다. 아니면 409 `folder_not_trip`이다. 빼기(`url: null`)는 어느 폴더에서나 된다.
- `여행`을 폴더만 지워 아래 폴더가 맨 위로 올라가거나 `여행`의 이름을 바꾸면 그 아래 폴더는 여행 폴더가 아니다. 붙어 있던 주소는 그대로 두고 새로 붙이기만 막는다.
- 주소는 `http://`나 `https://`로 시작해야 한다. 공백, 줄바꿈 같은 제어 문자, 아이디와 비밀번호(`user:pass@`)가 들면 안 되고, 보낸 글자와 저장할 모양이 모두 2,000자까지다. 아니면 400 `blog_url_invalid`와 `max_length`다. 사진의 링크처럼 `URL`이 읽은 모양으로 저장해서 한글은 %로 바뀐다.
- 서버는 이 주소로 접속하거나 내용을 읽지 않는다.
- 지운 폴더나 없는 폴더는 404 `folder_not_found`다.
- 답은 `{change_id, folder_id, blog_url}`다. `blog_url`은 이 요청이 쓴 값이다. 지금과 같은 주소여도 기록을 남겨, 다시 보낸 요청이 처음과 같은 답을 받는다.
- `person_changes`에 `folder_blog` 기록을 남긴다. `{"folder_blogs": {"폴더 id": {"blog_url": …}}}` 모양이고, 붙이기 전이면 `null`이다. `/sync`는 이 기록을 보고 폴더를 통째로 다시 준다.
- `POST /changes/:id/undo`로 바로 앞의 주소로 되돌린다. 그 뒤에 다른 기기가 주소를 바꿨거나 폴더를 지웠으면 409 `changed_later`와 그 `folder_ids`다. 되돌리면 나중에 바꾼 주소를 덮는다.
- 폴더만 지우기, 안의 것까지 휴지통으로, 복구와 그 되돌리기는 이 칸을 쓰지 않아서 주소가 그대로 남는다.

`POST /photos/restore`는 사진의 폴더가 지워졌으면 살아 있는 가장 가까운 위 폴더로, 없으면 받은 편지함으로 꺼낸다. 옮긴 폴더는 `folder_id`로 변경 기록에 남아 되돌리면 원래 폴더의 휴지통으로 돌아간다. 넣을 폴더가 그사이에 지워지면 아무것도 바꾸지 않고 409 `folder_changed`와 `folder_ids`를 준다. 같은 내용으로 다시 보내면 새 자리를 찾는다.

본문은 `application/json`만 받고 1,900,000바이트까지다. 한 번에 바꿀 수 있는 사진은 5,000장이다. `exif_json`은 500,000바이트까지다.

지우는 중인 사진이 하나라도 섞이면 수정, 휴지통, 복구, 영상 끄기와 켜기, 되돌리기는 아무것도 바꾸지 않고, `POST /uploads`와 `POST /photos`도 있는 사진이라고 답하지 않는다. 모두 409 `photo_purging`과 `photo_ids`를 준다.

요청을 받아 사진을 확인한 뒤 쓰기 전에 휴지통 비우기가 그 사진을 완전히 지웠으면, 수정, 휴지통, 복구와 메모, 링크, 태그 바꾸기는 아무것도 바꾸지 않고 404 `photo_not_found`와 `photo_ids`를 준다. 바뀐 것이 없는 200으로 답하지 않는다. 메모나 링크를 id로 고치거나 지울 때는 그것도 사진과 함께 없어졌으므로 404 `memo_not_found`, `link_not_found`다.

### 묶음에서 남길 사진

정리 화면에서 비슷한 사진 묶음을 지울 때는 남길 한 장을 `keep_photo_id`로 함께 보낸다. 서버는 쓰는 트랜잭션 안에서 아래를 확인하고, 하나라도 어기면 아무것도 휴지통에 넣지 않는다. `keep_photo_id`가 없으면 묶음이 아닌 요청으로 보고 지금처럼 넣는다.

묶음(`similar_members`)에는 RAW와 JPEG 짝 중 표지 한 장만 들어간다. 그래서 `photo_ids`에는 묶음 구성원과 함께 그 구성원과 `bundle_id`가 같은 짝도 넣을 수 있고, 한 요청이라 되돌리기도 짝까지 한 번에 된다. 남길 사진의 짝은 넣을 수 없다. 남길 칸이 갈라진다. 구성원 없이 그 짝만 보내도 받는다. 짝은 묶음 밖 사진이 아니라서 막지 않는다.

| 어긴 것 | 답 | 앱이 할 일 |
| --- | --- | --- |
| 남길 사진이 `photo_ids`에 있다 | 400 `invalid_body` | 앱의 버그다. 묶음을 다시 읽는다 |
| 남길 사진이 없다 | 404 `photo_not_found`, `photo_ids: [남길 사진]` | 목록을 다시 받는다 |
| 남길 사진이 휴지통에 있다 | 409 `kept_photo_trashed`, `photo_ids: [남길 사진]` | 나머지도 지우지 않았다고 알리고, 남은 사진 중에 남길 한 장을 다시 정하게 한다 |
| 남길 사진과 같은 묶음의 구성원도 구성원의 짝도 아닌 사진이 있다, 또는 남길 사진의 짝이 있다 | 409 `not_in_group`, 그 사진의 `photo_ids` | 묶음을 다시 받는다 |

묶음 여러 개를 한 요청으로 지울 때는 `keep_photo_id` 대신 `kept_groups: [{group_id, keep_photo_id, photo_ids}]`로 묶음마다 보낸다. 요청 하나, 기록 하나라 한 번에 되돌린다. 묶음마다 위의 확인을 그 묶음(`group_id`)의 남길 사진으로 하고, 하나라도 어기면 다른 묶음까지 아무것도 넣지 않는다.

- 사용자가 남길 사진까지 골라 묶음 전체를 지우면 `keep_photo_id: null`로 적는다. 그 묶음의 구성원과 짝인지만 본다. 키를 빼면 앱이 남길 사진을 빠뜨린 것인지 몰라 400이다.
- 묶음마다 적은 `photo_ids`를 모으면 위의 `photo_ids`와 같아야 하고, 한 사진이 두 묶음에 있거나 같은 `group_id`가 두 번 나오면 400이다.
- 어느 묶음의 남길 사진이 지울 목록에 있으면 400, 남길 사진의 RAW 짝이 다른 묶음의 지울 사진에 있으면 409 `not_in_group`이다. 짝만 지워지면 남길 칸이 갈라진다.
- `keep_photo_id`와 `kept_groups`를 같이 보내면 400이다. `kept_groups`를 모르는 예전 서버는 모르는 키라 400 `invalid_body`로 거절하고 아무것도 넣지 않는다.

확인하는 사이 다른 기기에서 남길 사진을 휴지통에 넣었거나 폰이 묶음을 다시 계산했어도, 쓰는 순간에 다시 보므로 남길 사진 없이 묶음 전체가 휴지통에 가거나 묶음 밖의 사진이 섞여 들어가지 않는다. 거절한 요청은 기록하지 않아서 고친 뒤 같은 `change_id`로 다시 보내도 된다.

### 비슷한 사진 묶음 쓰기

묶음을 찾는 계산은 폰이 하고 서버는 저장만 한다(#17). 묶음은 둘로 나뉜다.

| `origin` | 무엇 | 폰이 다시 계산해 올리면 |
| --- | --- | --- |
| `auto` | 폰이 계산해 올린 묶음 | 계산한 사진이 한 장이라도 들어 있으면 지우고 새 묶음으로 바꾼다 |
| `manual` | 사용자가 직접 묶었거나 풀기, 대표 바꾸기, 한 장 빼기로 손댄 묶음 | 그대로 둔다. 그 사진은 새 묶음에 넣지 않는다 |

정리 화면에서 다시 추천 안 함으로 한 묶음(`similar_group`)도 `auto`지만 지우지 않는다. 지우면 새 id로 다시 추천된다. 기준값을 바꿔 다시 계산해도 사용자가 정한 묶음이 되살아나거나 풀리지 않게 하려는 것이다.

다만 다시 추천 안 함 뒤에 가져온 사진이 그 묶음과 새로 묶이면 바꾼다. 새 묶음 하나에 그 묶음의 휴지통 밖 구성원이 모두 들었고, `dismissed_at`보다 `imported_at`이 늦고 휴지통에 없는 사진이 함께 있을 때다. 그 사진이 직접 묶은 묶음이나 다른 다시 추천 안 함 묶음에 있으면 새 묶음에 들어가지 못하니 세지 않는다. 묶음이 둘로 갈리면 숨긴 채 그대로 둔다. 갈린 조각이 요청 둘에 걸쳐 앞 요청만 오면 남은 사진이 묶음을 잃기 때문이다. 새 묶음은 새 id라 다시 추천 안 함이 따라가지 않아 정리 화면에 새 사진과 함께 다시 보인다. 옛 묶음을 가리키던 다시 추천 안 함 줄은 남지만 읽을 때 걸러진다. 기준값이나 계산 버전만 바뀌었거나, 복구한 옛 사진이 들어오거나, 같은 계산을 다시 보내면 그대로다. 다시 보인 묶음을 또 다시 추천 안 함으로 하면 그때보다 늦게 가져온 사진이 있어야 다시 보인다. 폰은 그런 사진이 묶음의 어느 한 장과 30분 안에 찍혔을 때만 그 묶음의 사진을 계산에 넣는다.

서버가 늘 지키는 것:

- 한 사진은 한 묶음에만 있다. 직접 묶은 사진은 원래 묶음에서 빠진다.
- 대표 사진(`cover_photo_id`)은 그 묶음의 구성원이고, 남길 사진(`keep`)은 묶음마다 하나다. 구성원이 빠져 대표나 남길 사진이 없어지면 휴지통에 없는 것, 남기기로 한 것, 가장 비슷한 것 순으로 다시 고른다(휴지통 비우기와 같은 순서). 남길 사진이 없으면 대표가 남길 사진이다.
- 한 장 이하만 남은 묶음은 없앤다. 응답의 `removed_group_ids`로 알린다.
- 휴지통에 있는 사진은 새 묶음에 넣지 않는다. 이미 묶음에 있는 사진을 휴지통에 넣으면 대표 사진이어도 묶음은 그대로다. 복구하면 다시 묶음으로 보인다.

`POST /similar-groups`는 폰이 계산한 결과를 올린다. `photo_ids`는 이번에 계산한 사진 전부(5,000장까지), `groups`는 그중 묶인 것이다. 묶음마다 두 장 이상이고 남길 사진(`keep: true`)이 하나여야 하며, 대표 사진은 그 남길 사진이다. `distance`는 0 이상의 숫자로 남길 사진과의 거리다.

```json
{
  "change_id": "…",
  "photo_ids": ["photo-01", "photo-02", "photo-03", "photo-04"],
  "groups": [{ "members": [{ "photo_id": "photo-02", "distance": 0, "keep": true }, { "photo_id": "photo-01", "distance": 0.12, "keep": false }] }]
}
```

- 한 사진이 두 묶음에 있거나, `photo_ids`에 없는 사진이 `groups`에 있으면 400 `invalid_body`다.
- `photo_ids` 중 한 장이라도 든 `auto` 묶음은 계산하지 않은 구성원까지 통째로 지운다. 폰은 비교한 범위(예: 같은 날) 전체를 한 번에 보낸다.
- 새 묶음이 지금 있는 `auto` 묶음과 같으면(펼친 묶음, 대표가 남길 사진, 구성원의 사진과 거리와 남길 사진 표시가 모두 같고 휴지통 사진이 없음) 지우지 않고 id까지 그대로 둔다. 기록과 응답, `/sync`에는 바뀐 묶음만 들어간다. 바뀐 것이 없어도 기록 한 줄은 남아 같은 `change_id`로 다시 보내면 처음 답을 준다. D1 하루 쓰기 한도를 아끼려는 것이다(docs/CACHING.md "바뀌지 않은 것은 다시 쓰지 않기").
- 휴지통에 있는 사진, `manual` 묶음이나 다시 추천 안 함으로 한 묶음의 사진은 넣지 않고 `skipped_photo_ids`로 알린다. 넣지 못해 한 장만 남은 묶음은 만들지 않고, 남은 한 장도 `skipped_photo_ids`에 들어간다.
- 없는 사진이 하나라도 있으면 404 `photo_not_found`, 지우는 중인 사진이면 409 `photo_purging`이고 아무것도 바꾸지 않는다.
- 폰이 계산한 값이라 장 수를 확인받지 않고, 되돌리지 않는다(`POST /changes/:id/undo`는 404 `change_not_found`). 기록은 `person_changes`에 `similar_detect`로 남아 `revision`이 바뀐다. 흐림 점수와 달리 `revision`에 넣은 이유는, 묶음이 통째로 바뀌어 받는 도중에 섞이면 한 사진이 두 묶음에 있는 캐시가 생기기 때문이다. 그래서 폰은 계산하는 동안 조금씩 자주 보내지 말고 모아서 보낸다. 보낼 때마다 다른 기기의 전체 받기가 처음부터 다시 시작된다.

나머지 셋은 사용자가 바꾸는 요청이다. 사진의 값은 바꾸지 않고 보이는 방식만 바꿔서 장 수를 확인받지 않는다(`confirmed_count` 없음, AGENTS.md 0-6의 예외). 대신 `POST /changes/:id/undo`에 `{}`로 되돌린다. 앱은 바꾼 뒤 되돌리기 알림을 띄운다.

| 요청 | 하는 일 | 거절 |
| --- | --- | --- |
| `POST /similar-groups/manual` | 두 장 이상을 새 `manual` 묶음으로 묶는다. 대표 사진이 남길 사진이고 `distance`는 모두 0이다. 응답의 `group_id`가 새 묶음이다 | 대표가 `photo_ids`에 없으면 400, 없는 사진이면 404 `photo_not_found`, 휴지통에 있는 사진이면 409 `photo_trashed`와 `photo_ids` |
| `PATCH /similar-groups/:id` | `stacked: false`로 풀고 `true`로 다시 겹친다. `cover_photo_id`로 대표를 바꾼다. 남길 사진은 그대로다. 값이 바뀌면 묶음은 `manual`이 된다. 이미 그 값이면 `origin`은 그대로다 | 없는 묶음이면 404 `similar_group_not_found`와 `group_ids`, 대표가 그 묶음에 없으면 409 `not_in_group`, 휴지통에 있으면 409 `photo_trashed` |
| `POST /similar-groups/:id/members/remove` | 한 장을 뺀다. 묶음은 `manual`이 되어, 다시 계산해도 뺀 사진이 돌아오지 않는다 | 없는 묶음이면 404 `similar_group_not_found`, 그 묶음에 없는 사진이면 409 `not_in_group` |

응답은 네 요청 모두 같은 모양이다. 이 변경이 다룬 묶음 중 남은 것과 그 구성원 전부를 지금 값으로 준다. 앱은 이 묶음들의 행을 통째로 바꿔 끼우고, `removed_group_ids`의 묶음은 지운다. 다시 보낸 요청이면 `replayed: true`와 `undone`이 붙는다.

```json
{
  "change_id": "…",
  "group_id": "…",
  "similar_groups": [{ "id": "…", "stacked": true, "cover_photo_id": "photo-01", "origin": "manual" }],
  "similar_members": [{ "group_id": "…", "photo_id": "photo-01", "distance": 0, "keep": true }],
  "removed_group_ids": []
}
```

`group_id`는 직접 묶기에만, `skipped_photo_ids`는 폰이 올린 요청에만 있다.

되돌리면 그 변경이 다룬 묶음과 구성원을 바꾸기 전 값으로 돌려놓는다. 직접 묶기를 되돌리면 새 묶음은 없어지고 빠졌던 사진이 원래 묶음에 같은 거리와 남길 사진 표시로 돌아온다. 응답은 `{change_id, changed_count: 0, photos: []}`라서 앱은 `GET /similar-groups`, `/similar-members`를 다시 받는다. 그 뒤에 다른 변경이나 다시 계산, 휴지통 비우기가 그 묶음이나 사진을 바꿨으면 되돌리지 않고 409 `changed_later`와 바뀐 묶음의 사진 `photo_ids`를 준다. 나중 변경을 덮거나 완전히 지운 사진을 다시 넣지 않으려는 것이다.

> 묶음을 없앤 뒤에도 그 묶음을 다시 추천 안 함으로 한 줄(`dismissed_suggestions`)은 남는다. `GET /cleanup/dismissed`는 없는 묶음의 줄을 주지 않고, 되돌려 묶음이 돌아오면 다시 추천 안 함도 함께 돌아온다.

### 응답을 못 받았을 때

앱은 변경을 보내기 전에 UUID를 하나 만들어 `change_id`로 넣고, 응답을 받을 때까지 요청 본문과 함께 저장해 둔다. 응답을 못 받으면 **같은 `change_id`와 같은 내용으로 다시 보낸다.** 서버가 이미 저장했으면 다시 바꾸지 않고, 저장하지 못했으면 이번에 바꾼다.

`change_id`를 받는 요청은 `PATCH /photos`, `POST /photos/trash`, `/photos/restore`, `/photos/live-off`, `/photos/live-on`, `PATCH /photo-tags`, 메모와 링크의 추가, 수정, `/remove`, `POST /faces`, `POST /faces/name`, `POST /faces/unname`, `POST /people/:id/merge`, `POST /temporary-tags/remove`, 비슷한 사진 묶음을 쓰는 네 요청(`POST /similar-groups`, `/similar-groups/manual`, `PATCH /similar-groups/:id`, `POST /similar-groups/:id/members/remove`), 폴더를 지우고 버리고 복구하는 세 요청(`POST /folders/:id/remove`, `/trash`, `/restore`), 블로그 글 주소(`PATCH /folders/:id/blog_url`)다. 보내지 않으면 서버가 만들지만, 그때 응답을 못 받으면 되돌릴 id를 알 수 없다. `POST /faces`부터 뒤의 요청은 보내지 않으면 400 `invalid_body`다.

이미 끝난 요청이면 처음과 같은 `change_id`, `changed_count`에 두 값을 더해 200으로 답한다.

```json
{ "change_id": "0b9f...", "changed_count": 1, "replayed": true, "undone": false, "photos": ["..."] }
```

| 다시 보낸 요청의 답 | 뜻 | 앱이 할 일 |
| --- | --- | --- |
| 200, `replayed` 없음 | 이번에 바꿨다 | 평소처럼 반영한다 |
| 200, `replayed: true` | 전에 바꿨고 이번에는 아무것도 쓰지 않았다 | 평소처럼 반영한다 |
| 200, `replayed: true`, `undone: true` | 바꾼 뒤에 되돌려졌다 | 응답의 값을 반영하고 되돌리기 버튼은 보여주지 않는다 |
| 409 `change_id_reused` | 같은 id로 다른 내용을 보냈다. 앱의 버그다 | 새 id를 만들기 전에 전체를 다시 받아 무엇이 저장됐는지 본다 |
| 그 밖의 4xx | 바꾸지 않았고 id도 쓰지 않은 것으로 남는다 | 고쳐서 같은 id로 보내도 된다 |
| 409 `write_conflict` | 인물이나 묶음 기록을 쓰는 순간 다른 쓰기와 세 번 겹쳐 아무것도 바꾸지 않았다 | 잠시 뒤 같은 id와 같은 내용으로 다시 보낸다 |
| 5xx, 또는 응답 없음 | 저장됐는지 모른다 | 같은 id와 같은 내용으로 다시 보낸다 |

- 다시 온 요청에 주는 사진, 메모, 링크, 태그는 처음 바꾼 값이 아니라 **지금 값**이다. 그 사이에 또 바뀌었어도 나중 값을 덮지 않는다. 완전히 지운 사진은 빠진다.
- 사진을 완전히 지웠거나 지운 하루 메모의 글을 없앤 뒤에는 기록에 메모 글이 없어서, 글만 다른 메모 요청이 같은 id로 와도 `change_id_reused`로 가려내지 못한다. 이때도 아무것도 쓰지 않는다.
- 앞 요청의 답을 받기 전에는 같은 사진의 다음 변경을 보내지 않는다. 앞 요청이 서버에 닿지도 못했으면 다시 보낸 때가 처음이라, 그 사이에 보낸 변경을 덮는다.
- 되돌리기도 앞 요청의 답을 받은 뒤에 보낸다. 사용자가 바로 되돌리려 해도 같은 요청을 먼저 다시 보내 `changed_count`를 확인한다.
- 처음에 바뀐 것이 없었으면 다시 보내도 `change_id`가 `null`이고 `changed_count`가 0이다. 이 id를 되돌리면 404 `change_not_found`다.
- 사진과 태그의 순서나 JSON 키의 순서만 다르면 같은 내용으로 본다. `confirmed_count`까지 같아야 한다. id는 대소문자를 가리지 않고, 응답에는 소문자로 준다.
- 바뀐 것이 없는 요청도 `change_id`를 보냈으면 다시 왔을 때 알아보게 기록을 남겨서 `revision`이 달라진다.

`change_id`를 받지 않는 요청은 이렇게 한다.

| 요청 | 응답을 못 받았을 때 |
| --- | --- |
| `POST /changes/:id/undo` | 그대로 다시 보낸다. 409 `already_undone`이면 이미 되돌려졌으니 성공으로 보고 전체를 다시 받는다. 두 번 되돌려지지 않는다 |
| `POST /photos`, `POST /uploads` | 그대로 다시 보낸다. 같은 파일이면 있는 사진을 준다 |
| `POST /folders`, `POST /tags`, `POST /people` | 그대로 다시 보낸다. 409 `folder_name_taken`, `tag_name_taken`이면 그 이름이 이미 있는 것이니 목록에서 찾는다 |
| `PATCH /folders/:id`, `PATCH /people/:id`, `POST /people/hidden`, `POST /temporary-tags/keep`, `POST /cleanup/dismissed`, `/cleanup/dismissed/remove` | 그대로 다시 보낸다. 이미 그 상태면 바꾸지 않고 지금 값을 준다 |
| `POST /photos/purge` | 다시 보내기 전에 `GET /photos/trash`를 읽는다. 남은 사진은 아래 "휴지통 비우기"대로 한다 |
| `POST /photos/blur` | 그대로 다시 보낸다. 같은 값을 한 번 더 쓴다 |
| `POST /copy-pairs` | 그대로 다시 보낸다. 이미 있는 짝은 줄이 늘지 않는다 |

### 메모, 링크, 태그 바꾸기

응답은 `{change_id, changed_count}`에 바꾼 종류의 목록을 더한 것이다. 메모를 바꾸면 `memos`, 링크는 `links`, 태그는 `photo_tags`다. 목록에는 요청한 사진에 딸린 것이 모두 들어 있어서, 앱은 그 사진들의 것을 통째로 바꿔 끼우면 된다. 되돌리기의 응답에는 `photos`가 늘 있고, 되돌린 종류의 목록이 같은 이름으로 더해진다.

- 이미 그 상태면 기록하지 않는다. `changed_count`에서 빠지고, 바뀐 것이 하나도 없으면 `change_id`가 `null`이다. 되돌릴 때 확인할 장 수는 고른 장 수가 아니라 `changed_count`다. 메모 수정은 글이 같아도 고친 시각이 바뀌므로 늘 기록하고 `changed_count`가 1이다.
- 휴지통에 있는 사진의 것도 바꿀 수 있고, 지우는 중인 사진이 섞이면 409 `photo_purging`이다.
- 메모는 공백만 있으면 400 `memo_empty`, UTF-16으로 20,000을 넘으면 400 `memo_too_long`과 `max_length`다.
- 링크는 `http`와 `https` 주소만 받는다. 다른 형식, 아이디나 비밀번호가 든 주소, 2,048자를 넘는 주소는 400 `link_url_invalid`다. 한글과 공백 등은 %로 바꿔 저장하니 앱은 보낸 값이 아니라 응답의 `url`을 쓴다.
- 링크의 `app`은 앱이 정해서 보낸다. 서버는 주소로 내 앱인지 짐작하지 않는다.
- 태그 이름은 폴더 이름처럼 맞춰서 저장한다. 종류가 달라도 같은 이름이 있으면 409 `tag_name_taken`과 있는 `tag`를 준다. 사람과 반려동물의 이름과는 겹쳐도 된다. 비었거나 길면 `tag_name_empty`, `tag_name_too_long`이다.
- `PATCH /photo-tags`는 한 번에 태그 20개까지다. 없는 태그가 섞이면 404 `tag_not_found`와 `tag_ids`를 준다.

#### 하루 메모

`POST /memos`에 `photo_id` 대신 `day`를 보낸다. 둘 다 있거나 둘 다 없으면 400 `invalid_body`다. `day`는 `YYYY-MM-DD` 모양이고 실제로 있는 날짜여야 한다. `2026-02-30`은 400이다. 서버는 이 글자를 그대로 저장하고 시간대로 바꾸지 않으므로, 사용자가 고른 날은 앱이 정해서 보낸다. 사진이 없는 날에도 쓸 수 있다.

고치기, 지우기, 되돌리기, `change_id`로 다시 보내기는 사진 메모와 같다. 다른 것은 다음과 같다.

- 응답의 `memos`에는 그날의 메모가 모두 들어 있다. 사진 메모는 들어 있지 않다.
- 되돌리기 응답의 `photos`는 빈 배열이다.
- 되돌리지 못하면 사진 id 대신 날짜를 준다. 예: `{"error": "changed_later", "photo_ids": [], "day": "2026-10-02"}`
- 하루에 메모가 여러 개여도 서버는 막지 않는다. 사진 메모와 같다.
- 지운 지 30일이 넘어 변경 기록의 글까지 없앤 메모는 되돌릴 수 없다. 409 `memo_erased`와 `photo_ids: []`, `day`를 주고 아무것도 쓰지 않는다. 다시 시도해도 같으므로 앱은 되돌리기 버튼을 없앤다.

변경 기록에는 `photo_id` 컬럼에 사진 id 대신 `day:2026-10-02`를 적는다. 사진의 변경과 같은 테이블에 있어서 되돌리기와 `revision`이 같은 코드로 동작한다. 이 값은 응답에 나오지 않고, `photo_id`로 보내면 없는 사진이라 404다.

#### 변경 기록에 남는 글

메모와 링크의 바꾸기 전 글은 변경 기록(`photo_changes`)에 남는다. 사진을 완전히 지우면 그 사진의 기록에서 메모 글만 없앤다. 날짜, 링크, 태그 등 나머지 기록은 사진을 지운 뒤에도 남는다.

하루 메모에는 사진을 완전히 지우는 때가 없어서, 지운 지 30일이 넘으면 `src/jobs/eraseDayMemos.ts`가 그 메모의 모든 기록에서 글만 없앤다. 아래 "지운 하루 메모의 글 없애기"에 적었다.

에러는 `{"error": "photo_not_found", "photo_ids": [...]}`처럼 온다. 앱은 `error`로 구분한다.

## 정리 화면의 다시 추천 안 함

정리 화면에서 "다시 추천 안 함"을 누른 것은 인물 탭에서 숨긴 것과 같은 `dismissed_suggestions` 표에 `kind`만 달리해 남는다. 분류마다 따로 남아서, 큰 동영상에서 뺀 영상도 블로그 대기에는 나온다.

```json
{ "kind": "large_video", "target_id": "photo-40", "dismissed_at": "2026-12-21T00:00:00Z" }
{ "kind": "similar_group", "target_id": "group-1", "dismissed_at": "2026-12-21T00:00:00Z" }
```

| `kind` | `target_id` |
| --- | --- |
| `large_video`, `screenshot`, `blog_waiting`, `blurry` | 사진 id. 휴지통에 있는 사진도 된다 |
| `similar_group` | 비슷한 사진 묶음 id |
| `copy_pair` | 사본 짝의 이름. 두 사진 id를 빈칸으로 이은 것(`"photo-01 photo-02"`, 앞 id가 작다). `GET /copy-groups`가 짝마다 `target_id`로 준다 |

- 켜고 끄는 두 요청 모두 `{"dismissed_suggestion": 지금 줄 또는 null}`을 준다. 이미 그 상태면 아무것도 쓰지 않아 처음 시각이 그대로다.
- 바뀌었을 때만 `revision`이 달라진다. 인물 탭의 숨기기와 같은 기록(`person_changes`)을 남기고, `POST /changes/:id/undo`로는 되돌리지 않는다. 앱은 반대 요청을 보낸다.
- 없는 사진이면 404 `photo_not_found`, 없는 묶음이면 404 `similar_group_not_found`(`group_ids`), 없는 짝이거나 짝의 사진을 완전히 지웠으면 404 `copy_pair_not_found`(`target_ids`)이고 아무것도 쓰지 않는다. 되돌릴 때도 같다.
- `large_video`, `screenshot`, `blog_waiting`, `blurry`는 앱만 쓰는 값이다. 서버는 그 사진이 정말 큰 동영상이나 스크린샷, 블로그 대기 사진, 흐린 사진인지 확인하지 않고 사진이 있는지만 본다.
- `copy_pair`(사본 짝)도 앱보다 먼저 더했다. 옛 앱은 이 줄을 건너뛴다.
- `blurry`(흐린 사진)는 앱보다 먼저 더했고, 지금은 앱도 쓴다(#17). 앱은 모르는 `kind`의 줄을 건너뛰고 나머지를 읽어서, 서버가 분류를 먼저 더해도 목록 읽기가 깨지지 않는다.
- `hidden_person`, `hidden_face`는 400 `invalid_body`다. 인물 탭의 것은 `/people/hidden`으로만 바꾼다.
- 휴지통 비우기가 사진을 지우면 그 사진의 줄과, 사진이 하나도 남지 않아 없어진 묶음의 줄도 함께 없앤다. 그래도 목록은 가리키는 것이 없는 줄을 주지 않는다.

## 흐림 점수

폰이 512px 썸네일로 잰 선명도를 `photos.blur_score`에 둔다. 정리 화면이 이 값으로 흐린 사진을 고른다(#17).

```json
{ "photos": [{ "id": "photo-01", "blur_score": 12.5 }] }
```

- 0 이상의 숫자다. 클수록 선명하고, 어디부터 흐린지는 앱이 정한다. 아직 재지 않은 사진은 목록에서 `null`이다.
- 이미 있으면 덮어쓴다. 재는 방법이 바뀌면 앱이 다시 재서 보낸다. 같은 값이면 쓰지 않는다.
- 응답은 보낸 사진의 지금 값 `{"photos": [{id, blur_score}]}`다. 같은 값이라 쓰지 않은 사진도 들어 있다. 순서는 보낸 순서와 다를 수 있다.
- 휴지통에 있는 사진에도 쓴다. 되살리면 다시 재지 않아도 정리 화면에 나온다.
- 없는 사진이 섞이면 404 `photo_not_found`와 그 `photo_ids`를 주고 아무것도 쓰지 않는다. 앱은 그 사진을 빼고 다시 보낸다.
- 한 번에 5,000장까지다. 같은 사진이 두 번 있거나 음수면 400 `invalid_body`다.
- 사진에서 계산한 값이라 사용자의 변경으로 보지 않는다. `photo_changes`에 남지 않아 되돌릴 수 없고, 사진 정보를 되돌려도 점수는 그대로다. 장 수 확인도 받지 않는다.
- `revision`을 바꾸지 않는다(아래 "목록끼리 시점 맞추기").

## 사본 짝

메신저로 받거나 다시 저장해 찍은 날이 달라진 똑같은 사진을 폰이 찾아 두 장씩 짝으로 올린다(`copy_pairs`, 0019). 비슷한 사진 묶음은 30분 안에 찍은 사진끼리만 견줘서 이런 사진을 묶지 못한다. 정리 탭에서만 보이고, 지울지는 소유자가 고른다. 서버는 아무것도 지우지 않는다.

```json
POST /copy-pairs
{ "method": 1, "pairs": [{ "photo_ids": ["photo-02", "photo-01"], "distance": 0.12 }] }
→ { "written": 1, "skipped_photo_ids": [] }

GET /copy-groups?min_method=1
→ { "groups": [{ "photo_ids": ["photo-01", "photo-02", "photo-03"],
                 "pairs": [{ "photo_a": "photo-01", "photo_b": "photo-02", "method": 1, "distance": 0.12, "target_id": "photo-01 photo-02" },
                           { "photo_a": "photo-02", "photo_b": "photo-03", "method": 1, "distance": 0.15, "target_id": "photo-02 photo-03" }] }],
    "truncated": false }
```

- **묶음이 아니라 짝으로 받는다.** 날짜와 상관없이 떨어진 두 장이라 덩어리가 없다. 이미 있는 짝은 더하거나 고치기만 해서, 나눠 보내거나 다시 보내도 결과가 같다. 번호와 거리가 같은 짝은 쓰지 않아 응답의 `written`에 세지 않는다. 한 번에 1,000쌍까지다. 사본이 n장이면 짝이 n(n-1)/2개라 폰이 나눠 보낸다.
- **여러 장은 읽을 때 잇는다.** A와 B, B와 C가 짝이면 A와 C가 짝이 아니어도 한 묶음이다. 사본의 사본은 크기를 두 번 바꿔 A와 C의 거리가 기준을 넘을 수 있는데, 짝만 보이면 같은 사진이 두 묶음에 나뉘어 나온다. 어느 두 장이 직접 닮았는지는 `pairs`로 안다.
- **`method`는 찾는 방법과 기준값의 번호다.** 같은 짝은 번호가 같거나 새로울 때만 고친다. 방법을 바꾸면 새 번호로 모두 다시 올린 뒤 `min_method`를 올려 읽는다. 새 번호가 찾지 못한 옛 짝은 그때부터 보이지 않는다. 다 올리기 전에는 옛 번호까지 읽어 묶음이 반쯤 비지 않는다.
- **보이지 않는 짝**: 휴지통이나 완전히 지운 사진의 짝, 다시 추천 안 함으로 한 짝, RAW와 JPEG처럼 `bundle_id`가 같은 짝, 이미 같은 비슷한 사진 묶음에 든 짝(자동이든 직접이든 풀었든). 마지막은 그 묶음에서 두 장을 이미 함께 보여서다. 짝의 줄은 남아서 복구하거나 묶음에서 빼면 다시 보인다.
- 한 사진이 비슷한 사진 묶음과 사본 묶음에 함께 들 수 있다. 사본 묶음은 그리드에서 한 칸으로 접지 않는다. 날짜가 다른 사진이 그리드에서 사라져 보이면 안 되어서다.
- 없는 사진(완전히 지운 사진)이 든 짝은 건너뛰고 `skipped_photo_ids`로 알린다. 휴지통에 있는 사진의 짝은 받아 둔다.
- 폰이 계산한 값이고 사진의 값을 바꾸지 않아, 장 수를 확인받지 않고 변경 기록도 남기지 않는다. 다시 계산할 수 있는 값이라 흐림 점수와 같다. `revision`과 `/sync`에 들지 않고, 앱은 정리 탭을 열 때 `GET /copy-groups`를 읽는다.
- 다시 추천 안 함은 `POST /cleanup/dismissed`에 `{kind: "copy_pair", target_id}`로 짝마다 보낸다. 짝의 이름은 두 사진만으로 정해져서, 다시 찾거나 번호가 바뀌어도 거절한 짝이 되살아나지 않는다. 묶음 전체를 거절하면 그 묶음의 `pairs`를 모두 보낸다.
- 한 번에 5,000쌍까지 잇고, 넘으면 오래된 짝부터 5,000쌍만 잇고 `truncated`가 true다. 1만 6천 장에서 사본은 수백 쌍 안쪽으로 어림했다. 5,000쌍을 다 채우면 응답이 1.35~1.67MB다(사진 id가 UUID).
- 잘렸을 때 5,001번째부터의 짝으로 더 이어지는 묶음은 응답에서 뺀다. 반쪽만 보이면 같은 사진이 다음에 읽을 때 다른 묶음으로 나뉘어 나온다. 보인 묶음을 정리하면 다음에 읽을 때 빠진 묶음이 들어온다. 한 묶음이 5,000쌍을 넘으면(같은 사진이 100장 넘게 서로 짝) 그 묶음은 보이지 않는다.
- `method`와 `min_method`는 1부터 999,999,999까지다. 올린 번호로 늘 읽을 수 있게 같은 범위를 받는다. `min_method`가 없거나 이 범위의 정수가 아니면 400 `invalid_query`다. 같은 사진끼리, 같은 짝이 두 번, 1,000쌍 넘게, 음수 거리, 범위 밖 번호면 400 `invalid_body`다.

> **완전히 지운 사진의 짝은 줄이 남는다.** `copy_pairs`는 `photos`를 외래 키로 묶지 않았다. D1은 외래 키를 지켜서, 묶으면 휴지통 비우기(`jobs/purgeTrash.ts`)가 사진 줄을 없앨 때 이 표에 막힌다. `ON DELETE CASCADE`나 옛 짝을 치우는 문장은 표에서 줄을 없애는 SQL을 정해진 파일에만 두는 규칙(`test/safety.test.ts`)에 걸린다. 그래서 지운 사진의 짝과 옛 번호의 짝은 읽을 때 거른다.

## 인물

사람과 반려동물은 `kind`가 `person`, `pet`인 태그다. 사진에 붙은 것은 다른 태그처럼 `/photo-tags`에 있고, 얼굴은 `/faces`, 인물 탭에서 숨긴 것은 `/people/hidden`에 있다.

```json
{ "id": "face-a-1", "photo_id": "photo-28", "tag_id": null, "bbox": { "x": 0.3, "y": 0.2, "width": 0.2, "height": 0.2 }, "embedding": [0.9, 0.1, 0] }
{ "kind": "hidden_face", "target_id": "face-a-1", "dismissed_at": "2026-12-21T00:00:00Z" }
```

`embedding`은 DB에 JSON 배열 글자로 저장된 것을 풀어서 준다(`POST /faces`가 이렇게 저장한다). 벡터를 만드는 모델이 없을 때 올린 얼굴은 빈 배열 `[]`이다. JSON 배열 글자가 아닌 값(BLOB, 깨진 글자, 배열이 아닌 JSON)이 있으면 목록은 그대로 주고 그 얼굴의 `embedding`만 `null`로 준다. 얼굴을 빼지 않는 것은 숨긴 얼굴(`hidden_face`)과 이름 붙이기가 그 얼굴 id를 가리키기 때문이다. 앱은 `null`이면 그 얼굴을 비슷한 얼굴 찾기에서 뺀다.

벡터는 얼굴 하나에 3.8KB쯤이라 얼굴 목록 바이트의 대부분이다. 한 번 올라가면 빈 `[]`을 채우는 것 말고는 바뀌지 않아서, 목록에서 빼고 따로 한 번만 받을 수 있다(docs/CACHING.md 5-2 "얼굴 벡터").

- `GET /faces?embedding=0`은 `embedding` 대신 `has_embedding`(벡터가 들어 있는지)을 준다. `embedding`이 빈 배열이거나 `null`인 얼굴은 false다. `GET /sync`의 얼굴과 모양이 같다. 나머지 칸과 순서는 벡터를 넣은 목록과 같아서 두 목록의 `cursor`를 서로 이어 쓸 수 있다. 값이 없거나 `1`이면 지금처럼 벡터를 넣고, 다른 값이면 400 `invalid_query`다.
- `POST /faces/embeddings {ids}`는 얼굴 id로 벡터만 준다. 답은 `{items: [{id, embedding}], missing: [id]}`이고 `items`는 요청의 순서, `embedding`은 `GET /faces`와 같다. 없는 id(사진을 완전히 지워 얼굴도 없어진 것)는 `missing`에 담고 200으로 준다. id는 1~1,000개이고 같은 id가 두 번 있으면 400 `invalid_body`다. 바꾸는 것은 없지만 id가 주소에 다 들어가지 않아 POST다. 그래서 웹 세션은 다른 쓰기처럼 `Origin`이 웹 뷰어와 같아야 한다.

```json
{ "id": "face-a-1", "photo_id": "photo-28", "tag_id": null, "bbox": { "x": 0.3, "y": 0.2, "width": 0.2, "height": 0.2 }, "has_embedding": true }
{ "items": [{ "id": "face-a-1", "embedding": [0.2, 0.1, 0.9] }], "missing": ["face-gone"] }
```

### 얼굴 올리기

`POST /faces`는 폰이 사진에서 찾은 얼굴을 더한다. 얼굴 찾기와 벡터 계산은 폰이 하고 서버는 저장만 한다. 이름(`tag_id`)은 비어 있고, 이름은 `POST /faces/name`으로 붙인다.

```json
{
  "change_id": "…",
  "faces": [{ "id": "face-photo-01-0", "photo_id": "photo-01", "bbox": { "x": 0.25, "y": 0.1, "width": 0.2, "height": 0.3 }, "embedding": [] }]
}
```

- `id`는 앱이 정한다. 같은 사진을 다시 계산해도 같은 얼굴에 같은 id가 나오게 정해야 얼굴이 늘지 않는다.
- **이미 있는 id는 건너뛰고 덮어쓰지 않는다.** 이름을 붙인 얼굴의 위치나 벡터가 나중 계산으로 몰래 바뀌지 않게 하려는 것이다.
- **예외는 벡터가 빈(`[]`) 얼굴 하나다.** 모델 없이 올라간 얼굴에 같은 id로 벡터를 보내면 벡터만 채운다. 이름(`tag_id`), 숨김, 위치, 사진은 그대로다. 새 id로 올리면 같은 얼굴이 두 줄이 되고 이름과 숨김이 옛 줄에 남아서다. 장소 이름 채우기처럼 빈 칸에만 쓰고, 이미 찬 벡터는 덮지 않는다.
  - 같은 사진이고 저장된 위치와 겹치는 정도(IoU, 겹친 넓이 / 합친 넓이)가 0.5 이상일 때만 채운다. 얼굴 크기에 비례해서, 썸네일이나 Vision 개정 차이로 가장자리가 조금 움직인 큰 얼굴도 채운다. 얼굴 id는 사진 안의 순번이라, 다시 찾아 얼굴 수가 바뀌면 같은 id가 옆 얼굴을 가리킬 수 있다. 그 벡터가 이름 붙은 얼굴에 들어가면 다른 사람으로 묶인다. 위치는 처음 것을 둔다.
  - 사진이 다르면 지금처럼 `skipped`, 위치가 다르거나 저장된 위치에 값이 빠졌거나 이상하면 `mismatched`로 알리고 채우지 않는다. 둘 다 비었거나 이미 찬 벡터면 다시 보낸 것으로 보고 아무 데도 넣지 않는다.
- `bbox`는 사진 안의 비율(0~1)이고 원점은 왼쪽 위다. Vision의 왼쪽 아래 원점과 사진 밖으로 나간 부분은 앱이 바꾸고 잘라서 보낸다. `width`, `height`는 0보다 크고, `x + width`, `y + height`가 1을 넘으면 400이다.
- `embedding`은 숫자 배열이고 512개까지다. 모델이 없으면 `[]`이다.
- 한 번에 100개까지다. 둘을 다 채워도 본문 한도(1.9MB) 안에 든다(가장 긴 숫자로 채워 1.3MB). **앱은 개수가 아니라 바이트로 나눠 보낸다.** 개수만 세면 벡터가 길어졌을 때 413 `body_too_large`를 받는다.
- 휴지통에 있는 사진에도 더한다. 복구하면 인물 탭에 다시 나와야 한다. 없는 사진(완전히 지운 사진 포함)이 하나라도 있으면 404 `photo_not_found`, 지우는 중인 사진이면 409 `photo_purging`이고 아무것도 더하지 않는다.
- 폰이 계산한 값이고 사진의 값은 바꾸지 않아 더하기도 채우기도 장 수를 확인받지 않는다(`confirmed_count` 없음, AGENTS.md 0-6의 예외).

응답의 `added`는 이번 요청이 더한 얼굴, `filled`는 빈 벡터를 채운 얼굴의 지금 값이고 둘 다 `GET /faces`와 모양이 같다. 채운 수는 `filled`의 길이다. `mismatched`는 같은 사진의 빈 벡터 얼굴인데 위치가 달라(겹침 0.5 미만이거나 저장된 위치가 이상해) 채우지 않은 id다. 앱은 다시 올리지 말고 로그를 남긴다. `skipped`는 **다른 사진의 얼굴이 이미 쓰는 id**라 건너뛴 id다. 앱이 id를 겹치게 만들었다는 뜻이라 앱은 그 얼굴을 다시 올리지 말고 id 규칙을 고쳐야 한다. 같은 사진에 이미 있는 id는 다시 계산해서 보낸 것이라 채운 것이 아니면 어느 목록에도 없다. 다시 보낸 요청이면 다른 변경처럼 `replayed: true`와 `undone: false`가 붙는다.

```json
{ "change_id": "…", "added": [{ "id": "face-photo-01-0", "photo_id": "photo-01", "tag_id": null, "bbox": { "x": 0.25, "y": 0.1, "width": 0.2, "height": 0.3 }, "embedding": [] }], "filled": [], "skipped": [], "mismatched": [] }
```

기록은 `person_changes`에 `detect`로 한 줄 남아 `revision`이 바뀐다. 채운 얼굴은 기록의 `filled`에 id만 남고 벡터는 두지 않는다. 다 건너뛰어 더하거나 채운 얼굴이 없어도 남는다. 되돌리지 않는다(`POST /changes/:id/undo`는 404 `change_not_found`). 사진을 완전히 지우면 그 사진의 얼굴도 함께 지워진다(`jobs/purgeTrash.ts`).

### 이름

사람끼리, 반려동물끼리는 같은 이름을 하나만 쓴다. 사람과 반려동물, 다른 태그와는 겹쳐도 된다. 이름은 폴더 이름처럼 맞춰서 저장하고, 비었거나 길면 `tag_name_empty`, `tag_name_too_long`이다.

새 이름을 쓰는 요청(`POST /people`, `PATCH /people/:id`, 새 이름의 `POST /faces/name`)이 같은 종류의 다른 사람이 쓰는 이름이면 아무것도 바꾸지 않고 409 `tag_name_taken`과 그 사람을 `tag`로 준다. 앱은 그 사람의 얼굴과 장 수를 보여주고 같은 사람인지 묻는다.

| 사용자가 고른 것 | 앱이 보낼 요청 |
| --- | --- |
| 같은 사람, 얼굴에 이름을 붙이던 중 | `POST /faces/name`에 `name` 대신 `tag_id` |
| 같은 사람, 이름을 바꾸던 중 | `POST /people/:id/merge`의 `into`에 그 사람 |
| 같은 반려동물, 반려동물을 더하던 중 | 보내지 않는다. 더할 것이 없다 |
| 다른 사람 | "이나무(2)"처럼 번호를 붙인 이름을 채워 주고, 사용자가 고친 이름으로 다시 보낸다 |

번호는 서버가 정하지 않는다. 앱이 이미 받아 둔 태그 목록으로 (2)가 있으면 (3)을 고르고, 그 이름도 그사이에 생겼으면 409를 또 받아 다시 묻는다.

### 얼굴에 이름 붙이기

`POST /faces/name`은 이름 없는 얼굴에 새 이름(`name`)이나 이미 있는 사람(`tag_id`)을 붙이고, 그 얼굴이 나온 사진 모두에 그 사람을 붙인다. 휴지통에 있는 사진도 붙인다. 새 이름의 사람은 임시가 아니다(`fixed`). 반려동물은 얼굴로 붙이지 않는다.

```json
{ "change_id": "…", "face_ids": ["face-a-1", "face-a-2"], "name": "이나무", "confirmed_count": 2 }
```

`confirmed_count`는 얼굴이 나온 사진의 장 수이고 한 장이어도 보낸다. 응답은 이렇다.

```json
{
  "change_id": "…", "changed_count": 1,
  "tag": { "id": "…", "kind": "person", "name": "이나무", "status": "fixed" },
  "face_ids": ["face-a-1", "face-a-2"],
  "photo_ids": ["photo-29"],
  "merged": null, "merged_was_hidden": false,
  "photo_tags": ["…"]
}
```

`photo_ids`는 태그가 새로 붙은 사진이다. 이미 그 사람이 붙어 있던 사진은 빠지고, 되돌려도 그 태그는 남는다. 되돌릴 때 확인할 장 수는 `changed_count`다. 모든 사진에 이미 붙어 있어 `changed_count`가 0이어도 얼굴은 바뀌었으므로 `change_id`가 있고 되돌릴 수 있다. `photo_tags`는 얼굴이 나온 사진 모두에 붙은 태그다.

되돌리면 얼굴은 다시 이름이 없어지고 붙인 태그가 떨어진다. 이때 만든 이름은 그 뒤에 다른 사진이나 얼굴에 쓰지 않았으면 함께 없어진다.

### 얼굴에서 이름 떼기

`POST /faces/unname`은 잘못 붙인 이름을 뗀다("이 사람이 아니에요"). 고른 얼굴은 모두 지금 `tag_id`의 얼굴이어야 하고, 이름 없는 얼굴로 돌아간다. 휴지통에 있는 사진의 얼굴도 뗀다.

```json
{ "change_id": "…", "face_ids": ["face-mom-1", "face-mom-2"], "tag_id": "tag-mom", "confirmed_count": 2 }
```

`confirmed_count`는 이름 붙이기처럼 얼굴이 나온 사진의 장 수이고 한 장이어도 보낸다. 사진의 태그는 떼고 나서 그 사람의 얼굴이 하나도 남지 않는 사진에서만 뗀다. 같은 사진에 그 사람의 다른 얼굴이 남아 있으면 태그도 남는다.

사진에 붙은 태그는 얼굴과 함께 붙었는지 손으로 붙였는지 남기지 않는다(`photo_tags`에 출처 칸이 없다). 그래서 얼굴이 남지 않는 사진이면 손으로 붙인 그 사람의 태그도 떨어진다. 되돌리면 돌아온다. 얼굴이 없는 사진의 태그는 건드리지 않는다.

그 사람의 얼굴이 하나도 남지 않아도 사람과 이름은 저절로 지우지 않는다.

응답은 이름 붙이기와 같은 모양이다. `photo_ids`와 `changed_count`는 태그가 떨어진 사진이고, 되돌릴 때 확인할 장 수다. 태그가 떨어진 사진이 없어도 얼굴은 바뀌었으므로 `change_id`가 있고 되돌릴 수 있다.

되돌리면 얼굴에 다시 그 이름이 붙고 뗀 태그가 돌아온다. 그 뒤에 그 얼굴에 다른 이름을 붙였거나, 그 사진에 그 사람을 손으로 다시 붙였거나, 그 사람이 합치기로 없어졌으면 409 `changed_later`로 되돌리지 않는다.

### 합치기

`POST /people/:id/merge`는 종류가 같은 두 사람을 합친다. `:id`의 사진과 얼굴은 모두 `into`의 것이 되고 `:id`는 없어진다. 휴지통에 있는 사진도 옮긴다. 옮기는 것은 `:id`의 태그가 붙은 사진이라, 얼굴은 있는데 그 사람의 태그를 뗀 사진에는 합친 뒤에도 `into`의 태그가 붙지 않는다(얼굴만 `into`로 간다). `confirmed_count`는 `:id`가 붙은 사진의 장 수이고, 0장이어도 0을 보낸다. 응답은 이름 붙이기와 같은 모양이고 `merged`에 없어진 사람, `merged_was_hidden`에 그 사람을 숨겼었는지가 온다.

되돌리면 없어진 사람이 같은 id와 이름으로 돌아오고, 얼굴과 사진도 합치기 전으로 돌아간다. 두 사람이 함께 나온 사진에는 둘 다 다시 붙는다. 숨겼던 사람이면 다시 숨는다. 없어졌다 돌아온 사람은 `/tags`의 맨 뒤에 온다.

### 되돌리지 않는 때

이름 붙이기, 이름 떼기, 합치기는 `POST /changes/:id/undo`로 되돌린다. 사진의 되돌리기 규칙에 더해 이 둘을 본다.

| 거절 | 언제 |
| --- | --- |
| 409 `changed_later`, `photo_ids` | 그 뒤에 얼굴이 다른 사람에게 갔다(그 얼굴의 사진). 되돌리면 그 사람의 얼굴을 가져온다. 이름 떼기는 그 사람이 합치기로 없어졌을 때도다 |
| 409 `tag_name_taken`, `tag` | 되살릴 사람의 이름을 그 뒤에 같은 종류의 다른 사람이 쓴다 |

확인하는 순서는 `already_undone`, `changed_later`, `photo_purging`, `confirmation_required`, `tag_name_taken`이다. 사진째 완전히 지운 얼굴은 돌려놓을 것이 없어서 보지 않는다. 그 사진은 사진의 기록이 `changed_later`로 알린다.

### 그 밖의 거절

| 거절 | 언제 |
| --- | --- |
| 409 `faces_changed`, `face_ids` | 이름을 붙이거나 숨길 얼굴이 없어졌거나 이미 이름이 붙었다. 이름을 뗄 얼굴이 없어졌거나 그 사람의 얼굴이 아니다 |
| 404 `tag_not_found`, `tag_ids` | 사람이나 반려동물이 아니거나 없다 |
| 400 `invalid_body` | 반려동물에 얼굴을 붙이거나, 자기 자신이나 종류가 다른 사람과 합친다 |
| 409 `confirmation_required`, `target_count` | 장 수가 없거나 다르다 |

### 이름 바꾸기와 숨기기

`PATCH /people/:id`는 이름만 바꾸고 바꾼 사람을 준다. 같은 이름이면 그대로 준다. `POST /people/hidden`은 사람(`hidden_person`, 사람이나 반려동물의 태그 id)이나 이름 없는 얼굴(`hidden_face`, 얼굴 id)을 숨기거나(`hidden: true`) 다시 보이게 한다. 사진과 태그는 그대로다. 이미 그 상태인 것은 건너뛰어서 숨긴 시각이 바뀌지 않는다. 응답은 요청한 것 중 지금 숨겨진 것이다(`{"dismissed_suggestions": [...]}`). 하나라도 아닌 id가 섞이면 아무것도 바꾸지 않는다. 숨길 때는 이름 없는 얼굴만 받고, 다시 보이게 할 때는 숨긴 뒤에 이름을 붙인 얼굴도 받는다.

둘 다 `change_id`가 없고 `/changes/:id/undo`로 되돌리지 않는다. 앱이 반대로 한 번 더 보낸다.

### 기록

사진에 붙은 태그는 다른 변경처럼 `photo_changes`에, 사람과 얼굴과 숨긴 기록은 `person_changes`에 같은 `change_id`로 남는다. 둘은 한 트랜잭션에서 쓰고, `person_changes`를 남기지 못하면 사진도 바뀌지 않는다. 이름 바꾸기와 숨기기도 `revision`이 바뀌도록 한 줄씩 남는다.

사진을 완전히 지우면 그 사진의 얼굴과, 그 얼굴을 숨긴 기록도 지운다.

## 임시 태그

정리 화면은 만든 지 30일이 지났는데 아직 임시이고 5장 미만에 붙은 태그를 모아 지울지 묻는다. 남기기를 누르면 고정 태그가 되어 다시 묻지 않는다. 화면이 거른 조건을 서버도 쓰는 순간에 다시 보고, 맞지 않는 태그가 하나라도 섞이면 아무것도 바꾸지 않는다.

| 조건 | 뜻 |
| --- | --- |
| `kind`가 `topic`, `occasion`, `mood` | 사람과 반려동물은 대상이 아니다 |
| `status`가 `temporary` | 남기기로 한 태그는 다시 묻지 않는다 |
| `created_at`이 있다 | 이 칸을 더하기 전부터 있던 태그는 언제 만들었는지 몰라서 묻지 않는다. 앱의 `Tag.needsCleanup`과 같다 |
| 만든 지 30일이 **넘었다** | 정확히 30일(2,592,000초)이면 아직이다. UTC 초로 바꿔 빼므로 시간대와 상관없다 |
| 붙은 사진이 5장 미만 | 휴지통에 있는 사진도 센다. 지우면 그 사진에서도 떨어지기 때문이다 |

`created_at`은 `POST /tags`가 서버 시각으로 채운다. 사람과 반려동물은 대상이 아니라 비워 둔다.

### 남기기

`POST /temporary-tags/keep`은 `tag_ids`의 임시 태그를 `fixed`로 바꾸고 그 태그들을 `{"tags": [...]}`로 준다. 만든 날은 그대로다. 이미 고정인 태그는 건너뛰므로 다시 보내도 된다. `change_id`가 없고 되돌리지 않는다.

### 지우기

사용자가 확인한 태그와 그때 그 태그가 붙어 있던 사진(휴지통 사진 포함)을 보낸다. `confirmed_count`는 그 사진을 한 번씩 센 장 수이고, 0장이어도 보낸다.

```json
{ "change_id": "…", "tags": [{ "id": "tag-wave", "photo_ids": ["photo-51", "photo-54"] }], "confirmed_count": 2 }
```

태그를 없애고 붙어 있던 사진 모두에서 뗀다. 사진은 지우지도 옮기지도 않는다. 응답은 이렇다.

```json
{
  "change_id": "…", "changed_count": 2,
  "tags": [{ "id": "tag-wave", "kind": "topic", "name": "파도", "status": "temporary", "created_at": "2026-10-01T03:00:00Z" }],
  "photo_ids": ["photo-51", "photo-54"],
  "photo_tags": ["…"]
}
```

`tags`는 지우기 전의 값, `photo_ids`는 태그가 떨어진 사진, `photo_tags`는 그 사진들에 남은 태그다. 다시 보낸 요청에는 `replayed`, `undone`이 더해진다.

되돌리면 태그가 같은 id, 이름, 상태, 만든 날로 돌아오고 원래 사진에 다시 붙는다. 확인할 장 수는 `changed_count`다. 그사이에 `topic`, `occasion`, `mood` 중 어느 것이든 같은 이름의 태그를 만들었으면 되돌리지 않고 409 `tag_name_taken`과 그 `tag`를 준다. 사람과 반려동물의 이름과는 겹쳐도 된다.

| 거절 | 언제 |
| --- | --- |
| 404 `tag_not_found`, `tag_ids` | 없는 태그가 섞였다 |
| 400 `invalid_body` | 사람이나 반려동물이 섞였거나, 같은 태그나 같은 사진을 두 번 보냈다 |
| 409 `tags_changed`, `tag_ids` | 확인한 뒤 그 태그가 다른 사진에 붙었거나 떨어졌다. 지우기만 본다 |
| 409 `not_cleanup_target`, `tag_ids` | 위의 조건에 맞지 않는다. 남기기에서는 임시 태그만 본다 |
| 409 `confirmation_required`, `target_count` | 장 수가 없거나 다르다. 지우기만 본다 |
| 409 `photo_purging`, `photo_ids` | 태그가 붙은 사진 중 지우는 중인 것이 있다. 지우기만 본다 |

확인하는 순서는 표의 위에서 아래다. 거절하면 아무것도 바꾸지 않는다. 거절한 요청은 기록하지 않아서 고친 뒤 같은 `change_id`로 다시 보내도 된다.

지운 뒤에 태그가 붙어 있던 휴지통 사진을 비우기 시작했으면 그 지우기는 되돌릴 수 없다. 되돌리기가 409 `photo_purging`과 그 사진의 `photo_ids`를 주고 아무것도 바꾸지 않는다. 다 지워진 뒤에는 사진이 없어서 409 `changed_later`다.

### 기록

남기기와 지우기는 인물 탭과 같은 `person_changes`에 남는다(`keep`, `remove_tags`). 사람이 아닌 태그지만 없앤 태그를 되살리는 방법과 `revision`을 바꾸는 방법이 같아서 표를 새로 만들지 않았다. 사진에서 뗀 것은 `photo_changes`에 같은 `change_id`로 남는다. 태그의 행을 지우는 SQL은 인물 탭의 것(`src/people.ts`)을 그대로 쓴다. 기록 속 태그가 이제 아무 사진과 얼굴에도 쓰이지 않을 때만 지운다.

## 나눠 받기

앱이 폰에 캐시하는 목록은 모두 같은 모양이고 한 번에 1,000개씩 준다. 사진에 붙은 태그만 5,000개씩이다. 휴지통 말고는 순서를 약속하지 않는다.

```json
{ "items": ["..."], "next_cursor": "12.0.3.0.0-1000-photos", "revision": "12.0.3.0.0" }
```

`next_cursor`가 `null`이 될 때까지 `?cursor=`에 그대로 넣어 다시 요청한다. 값의 모양은 바뀔 수 있으니 앱이 만들거나 저장해 두지 않는다.

| 받는 중에 일어난 일 | 결과 |
| --- | --- |
| 새 사진, 새 폴더, 새 태그가 생김 | 맨 뒤에 붙어서 이번에 같이 받는다. 마지막 장을 받은 뒤면 다음 번에 받는다 |
| 사진 수정, 휴지통, 복구, 메모와 링크와 태그 바꾸기, 인물 탭의 변경, 임시 태그 남기기와 지우기, 되돌리기, 완전히 지우기 | 409 `list_changed`. 받은 것을 버리고 `cursor` 없이 처음부터 다시 받는다 |
| 모양이 틀리거나 다른 목록(다른 폴더 포함)의 `cursor`를 보냄 | 400 `invalid_cursor` |

409를 주는 이유는 D1에서 여러 요청이 같은 시점을 볼 수 없어서다. 그냥 이어 주면 이미 지나간 곳의 사진이 복구됐을 때 그 사진이 조용히 빠진다.

### 목록끼리 시점 맞추기

`revision`은 사진을 수정하거나, 휴지통에 넣거나, 복구하거나, 메모, 링크, 사진에 붙은 태그를 바꾸거나, 인물 탭에서 이름을 붙이거나 합치거나 이름을 바꾸거나 숨기거나, 임시 태그를 남기거나 지우거나, 정리 화면에서 다시 추천 안 함을 켜거나 끄거나, 비슷한 사진 묶음을 올리거나 바꾸거나, 되돌리거나, 완전히 지우면 달라진다. 전체를 받을 때 앱은 처음 받은 `revision`과 나머지 모든 응답의 값을 비교하고, 하나라도 다르면 캐시를 바꾸지 않고 처음부터 다시 받는다. 비교하지 않으면 `/photos`를 받은 뒤 복구한 사진이 `/photos/trash`에도 없어서 캐시에서 빠진다.

새 사진, 새 폴더, 새 태그, 새 반려동물은 `revision`을 바꾸지 않는다. 이미 준 것은 그대로인데, 바꾸면 업로드하는 동안 전체를 끝까지 받을 수 없다. 그래서 `revision`이 같아도 새 사진이 없다는 뜻은 아니다.

지운 하루 메모의 글을 변경 기록에서 없애는 것도 `revision`을 바꾸지 않는다. 이미 목록에 없는 메모라 받아 둔 값이 달라지지 않는다.

`revision`이 그대로인데 이미 받은 값이 예전 것이 되는 경우가 넷 있다. 사본 짝(`GET /copy-groups`)은 나눠 받는 목록이 아니라 정리 탭을 열 때마다 새로 읽어서 여기 들지 않는다.

- **휴지통의 비우기 상태**(`purge_requested_at`, `purging`, `purge_error`). 잠긴 사진을 다시 시도할 때마다 전체를 처음부터 받지 않도록 `revision`에 넣지 않았다. 휴지통 화면을 열 때, "비우기" 뒤, 409 `photo_purging`을 받았을 때 `/photos/trash`를 처음부터 다시 받는다.
- **폴더의 `updated_at`**. 사진을 업로드하면 그 폴더의 시각이 바뀐다. 폴더를 마지막에 받으면 그 전에 올린 것까지 반영되고, 그 뒤의 것은 다음 받기에서 맞는다.
- **끈 라이브의 `live_video_off_at`**. 끈 지 30일이 넘어 정기 실행이 영상을 지우면 응답의 이 값만 null로 바뀐다(아래 "영상 끄기"). 사진 목록의 다른 값과 사진이 든 목록은 그대로라 `revision`에 넣지 않았다. 앱이 받아 둔 사진은 다시 켤 수 있는 것처럼 남을 수 있어서, 다시 켜거나 끄기를 되돌릴 때 409 `live_video_erased`를 받으면 그 사진을 보통 사진으로 맞춘다.
- **사진의 `blur_score`**. 폰이 분석하는 내내 쓰는 값이라 `revision`에 넣으면 그동안 전체를 끝까지 받지 못한다. 이미 지나간 장의 점수는 예전 값일 수 있고, 다음에 전체를 받을 때 맞는다. 점수를 보낸 폰도 응답의 값을 받아 둔 목록에 바로 넣지 않고, 다음에 전체를 받을 때 맞춘다.

앱이 지킬 것은 이렇다.

- **가리키는 목록을 먼저 받는다.** 사진에 붙은 태그, 메모, 링크, 묶음의 구성원, 숨긴 인물, 얼굴을 받고, 묶음과 태그, `/photos`, `/photos/trash`를 받은 뒤 `/folders`를 마지막에 받는다. 구성원은 묶음을 가리키므로 묶음보다 먼저다. 받는 사이에 새 사진이 들어와도 가리키는 사진과 폴더가 대부분 같이 온다.
- **새 사진의 태그, 메모, 링크는 다음 받기에서 맞을 수 있다.** `/photo-tags`를 받은 뒤에 들어온 사진은 `/photos`에만 있고, 그 사진에 태그를 붙이면 `revision`이 달라져 처음부터 다시 받는다. 마지막 응답을 받은 뒤에 붙인 것은 다음에 전체를 받을 때 온다.
- **그래도 모르는 사진을 가리키는 태그나 메모가 있으면 지우지 않고 화면에서만 뺀다.** 다음에 전체를 받으면 사진이 와서 이어진다. 모르는 폴더에 든 사진이나 모르는 대표 사진도 같다.
- **자기 변경과 전체 받기를 겹치지 않게 한다.** 받는 동안의 수정, 이동, 휴지통은 받기가 끝난 뒤 보내거나, 보내고 나서 받는다. 장마다 한 번씩 수정이 끼면 409만 이어져 끝나지 않는다.
- **다시 받는 횟수를 제한한다.** 몇 번 안에 끝나지 않으면 전에 받은 캐시를 그대로 두고 나중에 다시 한다.

사람과 반려동물이 아닌 태그의 이름을 바꾸거나, 폴더의 이름과 위치를 바꾸고 지우는 라우트는 아직 없다. 만들 때 그 변경도 `src/page.ts`의 `REVISION`에 드러나게 해야 한다. 인물 탭의 변경과 임시 태그 남기기, 지우기는 `person_changes`로 드러난다.

앱이 받는 도중에는 DB를 내보냈다가 다시 넣거나 테이블을 새로 만들지 않는다. 이어 받는 기준인 rowid가 바뀌어 일부가 빠질 수 있다.

### 바뀐 것만 받기

`GET /sync?since=<토큰>`은 토큰 뒤에 바뀐 것만 준다. 설계와 근거는 `docs/CACHING.md` 5-2절에 있다. 토큰은 앱이 풀지 않고 그대로 돌려준다.

- **이어 붙이는 순서.** `since` 없이 불러 토큰을 먼저 받고, 전체를 받은 뒤, 그 토큰으로 `/sync`를 부른다. 전체를 받은 뒤에 토큰을 받으면 그 사이의 변경이 빠진다.
- **넣는 규칙.** `photos`와 `faces`는 id마다 바꿔 끼운다. `removed_photo_ids`는 완전히 지운 사진이다. `photo_tags`, `memos`, `links`는 `photos`, `removed_photo_ids`의 사진과 `days`의 하루에 딸린 것을 모두 지우고 이것으로 바꾼다. `similar`, `tags`, `folders`, `dismissed_suggestions`는 null이면 그대로 두고, 아니면 통째로 바꾼다(`similar.full`이 false면 `group_ids`, `photo_ids`에 걸린 것만).
- **얼굴 벡터는 주지 않는다.** 얼굴마다 `has_embedding`만 준다.
- **`{full_required, token}`을 받으면 전체를 받는다.** 까닭은 `history_replaced`(기록 표의 토큰 줄이 없음), `photo_rowid_reused`(가장 나중의 사진을 완전히 지워 새 사진을 가려낼 수 없음), `too_many_changes`(바뀐 사진 1,000장이나 얼굴 5,000개 넘음)다. 같이 온 토큰으로 이어 붙인다. 모양이 틀린 토큰은 400 `invalid_token`이다.
- **되돌리기는 5분 동안 다시 온다.** 되돌린 시각을 Worker가 정해서 토큰보다 앞설 수 있어, 토큰의 시각 5분 전부터 되돌린 줄을 늘 다시 읽는다.
- **흐림 점수, 휴지통의 비우기 상태, 정기 실행이 지운 라이브 영상은 오지 않는다.** 위 "목록끼리 시점 맞추기"와 같은 방법으로 맞춘다.

쓰기 라우트를 새로 만들면 `test/sync.test.ts`의 `WRITE_ROUTES`에 `/sync`가 어디서 보는지 적는다. 적지 않으면 시험이 실패한다.

### 2만 장일 때

2026-12-20에 맥의 로컬 서버에서 쟀다. 사진 20,060장에 EXIF 원문을 한 장 3KB로 채우고, 태그는 사진마다 3개씩 붙였다. EXIF 크기와 태그 수는 어림한 값이다.

| 사진 전체를 받는 방법 | 응답 하나의 크기 | JSON을 풀고 다시 만드는 시간 | 되나 |
| --- | --- | --- | --- |
| 한 번에, EXIF 포함 | 81MB | 144ms | 안 됨. D1의 쿼리 결과 한도는 50MB |
| 한 번에, EXIF 제외 | 21MB | 53ms | 안 됨. Worker 무료 플랜의 CPU 한도는 10ms |
| 1,000장씩, EXIF 포함 | 4.1MB | 6.2ms | 한도에 가까움 |
| 1,000장씩, EXIF 제외 | 1.0MB | 2.7ms | 됨 |

| 끝까지 받기 | 요청 | 크기 | 로컬에서 걸린 시간 |
| --- | --- | --- | --- |
| `GET /photos` | 21번 | 18MB | 0.43초 |
| `GET /photo-tags` 60,069개 | 13번 | 4.4MB | 0.15초 |

앞의 표는 쿼리 결과를 Node에서 따로 잰 것이고 휴지통 표시 컬럼까지 들어 있어 실제 응답보다 조금 크다. 배포한 Worker의 CPU 시간은 재지 못했으므로 #18에서 확인한다. D1 무료 플랜은 하루에 500만 행까지 읽는다. 한 번 받을 때 사진과 태그로 8만 행쯤 읽으므로 하루 60번 정도다.

되돌린 기록은 `revision`을 만들 때마다 센다. 5,000장을 바꾼 작업을 한 번 되돌려 두면 `/photos`를 끝까지 받을 때 읽는 행이 20,143개에서 125,122개로 늘고, 짧은 목록도 요청마다 5,000행쯤 더 읽는다. 하루 한도 안이라 지금은 그대로 둔다.

`PATCH /photos`, 휴지통, 복구, 되돌리기의 응답에는 바뀐 사진이 모두 들어 있고 `exif_json`은 없다. 바뀌지 않는 값이니 앱은 사진 정보를 열어 받아 둔 EXIF를 이 응답으로 비우지 않는다. 로컬 서버에서 잰 `PATCH /photos`의 응답은 1,000장에 0.9MB, 5,000장에 4.3MB다. EXIF를 한 장 3KB로 어림하면 5,000장에 15MB가 더 붙었을 것이다.

## 파일 내려받기

`GET /photos/:id/original`처럼 사진 id와 파일 종류로 요청하면, 서버는 DB에서 키를 찾아 5분 동안 쓸 수 있는 서명된 R2 주소로 넘긴다(302). 파일은 앱이 R2에서 직접 받는다. `Range`, `ETag`, 304, 416도 R2가 맡는다. 파일 종류는 `original`, `thumb_sm`, `thumb_lg`, `live_video` 네 가지다. 라이브 포토의 영상은 `video/quicktime`으로 서명하고, 나머지 규칙은 원본과 같다.

| 받은 응답 | 뜻 | 앱이 할 일 |
| --- | --- | --- |
| 404, `application/json` | 사진이 없음(`photo_not_found`). 서버가 답했다 | 목록을 다시 읽는다 |
| 404, `application/json` | 라이브 포토가 아니라 영상이 없음(`live_video_not_found`, `photo_ids`). 서버가 답했다 | 사진만 보여준다 |
| 404, `application/xml` | 사진 정보는 있는데 파일이 없음(`NoSuchKey`). R2가 답했다 | 파일이 없다고 알린다 |
| 403, `application/xml` | 주소가 만료됨(`ExpiredRequest`) | 서버 주소부터 다시 요청한다 |

서버는 파일이 있는지 미리 보지 않는다. 확인하면 썸네일마다 R2 요청이 하나씩 늘고 그만큼 늦어지는데, 위의 두 404로 이미 구분된다.

### 앱이 지킬 것

- **로그인 헤더는 `URLRequest`마다 넣는다.** `URLSessionConfiguration.httpAdditionalHeaders`에 넣으면 R2로 넘어갈 때도 따라가고, 로컬 R2는 서명된 주소에 `Authorization`이 함께 오면 400으로 거절한다. `URLRequest`에 넣은 것은 넘어갈 때 빠진다. macOS 26.7에서 같은 서버와 다른 서버로 넘길 때 모두 확인했다.
- **파일의 캐시는 앱이 사진 id와 파일 종류로 맡는다.** 서명된 주소는 요청할 때마다 달라서 URLCache로는 다시 찾을 수 없다. 한 번 받은 파일은 바뀌지 않으므로 다시 확인하지 않아도 된다. 파일을 받는 세션은 `urlCache`를 `nil`로 둬서 서명된 주소가 폰에 저장되지 않게 한다.
- **끊긴 다운로드는 서버 주소에 `Range`를 붙여 다시 요청한다.** `resumeData`로 이어받으면 서버를 거치지 않고 전에 받은 서명된 주소로 가서, 5분이 지났으면 403이다.
- **R2에는 `GET`만 보낸다.** `HEAD`는 서명이 달라 403이다.
- **서명된 주소를 로그에 남기지 않는다.** `URLError`의 `failingURL`에도 들어 있다. 5분 동안은 주소만 있으면 누구나 그 파일을 받을 수 있다.

### 2만 장의 썸네일을 새 폰에 채우면

파일마다 서버에 한 번씩 요청하므로 썸네일 두 종류면 40,000번이다. Worker 무료 플랜의 하루 한도 100,000번의 40%라 하루 안에 되지만, 같은 날 두 번 하면 80%다. 부족해지면 서명된 주소를 한 번에 여러 개 주는 라우트를 더한다.

### 받는 중에 만료되면

R2는 요청이 시작될 때만 만료를 본다. 로컬 R2에서 3초짜리 주소로 188MB를 7초 동안 받았을 때 끝까지 왔고, 그 뒤의 새 요청은 403이었다. 그래서 긴 동영상도 한 번에 받으면 끊기지 않는다.

AVPlayer는 다른 부분이 필요하면 서버 주소부터 다시 요청한다(macOS 26.7에서 확인). 5분이 넘는 동영상도 부분마다 새 주소를 받는다.

넘기는 응답은 `Cache-Control: no-store`다. 저장해 두면 만료된 주소를 다시 쓰게 된다.

### 로컬 R2와 실제 R2가 다를 수 있는 것

원본의 형식은 기록된 `mime`이 `src/routes/photos.ts`의 `SERVED_TYPES`에 있으면 그 값이고, 없으면 `application/octet-stream`이다. SVG처럼 스크립트를 담을 수 있는 형식이 그대로 나가지 않게 한다. 이 값을 `response-content-type`으로 서명에 넣는다.

로컬 R2는 이 값을 바꾸면 403으로 거절하지만 값을 따르지는 않고, 형식 없이 올린 파일을 늘 `application/octet-stream`으로 준다. 실행될 걱정은 없지만, 로컬에서는 앱이 형식을 응답이 아니라 사진 정보의 `mime`에서 읽어야 한다. Cloudflare의 GetObject 문서에는 `response-content-type`이 적혀 있지 않으므로 실제 R2가 따르는지 #18에서 확인한다. 따르지 않으면 올릴 때의 형식이나 R2가 내용에서 짐작한 형식이 온다.

`If-Range`도 로컬 R2는 보지 않는다. 같은 사진의 파일은 바뀌지 않아서 문제가 되지 않는다.

## 업로드

1. `POST /uploads`에 해시와 파일 이름을 보낸다.
2. `status`가 `exists`면 이미 기록된 사진이다. R2의 원본까지 확인한 것은 아니다. 함께 온 `photo.deleted_at`이 있으면 휴지통에 있는 사진이라 30일이 지나면 지워진다.
3. `upload`면 `uploads`의 `original`, `thumb_sm`, `thumb_lg`를 각각 올린다. `null`은 이미 올라간 파일이다.
4. 받은 `method`, `url`, `headers`를 그대로 쓴다. 헤더도 서명에 들어가서 빠지면 403이다. 412는 같은 파일이 이미 있다는 뜻이라 성공으로 본다.
5. 세 파일이 모두 올라간 뒤 `POST /photos`로 기록한다. 폰에 있는 원본의 `md5`를 함께 보낸다. 이미 기록된 사진이어도 R2에 있는 원본을 확인해서, 없거나 크기나 md5가 다르면 409다.

SHA-256이 아니라 md5로 비교하는 이유는 서명된 주소로 올린 파일의 SHA-256이 R2 정보에 남지 않아서다. 로컬 R2에서 확인한 사실이고, 실제 R2는 #18에서 확인한다.

같은 내용이 확장자만 다르게 오면 이미 올라간 원본을 쓴다. 원본이 올라오기 전에 확장자가 다른 주소를 둘 다 발급받으면 원본이 두 벌 생길 수 있다.

### 라이브 포토

사진과 짧은 영상을 사진 한 줄로 기록한다. 영상의 키는 `live_video_key`에 남고, 라이브 포토가 아니면 `null`이다.

1. `POST /uploads`에 영상의 해시를 `live_video_sha256`로 더한다. `uploads.live_video`에 영상을 올릴 주소가 온다. 해시를 보내지 않으면 이 키가 없다.
2. 영상의 키는 `live/{영상의 sha256}.mov`다. 원본처럼 내용 해시로 정하고 덮어쓸 수 없다. 원본(`originals/`)과 경로를 나눠서, 같은 영상을 동영상 사진으로 따로 올려도 그 원본과 키를 함께 쓰지 않는다.
3. 네 파일이 모두 올라간 뒤 `POST /photos`에 `kind: "live"`와 `live_video: {sha256, bytes, md5}`를 보낸다. 영상도 원본처럼 R2에 있는 파일의 크기와 md5를 확인한다.

| 거절 | 언제 |
| --- | --- |
| 400 | `kind`가 `live`인데 `live_video`가 없거나, `live`가 아닌데 있음. 영상이 없는 사진을 라이브 포토로 기록하지 않는다 |
| 409 `upload_incomplete`, `missing: ["live_video"]` | 영상이 R2에 없다. 아래 "기록하는 중에 영상이 지워지면"의 경우에는 사진 줄이 남는다 |
| 409 `live_video_mismatch`, `stored_bytes`, `stored_md5` | R2의 영상이 폰의 영상과 다르다. 이미 기록된 라이브 포토여도 확인한다 |
| 409 `live_video_not_recorded`, `photo_ids` | 같은 사진이 영상 없이 이미 기록돼 있다. 폰의 라이브 포토를 지우면 영상을 잃는다 |
| 409 `live_video_purging` | 같은 영상을 쓰는 다른 사진을 휴지통 비우기가 지우는 중이다. `POST /uploads`와 `POST /photos` 모두 이렇게 답한다. 그 사진이 없어진 뒤 `POST /uploads`부터 다시 한다 |

`live_video` 없이 보낸 사진이 이미 라이브 포토로 기록돼 있으면 원본만 확인하고 그 사진을 준다. 폰에 지울 영상이 없어서다.

#### 기록하는 중에 영상이 지워지면

`POST /photos`가 영상을 확인한 뒤 사진을 기록하기 전에, 같은 영상을 쓰는 다른 사진의 휴지통 비우기가 끝까지 돌면 영상이 지워진다. 서버는 기록한 뒤 영상을 한 번 더 보고, 없으면 201 대신 409 `upload_incomplete`, `missing: ["live_video"]`로 답한다. 기록한 뒤에는 이 사진이 같은 영상을 쓰므로, 그 뒤에 시작하는 비우기는 영상을 지우지 않는다.

사진 줄은 지우지 않고 남긴다. 사진 줄을 지우는 SQL은 정해진 파일에만 두기 때문이다(`test/safety.test.ts`). 앱은 처음부터 다시 하면 된다.

1. `POST /uploads`에 같은 값을 보낸다. 사진은 기록돼 있지만 영상이 R2에 없으므로 `status: "upload"`와 `live_video` 주소만 온다(나머지는 `null`).
2. 같은 키(영상의 내용 해시)에 영상을 다시 올린다.
3. `POST /photos`를 다시 보낸다. 이미 기록된 사진의 경로가 영상의 크기와 md5를 확인하고 200으로 답한다.

앱이 지킬 것은 셋이다.

- 그 사이 이 사진은 목록에 나오지만 `GET /photos/:id/live_video`는 R2의 404(`NoSuchKey`)일 수 있다.
- `POST /photos`가 성공하기 전에는 폰의 라이브 포토를 지우지 않는다.
- 영상을 받지 못하면 사진으로만 보여준다.

시드는 `POST /photos`를 거치지 않지만 라이브 포토 `photo-03`, `photo-35`의 목 영상을 로컬 R2에 직접 넣고 `live_video_key`를 그 영상의 해시로 정한다. 그래서 로컬에서도 `GET /photos/:id/live_video`가 영상을 주고, 앱이 길게 눌렀을 때 재생된다.

#### 영상 끄기

라이브 포토의 영상만 지우고 사진은 보통 사진으로 남긴다. 사진의 휴지통처럼 바로 지우지 않고 30일을 기다린다.

| 상태 | DB의 `live_video_off_at` | DB의 `live_video_key` | 응답의 `kind` / `live_video_key` / `live_video_off_at` | `GET /photos/:id/live_video` |
| --- | --- | --- | --- | --- |
| 켜져 있음 | null | 영상 키 | `live` / 영상 키 / null | 302 |
| 끈 뒤 30일 안 | 끈 시각 | 영상 키 | `photo` / null / 끈 시각 | 404 `live_video_not_found` |
| 끈 지 30일이 넘어 영상을 지움 | 끈 시각 | null | `photo` / null / null | 404 `live_video_not_found` |

- `POST /photos/live-off`가 지금 시각을 `live_video_off_at`에 남긴다. 라이브 포토가 아니거나 이미 끈 사진은 건너뛰고 `changed_count`에 세지 않는다.
- 30일 안에는 `POST /photos/live-on`이나 `POST /changes/:id/undo`로 다시 켠다. 다시 켜기를 되돌리면 다시 끈 것이고, 예전 시각이 아니라 지금부터 30일을 센다.
- 응답에 `live_video_off_at`이 있으면 다시 켤 수 있는 사진이다. 영상을 지운 뒤에는 null이라 보통 사진과 구별되지 않는다.
- 30일이 지나면 정기 실행이 영상 파일만 지운다(아래 "끈 영상 지우기"). 휴지통에 넣은 사진은 사진째 비울 때 영상도 함께 지워진다.

| 거절 | 언제 |
| --- | --- |
| 409 `live_video_erased`, `photo_ids` | 다시 켜기나 끄기 되돌리기인데 영상을 이미 지운 사진이 섞였다. 쓰는 트랜잭션에서 확인해서, 확인 직후에 영상이 지워져도 일부만 켜지거나 바뀐 것 없는 200이 되지 않는다. 아무것도 바꾸지 않고 요청도 남기지 않는다 |
| 409 `photo_purging`, `photo_ids` | 휴지통 비우기가 그 사진의 영상을 지우는 중이다. 끝난 뒤 목록을 다시 받는다 |
| 409 `confirmation_required`, `target_count` | 두 장 이상인데 장 수가 없거나 다르다 |

끈 사진을 `POST /photos`에 `live_video`와 함께 다시 보내면, 영상이 R2에 있는 동안은 영상을 확인하고 기록된 사진(보통 사진)을 준다. 영상을 지운 뒤에는 409 `live_video_erased`, `photo_ids`다. 영상이 아직 안 올라간 `live_video_not_recorded`와 달리 다시 올려도 기록되지 않으니 재시도하지 않는다. 둘 다 폰의 라이브 포토를 지우지 않는 쪽의 답이다.

### RAW와 JPEG 묶음

RAW와 JPEG를 함께 찍은 사진은 두 파일을 각각 보통 사진 한 장으로 올리고 기록한다. 두 기록에 같은 `bundle_id`를 보내면 목록과 `GET /photos/:id`가 그 번호를 함께 주고, 앱은 같은 번호의 사진을 한 장처럼 묶어 보인다. 번호가 없으면 `null`이고 혼자인 사진이다.

| 할 일 | 동작 |
| --- | --- |
| 올리기, 확인 | 보통 사진과 같다. RAW도 `originals/{sha256}.{확장자}`에 올라가고 크기와 md5를 확인한다 |
| 휴지통, 되살리기 | 한 장씩이다. 하나를 휴지통에 넣어도 다른 하나는 목록에 남고, 되살리면 번호가 그대로라 다시 묶인다 |
| 비우기 | 한 장씩이다. 비운 사진의 원본과 썸네일만 지우고 다른 하나는 남는다. 같은 파일을 다시 기록하면 같은 번호로 다시 묶인다 |
| "묶음 전체" 지우기 | 앱이 같은 번호의 사진 id를 모두 `POST /photos/trash`에 보낸다. 서버에 따로 묶음 지우기는 없다 |

번호는 앱이 정한다. 같은 번호의 사진은 출처(`source`, `source_asset_id`)가 같아야 기록된다. 사진 앱의 RAW와 JPEG는 같은 사진의 두 파일이라 둘이 같다. 번호가 겹쳐도 다른 사진이 묶음에 끼어들지 않게 하려는 것이다. 휴지통에 있는 사진도 본다.

| 거절 | 언제 |
| --- | --- |
| 400 | `bundle_id`가 빈 글자이거나 200자를 넘는다. 또는 `bundle_id`가 있는데 `source_asset_id`가 `null`이다. 사진 앱 id가 없으면 출처로 가를 수 없어, 번호가 겹친 다른 사진과 묶일 수 있다 |
| 409 `bundle_mismatch`, `photo_ids` | 같은 번호에 출처가 다른 사진이 있다. `photo_ids`는 그 사진들이다. 기록하지 않았으니 폰의 사진을 지우지 않는다 |

이미 기록된 사진(같은 `sha256`)을 다시 보내면 번호를 바꾸지 않고 기록된 사진을 준다. 번호는 새로 기록할 때만 정하고, `PATCH /photos`로도 바꾸지 않는다.

### 새 사진으로 저장

편집한 모습을 원본 해상도로 그린 파일을 새 사진으로 올릴 때는 `POST /photos`에 `edited_from_id`(바탕 사진 id)와 `edit_save_id`(이 저장 한 번에 앱이 만든 UUID)를 더한다. 셋 다(`place_detail` 포함) 생략할 수 있어서, 이 칸을 모르는 앱의 요청도 그대로 201이다.

- 같은 해시의 사진이 이미 있으면 그 사진의 값을 바꾸지 않고 그대로 준다(200). 묶음 번호와 같다.
- 응답에는 `edit_save_id`가 있다. 보낸 값과 같을 때만 이 저장으로 만든 사진이다. 201의 답을 잃고 다시 보내 200을 받았어도 같으면 이 저장의 사진이고, 다르거나 비어 있으면 전부터 있던 다른 사진이다(`docs/PHOTO_EDIT.md` 5절). 상태 코드로 가르지 않는다.
- `edit_save_id`는 보낸 글자 그대로 저장한다(대소문자를 바꾸지 않는다). 목록에는 나가지 않고 `POST /photos`, `GET /photos/:id`, `POST /uploads`의 `exists`처럼 사진 한 장의 모든 칸을 주는 응답에만 있다.
- `edited_from_id`는 그 사진이 있는지 보지 않는다. 바탕 사진은 나중에 지워질 수 있다.

### 폰의 원본을 지우기 전에 지킬 것 (#15)

- `POST /uploads`의 `exists`만 믿고 폰의 원본을 지우지 않는다. `POST /photos`까지 성공한 사진만 지운다.
- `POST /photos`가 성공해도 응답에 `deleted_at`이 있으면 지우지 않는다. 휴지통에 있는 사진이라 30일이 지나거나 사용자가 비우면 R2에서도 지워진다.
- `sha256`과 `md5`는 실제로 올린 바로 그 바이트에서 계산한다.
- 라이브 포토는 `live_video`를 보내 성공한 것만 지운다. 폰에서 라이브 포토를 지우면 영상도 함께 없어진다.
- RAW와 JPEG를 함께 찍은 사진은 두 파일 모두 `POST /photos`가 성공했을 때만 지운다. 사진 앱에서는 한 사진이라 지우면 둘 다 없어진다.
- 폰의 원본을 지우기 직전에, 올린 뒤로 원본이 바뀌지 않았는지 확인한다.

로컬 R2도 서명된 주소를 받는다. wrangler의 실험 기능인 `local_dev.experimental_s3_credentials`를 쓰므로 wrangler를 올릴 때 업로드 테스트를 확인한다.

## 휴지통 비우기

R2의 파일을 지우는 코드는 `src/jobs/purgeTrash.ts` 하나다. 정기 실행과 "비우기"가 같은 코드를 거친다.

### 환경 이름 확인

두 입구(`purgeTrash`, `emptyTrash`)는 사진을 맡거나 표시하기 전에 버킷과 DB에 적힌 환경 이름을 견준다. staging DB에 prod 버킷이 묶이면(손으로 고친 설정 등) DB의 키로 prod의 진짜 원본을 지울 수 있어서다.

| 어디 | 무엇 | 누가 적나 |
| --- | --- | --- |
| DB | `environment` 표의 한 줄(`id` = 1, `name`). 마이그레이션 `0015`가 표만 만든다 | 로컬은 시드, staging과 prod는 소유자가 손으로(`docs/STAGING.md` 12번) |
| 버킷 | `meta/environment` 글자 파일 하나(`src/env.ts`의 `ENVIRONMENT_KEY`) | 같다 |
| Worker 설정 | `LOCAL_DEV`가 `"1"`이면 local, 아니면 local이 아닌 환경 | 지금 있는 설정을 쓴다 |

진행하는 경우는 하나다. 두 쪽 다 읽혔고, `local`, `staging`, `prod` 중 하나이며, 서로 같고, Worker 설정과도 맞을 때다. 앞뒤 공백과 줄바꿈은 빼고 본다(`echo staging >`처럼 만든 파일 끝에 줄바꿈이 붙는다). 대소문자는 그대로 본다.

| 경우 | 결과 |
| --- | --- |
| 없음(표에 줄이 없음, 버킷에 파일이 없음, 표 자체가 없음) | 멈춤 |
| 읽기 실패(D1이나 R2 오류) | 멈춤 |
| 모르는 값(`Staging`, `production`, 빈 파일, 64바이트를 넘는 파일) | 멈춤 |
| 두 쪽이 다름, 또는 Worker 설정과 맞지 않음(로컬 설정인데 staging, 로컬 설정이 아닌데 local) | 멈춤 |

멈추면 그 실행 전체가 아무것도 하지 않는다. R2에 지우기를 보내지 않고, 사진의 `purge_*` 칸과 `purge_log`를 바꾸지 않으며, "비우기"는 요청(`purge_requested_at`)도 남기지 않는다. 로그에는 `환경 이름이 맞지 않아 휴지통 비우기를 멈췄다: DB staging, 버킷 없음, Worker 설정 local이 아닌 환경`처럼 어느 쪽이 비었거나 다른지 남긴다. 정해 둔 이름만 찍고 모르는 값의 글자는 찍지 않는다.

| 길 | 멈췄을 때 |
| --- | --- |
| 정기 실행 | `휴지통 비우기 실패: environment_unverified`로 그 단계만 실패한다. 알림과 하루 메모 글 지우기는 돈다 |
| `POST /photos/purge` | 503 `{"error": "environment_unverified"}`. 장 수 확인보다 먼저 본다 |

앱은 이 코드를 따로 알지 못한다. 모르는 코드라 `APIError.server`가 되고, 비우기 시트는 "응답을 받지 못해 비우기가 시작됐는지 알 수 없어요. 사진을 다시 확인해 주세요"를 보이며 휴지통을 다시 읽는다. 사진은 그대로라 안전하지만 글이 정확하지 않다. 알림(APNs)은 백업, 블로그 대기, 비우기 요청만 보내고 비우기 실패를 알리는 길이 없어서, 멈춘 것은 로그로만 알 수 있다.

확인은 실행을 시작할 때 한 번 한다. 바인딩은 배포할 때 정해지고 실행 중에 바뀌지 않는다. 이어 하는 실행(1시간이 지난 멈춘 실행의 사진, 지우기 결과를 모르던 사진, 끈 영상)도 모두 맡기(`claimPhotos`, `claimVideos`)에서 골라지고, 맡기는 확인을 지난 뒤에만 돈다.

> **DB의 이름은 한 번 넣으면 고칠 수 없다.** 줄이 있으면 새로 넣기(`INSERT OR REPLACE`, `INSERT OR IGNORE` 포함)와 고치기를 트리거가 거절한다. 줄을 없애는 것은 막지 않는다. 없으면 비우기가 멈출 뿐이라 안전한 쪽이고, 잘못 넣은 값을 바로잡는 길이다.

### 지우는 조건

버린 지 30일이 **넘은** 사진만 지운다. 정확히 30일(2,592,000초)이면 아직 지우지 않고, 1초라도 넘으면 지운다. 시각은 UTC 초로 바꿔 비교하므로 밀리초나 시간대 표기가 달라도 결과가 같다. `2026`이나 `12:00`처럼 날짜와 시각이 다 있지 않은 값이면 지우지 않는다.

"비우기"를 확인한 사진은 30일을 기다리지 않는 대신, 확인한 지 24시간이 **넘어야** 지운다(`src/photo.ts`의 `PURGE_WAIT_SECONDS`). 정확히 24시간이면 아직이다. 버린 지 30일이 지난 사진도 요청했으면 24시간을 채운다. 손으로 누른 비우기(`emptyTrash`)는 30일 조건을 보지 않고, 정기 실행은 요청하지 않은 사진에만 30일 조건을 쓴다(`purgeable`의 `requestedOnly`, 소유자 결정 2026-12-28). 화면이 "24시간 뒤, 그 전에 복구하면 취소"라고 약속해서다. 요청은 `purge_requested_at`에 남고, 복구하면 취소된다. 다시 버리고 다시 요청하면 24시간을 처음부터 기다린다.

24시간을 두는 이유는 세션 토큰이 새는 경우다. 토큰 하나로 휴지통에 넣기와 비우기를 이어서 부를 수 있고, 올린 지 30일이 넘은 사진은 버킷 잠금도 막지 못한다. 기다리는 동안 소유자가 알림을 보고 휴지통에서 되살릴 수 있다.

| 요청 | 하는 일 |
| --- | --- |
| 처음 보낸 `POST /photos/purge` | `purge_requested_at`을 남기고 등록된 모든 기기에 알린다. 아무것도 지우지 않는다 |
| 24시간 안에 다시 보낸 요청 | 요청 시각을 그대로 두고 알리지 않는다. 지우지 않는다 |
| 24시간이 지나 다시 보낸 요청 | 지운다. 앱이 열릴 때와 휴지통을 열 때 기한이 지난 사진으로 보낸다(`PhotoEditor.finishDuePurges`) |
| 정기 실행 | 요청하지 않고 30일이 지난 사진과, 요청한 지 24시간이 지난 사진을 지운다. 요청하고 기다리는 사진은 30일이 지났어도 지우지 않는다. staging에만 켜져 있다 |

prod에는 정기 실행이 없어서 앱이 다시 보내는 요청이 지우는 유일한 길이다(소유자 결정 2026-12-27). 앱을 열지 않으면 요청한 사진은 휴지통에 남는다.

요청 알림(`src/jobs/notify.ts`의 `notifyPurgeRequested`)은 제목이 `24시간 뒤 사진 n장을 완전히 지워요`, 내용이 `내가 한 게 아니면 휴지통에서 되살려 주세요`다. n은 이번에 요청을 새로 남긴 장 수다. 알림 설정(`notify_backup`, `notify_blog_waiting`)을 보지 않고 등록된 모든 기기에 보내며, 일주일에 한 번 규칙도 쓰지 않는다. 보낸 것은 `notification_sends`에 `purge_requested`로 남는다. 요청은 이미 남긴 뒤라 알림이 실패하거나 5초 안에 끝나지 않아도 응답은 200이고 `notified_device_count`가 0이다.

> **알림만으로 막지 못하는 경우가 있다.** 앱 세션 토큰을 훔친 사람은 비우기를 요청하기 전에 기기 등록을 지울 수 있다(`POST /devices/:id/remove`는 앱 세션만 받는다). 그러면 알림이 오지 않는다. 웹 세션은 기기를 지울 수 없다. 푸시 키가 비었거나 등록된 기기가 없어도 오지 않는다. 그래도 24시간 안에 휴지통을 열면 `n시간 뒤 완전히 지워짐`으로 보인다. 훔친 토큰을 끊으려면 `SESSION_SECRET`을 바꾼다.

### 지우는 순서

```
표시(purge_run_id)
→ 원본이 있는지 확인
→ 다시 확인하며 지우기 시작 기록(purge_erasing_at)
→ 원본 → 원본이 없는지 확인
→ 썸네일과 라이브 포토의 영상 → 남은 것이 없는지 확인
→ 사진 정보, 얼굴과 그 얼굴을 숨긴 기록, 변경 기록의 메모 글, purge_log (한 트랜잭션)
```

| 멈추거나 실패한 때 | 사진의 상태 | 다음 실행 |
| --- | --- | --- |
| 지우지 않은 것이 분명하고 원본이 남아 있음(버킷 잠금 거절, 실행 시간이 지나 보내지 않음, 에러 없이 답했는데 남음) | 표시를 풀고 휴지통에 남음. 복구할 수 있음 | 바로 다시 시도 |
| 지우기 시작한 기록이 없는데 원본이 없음 | 표시를 풀고 사진 정보를 남김. 복구할 수 있지만 원본은 없음 | 바로 다시 확인. 원본이 보이면 지움 |
| 그 밖의 모든 때. 지우기 요청의 결과를 모르면 원본이 보여도 여기다 | 표시가 남아 복구할 수 없음. 원본이 없거나 늦게 지워질 수 있어서다 | 표시한 지 1시간이 지나면 이어서 지움 |

#### 지우기 요청의 결과를 셋으로 나눈다

| 결과 | 언제 | 바로 뒤에 원본이 보이면 |
| --- | --- | --- |
| 답을 받음 | R2가 에러 없이 답했다 | `original_remains`, 표시를 푼다 |
| 거절이 분명함 | 버킷 잠금이 거절했다(오류 코드 10069), 또는 실행 시간(5분)이 지나 보내지 않았다 | `original_remains`, 표시를 푼다 |
| 알 수 없음 | 시간 초과, 연결 끊김, 다른 코드, 모르는 모양의 오류 | `unconfirmed`, 표시를 남긴다 |

원본이 안 보이면 셋 다 지워진 것으로 보고 썸네일과 영상으로 넘어간다. 원본을 지운 뒤의 썸네일과 영상은 결과와 상관없이, 남은 것이 있으면 `thumbs_remain`으로 표시를 남긴다. 원본이 없어 복구할 수 없는 사진이라서다. 원본 지우기의 결과를 모르고 원본이 보이면 썸네일과 영상은 지우지 않는다.

R2 바인딩은 오류를 `Error("delete: <설명> (<코드>)")` 모양으로 던지고 `code` 속성은 싣지 않는다(workerd `src/workerd/api/r2-rpc.c++`의 `throwIfError`. `@cloudflare/workers-types`의 `R2Error` 타입에는 `code`가 있지만 실제로 던지는 것은 보통 `Error`다). 그래서 메시지가 `delete: `로 시작해 ` (10069)`로 끝나는지 본다. 나중에 `code`를 실어 던지게 바뀌어도 알아보게 `code === 10069`도 본다. staging에서 잠긴 파일을 지울 때 받은 메시지는 `delete: The object is locked by the bucket policy. (10069)`다(2026-12-26). 10069는 [R2 오류 코드](https://developers.cloudflare.com/r2/api/error-codes/)의 `ObjectLockedByBucketPolicy`다. 모양이 이와 다르면 알 수 없음으로 둔다. 잠긴 사진을 잘못 알 수 없음으로 보면 복구가 잠금이 풀릴 때까지 막힐 뿐이고, 결과를 모르는 사진을 잘못 거절로 보면 복구한 사진의 원본을 잃을 수 있어서다.

> **결과를 모르면 원본이 보여도 복구를 풀지 않는다.** 지우기 요청이 R2에 닿았다면 바로 뒤의 확인보다 늦게 적용될 수 있다. 그때 표시를 풀면 사용자가 복구한 사진의 원본이 지워진다. 예전에는 원본이 보이면 풀었다(소유자 결정 2026-12-20으로 바꿈).

알 수 없음으로 남은 사진은 이렇게 끝난다.

1. 표시(`purge_run_id`, `purge_erasing_at`)가 남아 휴지통에 `purging: true`, `purge_error: "unconfirmed"`로 보이고 복구는 409 `photo_purging`이다. 바로 다시 "비우기"를 해도 1시간 동안은 맡지 않는다(`not_attempted_count`).
2. 표시한 지 1시간이 지난 다음 실행(정기 실행이나 "비우기")이 넘겨받는다. 그때는 앞 요청이 끝났다. 한 실행은 5분이 지나면 지우기를 새로 요청하지 않는다.
3. 원본이 없으면(늦게 지워짐) 지우기 시작한 기록이 있으니 남은 썸네일, 영상, 사진 정보를 이어서 지운다.
4. 원본이 보이면 다시 지운다. 지워지면 끝이고, 버킷 잠금이 거절하면 그때 `original_remains`로 표시를 풀어 복구할 수 있다. 앞 요청은 끝났고 이번 요청은 거절됐으니 늦게 지워질 요청이 없다.
5. 또 결과를 모르면 1번으로 돌아간다. R2에 계속 닿지 않는 동안은 복구가 막히지만 파일은 지워지지 않는다. 잠금 오류의 모양이 바뀌어 거절을 알아보지 못해도, 잠금은 올린 지 30일에 풀리므로 그 뒤의 실행이 지운다. 사용자가 비우기로 한 사진이라 그때 지워지는 것이 맞다.
   10069가 아닌 오류가 계속되면(토큰 권한, R2 내부 오류의 반복) 원본이 남아 있어도 앱에서는 복구할 수 없다(409 `photo_purging`). 복구를 막는 것은 그 사진의 `purge_run_id`다(`src/photo.ts`, `src/changes.ts`). 막힌 사진은 정기 실행이 매일 다시 맡고, 맡을 때마다 `purge_attempted_at`이 새로 적힌다. 손으로 풀려면 소유자가 아래 순서대로 한 장씩 한다.

   1. R2 대시보드에서 그 사진의 `r2_key` 파일이 있는지 본다(읽기만). `unconfirmed`는 원본이 있다는 뜻이 아니다. 없으면 여기서 멈춘다.
   2. 정기 실행 시각(한국 시각 새벽 4시)과 "비우기" 직후는 피한다. 마지막 시도의 지우기 요청이 아직 끝나지 않았을 수 있어서다.
   3. 아래 SQL을 그대로 돌린다. 마지막 시도(`purge_attempted_at`)에서 1시간이 지났고, 휴지통에 있고, 이유가 `unconfirmed`인 그 한 장만 표시를 푼다. `purge_erasing_at`도 비운다. 남기면 나중에 원본이 안 보일 때 앞 실행이 지운 것으로 본다.

      ```sql
      UPDATE photos SET purge_run_id = NULL, purge_erasing_at = NULL
      WHERE id = '<사진 id>' AND purge_error = 'unconfirmed' AND deleted_at IS NOT NULL
        AND unixepoch(purge_attempted_at) < unixepoch('now') - 3600
      ```

   4. 바뀐 줄이 1이 아니면 멈춘다. 1이면 바로 앱에서 복구한다. 복구하지 않고 두면 다음 실행이 다시 맡아 지운다.

1시간을 기다리는 이유는 먼저 온 실행이 아직 지우는 중일 수 있어서다. 한 실행은 5분이 지나면 R2에 새로 지우기를 요청하지 않는다.

원본이 처음부터 없는 사진을 지운 것으로 치지 않는 이유는, 엉뚱한 버킷에 연결되면 모든 원본이 없는 것처럼 보여서다. 그대로 이어 가면 멀쩡한 사진의 정보를 지우게 된다.

사진 정보를 지울 때 변경 기록의 줄은 남기고 메모 글(`body`)만 뺀다. 지우지 못해 사진 정보가 남은 사진은 글도 그대로라서, 복구하면 메모를 되돌릴 수 있다. D1은 DB를 지난 시점으로 되돌리는 기능(Time Travel)을 무료 플랜에서 7일, 유료 플랜에서 30일 제공하므로, 그 기간 안의 시점으로 DB를 되돌리면 지운 글도 돌아온다.

한 번에 25장까지, 5장씩 묶어 처리한다. 묶음마다 사진 정보까지 정리해서 중간에 멈춰도 원본 없이 표시만 남는 사진은 5장을 넘지 않는다.

| 25장일 때 | 쓰는 양 | Worker 무료 플랜의 한도 |
| --- | --- | --- |
| R2 요청 | 150번, 모두 라이브 포토면 175번. 정기 실행은 끈 영상 5개에 15번을 더해 190번 | 1,000번(내부 서비스 하위 요청) |
| D1 쿼리, 모두 지워질 때 | 12개(환경 이름 확인 1개 포함). 정기 실행은 끈 영상을 맡는 1개를 더하고, 지울 영상이 있으면 3개를 더한다 | 1,000개 |
| D1 쿼리, 모든 묶음에서 한 장씩 다시 정리할 때 | "비우기" 45개(요청 알림 2개 포함), 정기 실행 45개(끈 영상 3개 포함) | 1,000개 |

한도는 Cloudflare 문서에서 2026-12-26에 확인했다. D1은 "Queries per Worker invocation"이 무료 1,000개, 유료 기본 10,000개이고 `batch` 한 번을 쿼리 하나로 센다([D1 Limits](https://developers.cloudflare.com/d1/platform/limits/)). R2와 D1 같은 내부 서비스로 가는 하위 요청도 무료 1,000개다([Workers Limits](https://developers.cloudflare.com/workers/platform/limits/#subrequests)). 50개는 외부 주소로 보내는 fetch(APNs 등)의 한도다. 예전 문서는 D1 쿼리를 50개로 적었고 그 수에 맞춰 장 수를 정했지만, 지금은 D1 쿼리가 장 수를 정하지 않는다. 쿼리 수를 세는 시험(`test/purge.test.ts`, `test/liveOff.test.ts`, `test/notify.test.ts`)은 그대로 두어 수가 조용히 늘지 않게 한다. 오래 시도하지 않은 사진부터 맡아서, 잠긴 사진이 많아도 나머지가 밀리지 않는다.

### 라이브 포토의 영상

영상은 원본이 없어진 것을 확인한 뒤에 지운다. 원본이 잠겨 남으면 사진을 복구할 수 있는데, 그때 영상도 있어야 한다.

라이브 포토끼리는 같은 영상을 함께 쓸 수 있다(키가 영상의 내용 해시라서). 사진을 맡을 때 같은 `live_video_key`를 쓰는 다른 사진이 있으면 영상은 지우지 않는다. 그 사진이 휴지통에 있든 없든 같다. 맡은 뒤에는 `POST /photos`가 그 영상을 쓰는 사진을 새로 기록하지 않아서(409 `live_video_purging`), 맡을 때 본 것으로 충분하다. 맡은 실행이 `POST /photos`의 확인과 기록 사이에 끝까지 돌면 이 막음을 지나는데, 그 경우는 `POST /photos`가 기록한 뒤 영상을 다시 보고 409로 답한다(위 "기록하는 중에 영상이 지워지면"). 확인을 사진마다 쿼리로 하지 않고 맡는 문장에 넣어 D1 쿼리 수는 그대로다.

같은 영상을 쓰는 두 사진을 한 실행에서 지우면 서로를 남은 사진으로 보고 영상을 지우지 않는다. 한쪽이 실패해 복구될 수 있어서다. 그 영상은 가리키는 사진 없이 R2에 남는다. 두 사진이 같은 영상을 쓰는 일은 드물 것으로 보고(확인하지 않은 추정), 영상을 잃을 수 있는 쪽 대신 남는 쪽을 골랐다.

### 끈 영상 지우기

정기 실행은 휴지통을 비운 뒤 영상을 끈 지 30일이 **넘은** 라이브 포토의 영상 파일만 지우고 `live_video_key`를 비운다. 사진의 원본, 썸네일, 사진 정보는 그대로고 `live_video_off_at`도 남는다. "비우기"는 고른 휴지통 사진만 지우므로 끈 영상을 지우지 않는다.

- 30일은 사진의 휴지통과 같은 규칙으로 센다. 정확히 30일이면 아직 지우지 않고, 날짜와 시각이 다 있지 않은 값이면 지우지 않는다.
- 휴지통에 있는 사진은 맡지 않는다. 사진째 비울 때 영상도 함께 지워지고, 복구하면 그다음 실행이 맡는다. 그래서 사진째 지우기와 영상만 지우기가 같은 사진을 맡는 일이 없다.
- 한 번에 5장까지 맡는다. 남은 사진은 다음 실행이 맡는다.
- 같은 영상을 다른 사진이 쓰고 있으면 파일은 남기고 끈 사진의 `live_video_key`만 비운다. 위 "라이브 포토의 영상"과 같은 규칙이라, 같은 영상을 쓰는 두 사진을 한 실행에서 맡으면 영상은 가리키는 사진 없이 R2에 남는다.

```
표시(purge_run_id) → 영상이 있는지 확인
→ 다시 확인하며 지우기 시작 기록(purge_erasing_at) → 영상 → 영상이 없는지 확인
→ live_video_key 비우고 표시 풀기
```

맡은 동안에는 그 사진의 **모든 변경**(수정, 휴지통, 다시 켜기, 되돌리기, 메모·링크·태그)이 409 `photo_purging`이고, 그 사진의 `POST /uploads`, `POST /photos`도 409 `photo_purging`이다. 같은 영상의 다른 라이브 포토를 기록하는 요청은 409 `live_video_purging`이다. 사진째 지우기와 같은 표시를 써서 막는 곳이 같다.

> 보통은 한 실행 안(몇 초)에 표시가 풀린다. 다만 영상이 지워졌는지 확인하지 못했거나(`unconfirmed`) 키를 비우지 못하면(`record_failed`) 표시가 남고, 다음 실행이 넘겨받는 1시간 넘게 휴지통 밖의 이 사진을 고칠 수 없다. 영상과 상관없는 변경까지 막는 것은 표시를 사진째 지우기와 함께 써서다. 영상 변경만 막으려면 영상용 표시 칸을 따로 둬야 해서 이번에는 하지 않았다.

| 멈추거나 실패한 때 | 사진의 상태 | 다음 실행 |
| --- | --- | --- |
| 지우지 않은 것이 분명하고 영상이 남아 있음(버킷 잠금 등. 위 "지우기 요청의 결과를 셋으로 나눈다"와 같음) | 표시를 풀고 끈 채로 둠. 다시 켤 수 있음 | 바로 다시 시도 |
| 지우기 시작한 기록이 없는데 영상이 없음 | 표시를 풀고 `live_video_key`를 남김. 엉뚱한 버킷에 연결됐을 수 있어서다 | 바로 다시 확인 |
| 그 밖의 모든 때. 지우기 요청의 결과를 모르면 영상이 보여도 여기다 | 표시가 남아 다시 켤 수 없음. 영상이 없거나 늦게 지워질 수 있어서다 | 표시한 지 1시간이 지나면 이어서 지움 |

결과는 `purgeTrash`가 돌려주는 값의 `live_videos`에 `erased_photo_ids`와 `failed`(`photo_id`, `reason`)로 남는다. `reason`은 `video_remains`, `video_missing`, `unconfirmed`, `record_failed`다. 휴지통 밖의 사진이라 `purge_error`에는 남기지 않는다.

### 휴지통 화면이 쓰는 것

`GET /photos/trash`는 사진마다 아래 값을 더해 준다. 다른 라우트의 사진 응답에는 없다.

| 값 | 뜻 |
| --- | --- |
| `purge_requested_at` | "비우기"를 누른 시각 |
| `purge_after` | `purge_requested_at`에서 24시간 뒤. 이 시각이 지난 뒤 보낸 요청이 지운다. 요청하지 않았으면 `null`이다. 앱은 기다리는 시간을 따로 알지 않고 이 값을 본다 |
| `purging` | `true`면 지우는 중이라 복구할 수 없다 |
| `purge_error` | 마지막 실행이 다 지우지 못한 이유. 아래 `reason`과 같다 |

`POST /photos/purge`에는 화면에 보인 사진의 id와 그때 받은 `deleted_at`을 보낸다. 확인한 뒤 휴지통에 들어온 사진은 지워지지 않고, 복구했다가 다시 버린 사진에 예전 요청이 늦게 도착해도 지우지 않는다. `deleted_at`은 초 단위로 비교해서 밀리초나 시간대 표기가 달라도 된다. 다른 작업과 달리 한 장이어도 `confirmed_count`가 필요하다.

```json
{
  "photos": [{ "id": "photo-01", "deleted_at": "2026-12-18T00:00:00Z" }],
  "confirmed_count": 1
}
```

응답은 이렇게 온다.

```json
{
  "purged_photo_ids": ["..."],
  "failed": [{ "photo_id": "...", "reason": "original_remains" }],
  "requested_count": 0,
  "waiting_count": 0,
  "notified_device_count": 0,
  "not_attempted_count": 0
}
```

| 값 | 뜻 |
| --- | --- |
| `requested_count` | 이번에 요청을 새로 남긴 장 수. 0이면 알리지 않았다 |
| `waiting_count` | 요청한 지 24시간이 지나지 않아 지우지 않은 장 수. 방금 요청한 사진도 여기에 든다 |
| `notified_device_count` | 요청 알림을 받은 기기 수 |

`purged_photo_ids`, `failed`, `waiting_count`, `not_attempted_count`를 더하면 보낸 장 수다.

| `reason` | 뜻 | 복구 |
| --- | --- | --- |
| `original_remains` | 원본이 남아 있다. 올린 지 30일이 안 돼 잠긴 사진이면 잠금이 풀린 뒤 지워진다 | 할 수 있음 |
| `original_missing` | 지우기 시작한 적이 없는데 원본이 없다. 사진 정보는 남겨 둔다 | 할 수 있지만 원본이 없어서 화면이 알려야 함 |
| `unconfirmed` | 파일이 지워졌는지 확인하지 못했다. 원본이 보여도 지우기 요청의 결과를 모르면 여기다. 1시간 뒤 다음 실행이 이어서 지운다 | 할 수 없음 |
| `thumbs_remain` | 원본은 지웠고 썸네일이나 라이브 포토의 영상이 남았다 | 할 수 없음 |
| `record_failed` | 파일은 다 지웠고 사진 정보가 남았다 | 할 수 없음 |

`not_attempted_count`는 24시간이 지났는데 이번에 시도하지 않은 장 수다. 25장을 넘었거나 다른 실행이 지우는 중이면 생긴다. 그대로 두면 정기 실행(staging)이나 앱의 다음 요청이 지우고, 바로 이어서 지우려면 `GET /photos/trash`를 다시 읽어 남은 사진으로 또 보낸다. 응답을 받지 못했어도 요청은 남았을 수 있으니 목록을 다시 읽는다.

| 거절 | 언제 |
| --- | --- |
| 409 `confirmation_required`, `target_count` | 장 수가 없거나 다름 |
| 409 `not_in_trash`, `photo_ids` | 그사이 복구한 사진이 섞임 |
| 409 `trashed_again`, `photo_ids` | 화면에서 본 뒤 복구했다가 다시 버린 사진이 섞임 |
| 404 `photo_not_found`, `photo_ids` | 이미 다 지워진 사진이 섞임 |

거절하면 아무것도 지우지 않고 요청도 남기지 않는다.

### 정기 실행

코드만 있고 켜져 있지 않다. 로컬에서는 `npm run dev`를 띄운 뒤 직접 부른다. 로컬 DB와 R2만 바뀐다. 시드 사진도 원본이 있어서 실제로 지워진다. 처음 상태로 돌리려면 `.wrangler/`를 지우고 `db:setup`을 다시 실행한다.

```bash
curl http://localhost:8787/cdn-cgi/handler/scheduled
```

### 지운 하루 메모의 글 없애기

`src/jobs/eraseDayMemos.ts`의 `eraseDayMemos(db)`가 지운 지 30일이 **넘은** 하루 메모의 글을 변경 기록에서 없앤다. R2는 쓰지 않는다. 정확히 30일이면 아직 없애지 않는다. 글이 바뀐 줄 수를 돌려준다.

| 기록 | 없애나 |
| --- | --- |
| 지운 지 30일이 넘은 하루 메모의 추가, 수정, 삭제 기록 | 글(`body`)만 없앤다. 줄과 메모의 id, 시각, 날짜는 남는다 |
| 추가를 되돌려서 없어진 하루 메모의 기록 | 되돌린 때부터 30일을 세서 똑같이 없앤다 |
| 지웠다가 되돌린 메모를 포함해, 지금 있는 하루 메모의 기록 | 아무리 오래돼도 그대로 둔다 |
| 되돌렸다가 다시 지운 메모의 기록 | 마지막으로 지운 때부터 다시 센다 |
| 사진 메모의 기록 | 그대로 둔다. 사진을 완전히 지울 때 없어진다 |

SQL 한 문장이라 중간에 실패하면 아무것도 바뀌지 않는다. 다음 실행이 처음부터 다시 하고, 이미 없앤 줄은 건너뛴다.

`src/index.ts`의 `scheduled`가 휴지통 비우기와 알림 다음, 세 번째 단계로 부른다. 세 단계는 `runSteps`로 돌아서 하나가 실패해도 나머지는 돈다(`test/scheduled.test.ts`). 로그는 `하루 메모 글 지우기: 기록 n줄`이다. 정기 실행은 staging에만 켜져 있어서 로컬에서는 30일이 넘어도 글이 남는다.

- 한 실행의 D1 쿼리가 하나 늘어, 휴지통 비우기의 최대 45개(위 "지우는 순서")와 합쳐 최대 46개다. 무료 플랜의 한도는 1,000개다(위 "지우는 순서"의 문서).
- 변경 기록 전체를 한 번 읽는다. 기록이 많아졌는데 한 시간마다 실행한다면 하루에 읽는 행의 한도(무료 플랜 500만)를 확인한다. 글을 없애는 데는 하루 한 번이면 충분하다.
- 위의 Time Travel로 DB를 되돌리면 없앤 글도 돌아온다. 다음 실행이 다시 없앤다. 전에 내보낸 DB 파일에 있는 글은 없애지 못한다.

### 알림

`src/jobs/notify.ts`의 `notify(db, { now, sender })`가 보낼 알림을 판정하고, 같은 알림을 일주일에 한 번만 보낸다. `scheduled`가 휴지통 비우기 다음에 부른다. 둘 중 하나가 실패해도 다른 하나는 돈다(`src/jobs/runSteps.ts`). 실패마다 이름과 메시지를 로그에 남기고, 끝에 하나면 그 에러를, 둘 다면 둘을 담은 `AggregateError`를 던져 실패한 실행으로 남긴다.

| 알림 | 보내는 때 |
| --- | --- |
| `blog_waiting` "블로그 대기 30일 넘음" | 정리 화면의 블로그 대기와 같은 사진이 한 장이라도 있을 때. 맨 위의 `블로그 대기` 폴더와 그 하위 폴더에 있고, 휴지통에 없고, 가져온 지(`imported_at`) 30일이 **넘었고**, 정리 화면에서 `blog_waiting`으로 다시 추천 안 함을 누르지 않은 사진이다. 정확히 30일이면 아직이다. 문구에 장 수를 담는다 |
| `backup_due` "백업할 때예요" | `backup_runs`의 가장 최근 `finished_at` 뒤 30일이 **넘었을** 때. 정확히 30일이면 아직이다. 기록이 한 번도 없으면 바로 보낸다. 문구에 지난 날수를 담고, `photo_count`는 비운다 |

기록이 없을 때 바로 보내는 건, 기록을 남기기 전에 한 백업은 서버가 알 수 없어서 백업이 없는 것과 구별하지 못해서다. 놓치는 것보다 한 번 더 백업하는 쪽을 골랐다. 그래서 알림을 실제로 보내기 시작하면 첫 실행에 백업 알림이 간다. 그 전에 `scripts/backup.sh`를 한 번 돌려 두면 오지 않는다.

- **일주일 제한**: 같은 종류를 보낸 지 7일이 안 됐으면 쉰다. 종류마다 따로 센다. 정확히 7일이면 다시 보낸다. 사이에 사진이 늘어도 쉰다.
- **시각**: `now`는 예약 실행이 잡힌 시각(`controller.scheduledTime`)이다. 실제로 돈 시각은 몇 초씩 흔들려서, 그걸로 세면 7일째 실행이 1초 모자라 하루 밀린다. 모든 계산이 UTC 밀리초라 서버의 시간대와 상관없다.
- **기록**: 보낸 알림은 `notification_sends`에 한 줄씩 더한다(`kind`, `sent_at`, `photo_count`). 한 실행에서 보낸 것은 batch 하나로 남긴다. 고치거나 지우지 않는다.
- **순서**: 보낸 뒤에 남긴다. 보내기가 실패하면 남기지 않아 다음 실행에서 다시 보낸다. 남기기가 실패하면 이번에 보낸 것이 모두 한 번 더 갈 수 있다. 놓치는 것보다 두 번 받는 쪽을 골랐다.
- **받을 기기**: `devices` 가운데 그 종류를 켠 기기에 하나씩 보낸다. 앱의 설정 이름과 서버의 종류 이름은 아래처럼 잇는다(`src/jobs/notify.ts`의 `DEVICE_SWITCH`).

| 알림 | 켜고 끄는 칸 |
| --- | --- |
| `backup_due` | `notify_backup` |
| `blog_waiting` | `notify_blog_waiting` |

- **보낸 것으로 치는 때**: 켠 기기 가운데 하나라도 받았으면 보낸 것으로 남긴다. 모든 기기에서 실패하면 남기지 않아 다음 실행에서 다시 보낸다. 일부 기기만 실패했으면 그 기기는 일주일 뒤 다음 알림을 받는다.
- **보낼 곳이 없을 때**: 푸시 키가 하나라도 비었거나(아래 "애플 푸시") 그 종류를 켠 기기가 없으면 규칙만 보고 로그에 "보낼 곳 없음"으로 남기며 `notification_sends`에는 쓰지 않는다. 보내지 않은 알림을 남기면 실제로 보내기 시작한 뒤 일주일을 쉬게 된다.
- 한 실행에 D1 쿼리를 최대 4개 쓴다(`test/notify.test.ts`의 "D1 쿼리 수"가 확인한다).

| 쿼리 | 개수 |
| --- | --- |
| 블로그 대기 세기 | 1 |
| 마지막 백업 보기 | 1 |
| 일주일 안에 보낸 종류와 받을 기기 보기(batch 하나) | 1 |
| 보낸 것 남기기와 받을 수 없는 기기 없애기(batch 하나) | 1 |

정기 실행 전체로는 휴지통 비우기 최대 45개, 알림 4개, `eraseDayMemos` 1개로 최대 50개다. D1 무료 플랜의 한도는 실행마다 1,000개라(2026-12-26 확인, 위 "지우는 순서") 여유가 크다. 알림 종류를 더하면 세는 쿼리가 하나씩 늘어나니 이 수와 `test/notify.test.ts`의 주석을 함께 고친다. 알림은 APNs로 외부 fetch를 해서 무료 플랜의 외부 하위 요청 50개 한도도 따로 받는다.

### 기기

서버 푸시를 받을 기기는 `devices`에 한 줄씩 있다(`migrations/0014_devices.sql`). 앱이 로그인한 뒤 APNs에서 받은 기기 토큰을 보낸다.

| 칸 | 값 |
| --- | --- |
| `id` | 앱이 설치될 때 한 번 만든 UUID. 소문자로 맞춘다. 토큰이 바뀌어도 같은 줄을 고친다 |
| `apns_token` | APNs 기기 토큰. 16진수 64~200자이고 소문자로 맞춘다. 같은 토큰은 한 줄만 둔다 |
| `apns_env` | `sandbox`(Xcode로 바로 설치한 앱) 또는 `production`(TestFlight, App Store). 그 밖의 값은 400이다 |
| `notify_backup`, `notify_blog_waiting` | 설정 탭의 서버 알림을 켜고 끈 값. 응답은 `true`/`false`, DB는 1/0이다 |
| `updated_at` | 서버가 마지막으로 등록을 받은 시각 |

- **앱 세션만**: 앱 세션과 로컬 설정의 localhost만 통과한다. 웹 세션은 403 `app_session_required`다. 막을 것이 아니라 통과시킬 것을 적어서, 세션 확인에 다른 우회가 생겨도 여기는 열리지 않는다.
- **같은 토큰은 하나**: 다른 id가 같은 토큰을 보내면 옛 줄을 지우고 새 id로 둔다. 다시 설치해 id만 바뀐 때라, 남기면 같은 폰에 두 번 보낸다.
- **토큰은 남기지 않는다**: 응답에 싣지 않고, 로그에도 찍지 않는다. 주소에 넣지 않으려고 본문으로 받는다.
- **지우기**: `POST /devices/:id/remove`가 이 기기의 줄만 없앤다. 사진이 아니라 보낼 곳이라 변경 기록을 남기지 않는다. 앱을 지우거나 토큰이 바뀌어 남은 옛 줄은 알림을 보낼 때 APNs가 410으로 답하면 그 실행의 기록 batch에서 함께 없앤다(위 "알림", 아래 "애플 푸시"). id가 아니라 토큰으로 지워서, 보내는 사이에 같은 id로 새 토큰을 등록했으면 그 줄은 남는다.

> **401로 세션이 끝난 폰의 줄은 남고, 그 폰에도 알림이 간다.** 앱은 세션이 없어 서버에서 지울 수 없고, 기기 토큰은 그대로 유효해서 APNs도 거절하지 않는다. 지금은 이대로 둔다.
>
> - **`updated_at`으로 거르지 않는 이유**: 앱은 로그인, 토큰 변경, 설정 변경 때만 다시 등록한다. 세션은 쓸 때마다 늘어나서(1년 sliding) 1년 넘게 등록하지 않고도 로그인이 살아 있을 수 있다. 지금 `updated_at`으로 거르면 쓰고 있는 폰의 백업 알림이 조용히 끊긴다. 백업 알림은 유일한 사본을 지키는 장치라 이쪽이 더 나쁘다.
> - **새는 것**: 알림 문구는 종류, 장 수, 지난 날수뿐이고 사진과 이름은 담지 않는다.
> - **폰을 잃어버렸을 때**: `SESSION_SECRET`을 바꾼 뒤 소유자가 그 기기의 줄을 직접 지운다(`docs/APPLE.md` "기기 줄 직접 지우기").
> - **후속**: 앱이 앞으로 올 때마다(하루 한 번까지) 등록을 다시 보내게 하면 `updated_at`이 마지막으로 쓴 때가 된다. 그 뒤 서버가 `updated_at`이 앱 세션 기간(1년)보다 오래된 기기를 건너뛰면 세션이 끝난 폰과 정확히 같아진다. 앱 쪽 변경을 기다린다.
- **앱이 다시 보내는 때**: 로그인한 뒤, 토큰이 바뀌었을 때, 설정 탭에서 서버 알림을 켜고 껐을 때, 지난번 등록이 실패해 앱으로 돌아왔을 때.

### 애플 푸시

`src/apns.ts`의 `ApnsSender`가 APNs에 토큰 인증으로 보낸다. `scheduled`는 `apnsSenderFor(env)`로 만든다.

| 값 | 넣는 곳 | 비어 있으면 |
| --- | --- | --- |
| `APNS_KEY_ID` | `wrangler.jsonc`의 vars(공개) | 보내지 않는다 |
| `APPLE_TEAM_ID` | `wrangler.jsonc`의 vars(공개) | 보내지 않는다 |
| `APNS_PRIVATE_KEY` | Worker secret(`docs/APPLE.md` 7번) | 보내지 않는다 |
| `APPLE_BUNDLE_ID` | 이미 vars. 푸시의 `apns-topic` | 보내지 않는다 |

하나라도 비면 알림은 판정만 한다. 로컬 설정은 일부러 비워 둔다.

- **보낼 곳**: 기기의 `apns_env`가 `sandbox`면 `api.sandbox.push.apple.com`, `production`이면 `api.push.apple.com`이다. 그 밖의 값은 보내지 않고 실패로 남긴다.
- **서명 토큰**: ES256 JWT(머리 `kid`, 본문 `iss`=팀 id, `iat`)를 WebCrypto로 서명한다. 만든 뒤 50분 동안 다시 쓴다. Apple은 20분보다 자주 만들면 429, 60분보다 오래 쓰면 403으로 거절한다. 같은 isolate에서 다음 예약 실행이 오면 같은 객체를 써서 토큰도 다시 쓴다. 403 `ExpiredProviderToken`이 오면 만든 지 20분이 넘었을 때만 버리고 다음에 새로 만든다.
- **요청**: `apns-push-type: alert`, `apns-priority: 10`, `apns-collapse-id`는 알림 종류다. 본문은 `{aps: {alert: {title, body}, sound: "default"}, kind}`다. `apns-expiration`은 보내지 않는다.

| 답 | 하는 일 |
| --- | --- |
| 200 | 받은 것 |
| 410(`Unregistered`, `ExpiredToken`) | 더는 받을 수 없는 기기. 그 줄을 없앤다 |
| 그 밖의 상태(400 `BadDeviceToken`, `DeviceTokenNotForTopic`, 403, 429, 5xx 등), 연결 실패 | 기기는 두고 `알림 보내기 실패(종류, 기기 <id>): APNs <상태> <이유>`를 로그에 남긴다. 모든 기기가 실패했으면 다음 실행에서 다시 보낸다 |

> **400 `BadDeviceToken`으로는 지우지 않는다.** Apple의 `BadDeviceToken`은 토큰이 틀린 것과 환경이 엇갈린 것을 가르지 않는다. 앱의 `apns_env`는 빌드 설정(`CHAENPICS_APNS_ENVIRONMENT`)을 손으로 맞춘 값이라, TestFlight로 바꾸며 이 값을 그대로 두면 멀쩡한 폰이 sandbox로 등록돼 이 답을 받는다. 그때 줄을 지우면 앱은 같은 값이면 다시 등록하지 않아 백업 알림이 조용히 끊긴다. 남겨 두면 매 실행 로그 한 줄이 남을 뿐이다.

- **로그에 남기지 않는 것**: 기기 토큰, 서명 토큰, 키. 기기는 id로만 남긴다. 연결 실패는 fetch의 에러 메시지에 주소(기기 토큰이 든 경로)가 섞일 수 있어서 호스트와 에러 이름만 남긴다.
- **HTTP/2**: APNs는 HTTP/2만 받는다. Worker의 `fetch`가 HTTP/2로 나가는지 Cloudflare 문서에는 없다. Worker용 APNs 라이브러리([`@fivesheepco/cloudflare-apns2`](https://www.npmjs.com/package/@fivesheepco/cloudflare-apns2))도 같은 `fetch`를 쓰고, Worker에서 APNs로 보냈다는 커뮤니티 글이 있지만 직접 본 것은 아니다. staging에서 보는 순서는 `docs/APPLE.md` "APNs에 닿는지 보기"에 있다.

### 백업

`scripts/backup.sh`가 D1(폴더, 태그, 메모, 고친 날짜 같은 사진 정보)을 SQL 파일로 남기고 R2를 맥의 외장 디스크로 복사한다. 둘 다 성공했을 때만 `POST /backups`로 서버에 남긴다. 위의 백업 알림이 이 기록을 본다.

아래 명령은 맥 기준이다. 윈도우에서는 Git Bash로 같은 스크립트를 돌리고, 설치부터 확인까지의 순서는 [docs/BACKUP-WINDOWS.md](../docs/BACKUP-WINDOWS.md)에 있다.

```bash
export CHAENPICS_BACKUP_SOURCE="<rclone remote 이름>:<버킷 이름>"
export CHAENPICS_BACKUP_DEST="/Volumes/<디스크>/chaenpics"   # 처음에 직접 만든다. APFS나 Mac OS 확장(HFS+) 디스크
export CHAENPICS_API_URL="http://localhost:8787"
# D1을 읽을 곳과 읽기 전용 토큰. 값은 키체인에서 바로 넣어 셸 기록에 남기지 않는다(아래 "D1 읽기 토큰")
export CHAENPICS_D1_ACCOUNT_ID="$(security find-generic-password -a "$USER" -s chaenpics-d1-account -w)"
export CHAENPICS_D1_DATABASE_ID="$(security find-generic-password -a "$USER" -s chaenpics-d1-database -w)"
export CHAENPICS_D1_TOKEN="$(security find-generic-password -a "$USER" -s chaenpics-d1-read-token -w)"
# 배포한 서버에 남길 때만. 비밀번호 관리자에서 셸 변수로 바로 넣고 셸 기록에 남기지 않는다(docs/APPLE.md 7번)
# read -rs CHAENPICS_BACKUP_TOKEN && export CHAENPICS_BACKUP_TOKEN
scripts/backup.sh --dry-run   # D1을 읽을 수 있는지와 받아 올 사진만 본다. 파일도 기록도 만들지 않는다
scripts/backup.sh
```

디스크에는 이렇게 쌓인다. D1 파일은 실행할 때마다 새로 생기고(몇 MB) 스크립트는 예전 파일을 치우지 않는다. 파일 이름의 시각은 읽기 시작한 UTC 시각이다.

```
/Volumes/<디스크>/chaenpics/
  d1/chaenpics-d1-2026-12-26T031500Z.sql
  originals/  live/  thumbs/
```

| 경우 | 하는 일 |
| --- | --- |
| D1과 복사 둘 다 성공 | 서버에 남기고 0으로 끝난다 |
| D1 실패(토큰, 네트워크, 읽는 사이에 줄 수가 바뀜, 표나 사진이 없는 DB, exFAT 디스크) | 사진 복사는 그대로 하고, 남기지 않고 1로 끝난다. 어느 쪽이 실패했는지 따로 적는다 |
| 사진이 0장인 새 서버 | 첫 사진을 올리기 전까지는 D1이 실패로 끝나 기록하지 않는다. 그동안 30일 백업 알림이 계속 온다 |
| D1 환경 변수가 비었거나 node가 없음 | 사진 복사도 하지 않는다. 환경 변수는 2, node는 1로 끝난다. 시작하기 전에 거르는 설정 문제라 고치고 다시 돌리면 된다 |
| 복사 실패 | 남기지 않고 1로 끝난다. 다시 실행하면 이미 받은 파일은 건너뛴다 |
| 복사는 됐는데 기록 실패(서버 꺼짐 등) | 1로 끝난다. 서버를 켜고 다시 실행한다 |
| 받을 폴더가 없음(디스크가 빠짐) | 아무것도 하지 않고 1로 끝난다. 그대로 돌리면 rclone이 내장 디스크의 `/Volumes` 아래에 같은 이름의 폴더를 만들어 채운다 |
| 환경 변수가 비었거나 모르는 인자 | 아무것도 하지 않고 2로 끝난다 |

- **D1이 실패하면 백업 전체를 실패로 본다.** 사진만 있으면 폴더, 태그, 메모, 고친 날짜와 위치(`*_override`)를 잃는다. 서버에 남기면 30일 동안 백업 알림이 오지 않으니, 되살릴 수 있는 백업이 다 있을 때만 남긴다. 그래도 사진 복사는 미루지 않는다. 사진은 다시 만들 수 없다.
- **D1을 사진보다 먼저 읽는다.** 사진은 휴지통 비우기 말고는 R2에서 없어지지 않아서, 먼저 읽은 D1에 있는 사진은 뒤이은 복사로 디스크에 온다. 반대 순서면 복사하는 사이에 올린 사진이 D1에만 있다.

- **원본과 영상의 백업본은 고쳐 쓰지 않는다.** 맨 위 폴더마다 따로 받는다.

| 폴더 | 키 | 받는 법 |
| --- | --- | --- |
| `originals/` | 원본의 내용 해시 | `--immutable`. 이미 받은 파일이 R2의 같은 이름 파일과 내용이 다르면 덮어쓰지 않고 오류("immutable file modified")로 멈춘다. 정상이면 일어나지 않으니, 멈추면 디스크의 파일을 지우지 말고 어느 쪽이 맞는지 본다 |
| `live/` | 영상의 내용 해시 | `--immutable` |
| `thumbs/` | 썸네일이 아니라 **원본의** 해시 | 덮어쓴다. 휴지통을 비운 뒤 같은 원본을 다시 올리면 바이트가 다른 썸네일이 같은 키에 들어가서, `--immutable`이면 그 뒤 백업이 매번 실패한다. 썸네일은 원본에서 다시 만들 수 있다 |

폴더 목록은 `src/storage.ts`가 키를 만드는 곳과 같아야 한다. 새 폴더가 생기면 스크립트의 목록에 더하고, `test/backupScript.test.ts`가 둘이 다르면 실패한다.
- **R2는 읽기만 한다.** `rclone copy`는 디스크에 없거나 달라진 파일만 받고 어느 쪽 파일도 없애지 않는다. `sync`는 R2에서 없어진 파일을 디스크에서도 없애서, 코드 실수로 R2에서 사라진 사진이 백업에서도 사라진다. 그래서 쓰지 않는다(`test/backupScript.test.ts`가 확인한다).
- **rclone의 R2 키는 읽기 전용으로 만든다**(Cloudflare의 Object Read only). 이 스크립트는 쓰기 권한이 필요 없다.
- **끝난 시각은 서버가 받은 때다.** 스크립트는 시각을 보내지 않는다. 맥의 시계가 앞서 있으면 미래 시각이 남아 백업 알림이 오래 오지 않아서다.
- **배포한 서버에는 `BACKUP_TOKEN`으로 남긴다.** `CHAENPICS_BACKUP_TOKEN`이 있으면 `Authorization: Bearer`로 보낸다. 인자가 아니라 표준 입력의 헤더(`curl -H @-`)로 넘겨서 `ps`에 보이지 않는다. 이 토큰은 `POST /backups` 하나만 통과한다.
- 버킷 이름, 폴더, 서버 주소는 레포에 적지 않는다. rclone 설정(`rclone config`)과 셸의 환경 변수에 둔다.

백업이 온전한지 확인하고 디스크에서 사진을 꺼내 열어 보는 순서는 [docs/BACKUP.md](../docs/BACKUP.md)에 있다. 확인은 `scripts/verify-backup.ts`가 서버의 사진 목록과 백업 폴더의 원본, 라이브 영상을 크기와 SHA-256으로 견준다. 디스크와 서버 어느 쪽에도 쓰지 않고, R2에 다시 올리는 기능은 없다.

#### D1 내보내기

`api/backup/exportD1.ts`가 Cloudflare API의 D1 `/raw`로 읽는다. Node만 있으면 되고 `npm ci`는 필요 없다.

- **`wrangler d1 export`를 쓰지 않는다.** 그 API는 D1 Write 권한을 요구한다([Cloudflare 문서](https://developers.cloudflare.com/api/resources/d1/subresources/database/methods/export/)). 맥에는 읽기 토큰만 둔다(소유자 결정 2026-12-26). 게다가 내보내는 동안 DB가 다른 요청을 받지 못한다.
- **보내는 SQL은 코드에 고정한 읽기 문장뿐이다.** `sqlite_master` 조회, `PRAGMA table_info`, 표마다 `SELECT`. 인자나 환경 변수로 SQL을 받지 않고, 이 모양이 아니거나 `;`로 다른 문장을 이은 문장은 보내기 전에 멈춘다(`test/exportD1.test.ts`가 확인한다).
- **빈 백업을 성공으로 남기지 않는다.** `folders`, `photos`, `tags` 표가 없거나 사진이 0장이면 실패한다. 응답의 `results.columns`, `results.rows`가 배열이 아니어도 실패한다. 빈 값으로 넘기면 표 없는 파일이 생기고 서버에 백업 기록이 남아 30일 동안 알림이 오지 않는다.
- **표마다 따로 읽는다. 그래서 표끼리 시점이 다를 수 있다.** 백업하는 동안 앱과 웹에서 사진을 올리거나 고치지 않는다. 표를 다 읽은 뒤 줄 수를 다시 세어 다르면 실패로 끝낸다. 줄 수가 같은 수정(값만 바뀜)은 이걸로 잡지 못한다.
- **쪽은 `rowid` 순서로 나눈다.** 앞 쪽의 마지막 `rowid`보다 큰 것부터 500줄씩 읽어서 OFFSET처럼 밀려 빠지거나 두 번 읽히는 줄이 없다. `rowid`도 글자로 받아 2^53을 넘어도 어긋나지 않는다.
- **값은 SQLite의 `quote()`로 받는다.** 따옴표가 든 글, BLOB, 실수, 2^53을 넘는 정수가 그대로 되살아난다.
- 파일 첫머리에 읽은 `database_id`와 사진 장 수를 적는다.
- 파일은 `.partial`에 쓰고 다 쓰면 최종 이름으로 링크를 건다. 같은 이름이 이미 있으면 덮어쓰지 않고 실패한다. exFAT, FAT 디스크는 링크를 만들 수 없어 실패하므로 백업 디스크는 APFS나 Mac OS 확장(HFS+), 윈도우는 NTFS로 포맷한다. D1 내부 표(`_cf_KV`)와 `sqlite_` 표는 넣지 않는다. `d1_migrations`는 넣는다.

#### D1 읽기 토큰

소유자가 Cloudflare 대시보드에서 한 번 만든다. 토큰, 계정 id, DB id는 레포, `.env`, 셸 기록에 남기지 않는다.

1. **Manage account → Settings → Account API tokens**에서 계정 소유 토큰을 만든다. 사용자 토큰(프로필 → API tokens)보다 이쪽이 한 계정에만 묶인다.
2. 권한은 **Account / D1 / Read** 하나만 둔다. D1 Edit, R2, Workers 같은 다른 권한은 넣지 않는다.
3. 대상은 이 계정 하나만 둔다.
4. 만료는 1년으로 두고, 끝나기 전에 새로 만든다.
5. 집 IP가 고정이면 **Client IP address filtering**으로 그 IP만 허용한다. 고정이 아니면 넘긴다.
6. 만든 값을 키체인에 넣는다. `-w`를 맨 끝에 두면 값을 화면에 보이지 않게 묻는다. 계정 id와 DB id(`wrangler d1 list`의 그 DB 줄)도 같은 방법으로 넣는다.

```bash
security add-generic-password -a "$USER" -s chaenpics-d1-read-token -w
security add-generic-password -a "$USER" -s chaenpics-d1-account -w
security add-generic-password -a "$USER" -s chaenpics-d1-database -w
```

> **토큰을 DB 하나로 좁힐 수 없다.** Cloudflare 문서(2026-12-26 확인)에서 토큰의 대상은 계정 단위이고 D1 데이터베이스를 고르는 칸이 없다. 이 토큰은 같은 계정의 다른 D1(staging과 prod)도 읽을 수 있다. 읽기만 되니 지우거나 바꿀 수는 없다. 샜다고 의심되면 대시보드에서 바로 지우고 새로 만든다.
>
> 그래서 `CHAENPICS_D1_DATABASE_ID`에 staging id를 넣어도 백업이 되고 prod 서버에 기록이 남는다. 처음 설정했을 때와 id를 바꿨을 때 `scripts/backup.sh --dry-run`의 `photos` 줄 수가 앱에 보이는 사진 수와 맞는지 본다.

**읽기 전용인지 확인한다.** 만든 직후 한 번, 마이그레이션 기록의 한 줄에 같은 값을 다시 쓰는 문장을 보내 본다. 내용은 그대로다.

```bash
printf 'Authorization: Bearer %s\n' "$CHAENPICS_D1_TOKEN" | curl --silent -H @- -H 'content-type: application/json' \
  --data '{"sql":"UPDATE d1_migrations SET name = name WHERE id = 1"}' \
  "https://api.cloudflare.com/client/v4/accounts/$CHAENPICS_D1_ACCOUNT_ID/d1/database/$CHAENPICS_D1_DATABASE_ID/raw"
```

| 응답 | 뜻 |
| --- | --- |
| `"success": false`, 코드 7500, "You do not have permission to perform this operation." | 읽기 전용이다. 쓰면 된다 |
| `"success": true`이고 `changes`가 1 | 쓰기 권한이 있다. 멈추고 토큰을 지운 뒤 권한을 다시 고른다 |

> 줄을 0개 쓰는 문장(`INSERT INTO ... SELECT ... WHERE 0` 같은 것)으로는 가리지 못한다. D1 Read만 가진 토큰에서도 `"success": true`, `changes` 0이 와서 맞는 토큰을 쓰기 토큰으로 잘못 판정한다(2026-12-26 staging에서 확인). 권한은 실제로 줄을 바꾸려 할 때 검사되는 것으로 보인다(응답 차이에서 짐작한 것이다).
>
> 없는 표에 쓰는 문장(`... FROM 없는_표`)도 안 된다. SQLite는 권한을 보기 전에 표부터 찾아서, 읽기 전용이어도 "no such table"이 올 수 있다.

#### D1 되살리기

백업 파일은 빈 DB에 그대로 넣는 SQL이다. 표를 만들고, 줄을 넣고, 색인을 만든다. 쓰고 있는 로컬 DB(`api/.wrangler`)와 섞이지 않게 새 폴더에 넣는다.

```bash
cd api
f="/Volumes/<디스크>/chaenpics/d1/chaenpics-d1-<시각>.sql"
npx wrangler d1 execute DB --local --persist-to /tmp/chaenpics-restore --file "$f" -y
npx wrangler d1 execute DB --local --persist-to /tmp/chaenpics-restore --command "SELECT count(*) FROM photos"
npx wrangler dev --local --persist-to /tmp/chaenpics-restore   # 앱의 Local 빌드나 웹으로 폴더와 태그를 본다
```

> **되살린 뒤에는 늘 `npx wrangler d1 migrations apply DB --local --persist-to /tmp/chaenpics-restore`를 한 번 더 돌린다.** 백업은 그때의 `CREATE TABLE`과 색인을 그대로 써서, 그 뒤에 더한 칸과 색인이 없는 옛 표가 생긴다. 새 서버는 없는 칸을 "no such column"으로 읽지 못하고(예: 0016의 `edit_json`, 0017의 `deleted_at`), 바꾼 색인은 옛 규칙으로 남는다(0017 전이면 지운 폴더와 같은 이름을 만들 수 없다). 백업에 `d1_migrations`가 들어 있어 그 뒤의 마이그레이션만 돌고, 이미 최신이면 아무것도 하지 않는다.

> **백업 파일에는 `environment` 표의 줄도 들어 있다.** 다른 환경의 D1에 되살리면 원래 환경의 이름이 따라간다. 예를 들어 prod 백업을 staging D1에 넣으면 DB는 `prod`, 버킷은 `staging`이라 비우기가 멈춘다. 지우지 않는 쪽으로 멈추니 안전하지만, 되살린 환경에서 비우기를 쓰려면 그 줄을 없애고 그 환경의 이름을 다시 넣는다(`docs/STAGING.md` 12번).

이 로컬 서버의 R2는 비어 있어 사진은 보이지 않는다. 사진은 디스크의 `originals/`에 내용 해시 이름으로 있고, D1의 `r2_key`가 그 이름이다. `sqlite3 /tmp/chaenpics.db < "$f"`로도 열 수 있다.

### 배포하기 전에 할 것 (#18)

- 파일 내려받기를 실제 R2에서 확인한다. `response-content-type`을 따르는지, 받는 중에 만료돼도 끝까지 오는지, `Authorization`이 함께 오면 거절하는지를 본다.
- 정기 실행에는 로그인 확인이 없다. `triggers.crons`를 켜면 그 환경의 사진을 바로 지우므로 이 목록의 나머지를 끝낸 뒤 켠다. staging은 소유자가 손으로 확인한 뒤 하루 한 번으로 켠다(`docs/STAGING.md` 11번). prod는 아래 "prod 정기 실행을 켜기 전"을 끝낸 뒤 따로 켠다.
- 휴지통 비우기는 별도 Worker로 나누지 않는다(소유자 결정 2026-12-26). 나눠도 API Worker가 업로드 주소에 서명하는 R2 키(Object Read & Write)로 지울 수 있어서 권한이 실제로 갈리지 않는다. 이유는 `docs/STAGING.md` 11번 "휴지통 비우기를 한 Worker에 두는 이유"에 있다.
- 비우는 Worker가 DB와 같은 환경의 버킷에 연결됐는지는 위 "환경 이름 확인"이 실행마다 본다. 다른 버킷에 같은 키의 파일이 있어도(staging에 복사한 사진 등) 두 쪽의 이름이 다르면 맡기 전에 멈춘다. 이름을 넣는 순서는 `docs/STAGING.md` 12번이고, prod도 같은 명령에 이름만 `prod`로 바꿔 쓴다. 이름을 넣기 전에 배포해도 비우기만 멈추고 나머지는 그대로 돈다.
- Worker가 아는 환경 이름은 지금 `LOCAL_DEV` 하나로만 가린다(local인지 아닌지). staging과 prod를 Worker도 구분하게 하려면 `wrangler.jsonc`의 환경마다 `ENVIRONMENT` 같은 var를 더해야 한다. 새 설정이라 이번에는 넣지 않았다.
- 잠긴 사진을 staging에서 비워 봤다(2026-12-26). Worker 바인딩은 잠긴 파일 하나를 지우면 `delete: The object is locked by the bucket policy. (10069)`를 던진다. 이 거절만 지우지 않은 것이 분명하다고 보고, 결과를 모르는 지우기는 원본이 보여도 복구를 막아 두고 다음 실행이 이어서 지운다(소유자 결정 2026-12-20, 위 "지우기 요청의 결과를 셋으로 나눈다"). 그래서 늦게 적용된 지우기가 복구한 사진의 원본을 지우는 일은 없다.
- 알림을 실제로 보내려면 푸시 키 세 값(위 "애플 푸시")을 넣고, staging에서 APNs에 닿는지 먼저 본다(`docs/APPLE.md` "APNs에 닿는지 보기"). 키가 비어 있으면 `scheduled`는 알림을 판정만 한다.
- 원본이 정말 없는 사진(`original_missing`)을 휴지통에서 없애는 방법을 정한다. 지금은 비워도 계속 남는다.
- 정기 실행 간격은 하루 한 번, 한국 시각 새벽 4시다(`0 19 * * *`, cron은 UTC로 적는다. 소유자 결정 2026-12-26). staging에만 켜고, `test/safety.test.ts`가 다른 환경에 들어가면 실패한다. 알림 때문에 지킬 것이 둘 있다.
  - 간격은 20분 이상으로 둔다(하루 한 번이라 지킨다). 예약 실행은 대개 새 isolate에서 돌아 APNs 서명 토큰을 실행마다 새로 만든다. Apple은 20분보다 자주 만들면 429 `TooManyProviderTokenUpdates`로 거절한다.
  - APNs가 받은 뒤 응답 전에 연결이 끊기면(fetch가 던지면) 보낸 기록이 남지 않아 다음 실행에서 한 번 더 간다. `apns-collapse-id`로 폰에 쌓이지는 않지만 소리와 배너는 다시 뜬다. 간격이 짧을수록 그 사이가 짧다.
- 휴지통 비우기의 장 수와 간격: 한 번에 25장이라 밀린 사진을 비우는 데 걸리는 시간이 간격에 따라 크게 다르다. 잠긴 사진도 한 번의 장 수에 들어가므로 실제로는 더 걸릴 수 있다. 지금은 하루 한 번이라 **정기 실행은 하루에 25장까지만 비운다.** 한꺼번에 많이 버리면 30일이 지나도 며칠에 걸쳐 지워진다. 더 빨리 비울 일이 생기면 간격을 다시 정한다.

| 간격 | 하루에 비우는 장 수 | 1,000장 | 5,000장 |
| --- | --- | --- | --- |
| 하루 한 번 | 25장 | 40일 | 200일 |
| 한 시간마다 | 600장 | 40시간 | 200시간(약 8일) |
