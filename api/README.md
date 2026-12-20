# 로컬 서버

Cloudflare Worker + D1 + R2. 지금은 로컬에서만 돈다. 로그인이 없어서 `localhost`가 아닌 주소로 온 요청은 모두 거절한다.

이 주소 검사를 배포 환경의 인증으로 쓰면 안 된다. `wrangler dev`에서는 `MF-Original-URL` 헤더로 Worker가 보는 주소를 바꿀 수 있어서, 포트에 닿는 사람은 검사를 통과한다. 배포하기 전에 로그인(#18)이 있어야 한다.

```bash
npm ci
npm run db:setup   # 마이그레이션과 시드. 이미 있는 행은 그대로 둔다
npm run dev        # http://localhost:8787
npm test
```

받은 편지함은 시드가 아니라 마이그레이션이 만든다. 실제 DB에도 처음부터 있어야 해서다. 그래서 로컬에서 받은 편지함의 `updated_at`은 목데이터가 아니라 마이그레이션한 시각이다.

처음 상태로 돌리려면 `.wrangler/`를 지우고 `db:setup`을 다시 실행한다.

시드는 `ios/Chaenpics/Resources/MockData/library.json`을 그대로 읽는다. 목데이터는 그 파일에서만 고친다.

## 라우트

응답의 키와 형식은 `library.json`과 같다. 시각은 초까지만 있는 UTC(`2026-10-02T14:30:00Z`)로 주고받는다.

| 요청 | 하는 일 |
| --- | --- |
| `GET /folders` | 폴더 전체 |
| `GET /folders/inbox` | `{id}`. 새로 가져온 사진이 들어오는 폴더 |
| `POST /folders` | `{name, parent_id}`. 맨 위 폴더는 `parent_id`가 `null`이다 |
| `GET /folders/:id/photos` | 그 폴더에 바로 든 사진. 휴지통 사진은 뺀다 |
| `GET /photos/trash` | 휴지통 사진 전체. 최근에 버린 것부터 |
| `GET /photos/:id` | 사진 한 장. 휴지통 사진도 준다 |
| `PATCH /photos` | `{photos: [{id, set}], confirmed_count}`. 사진마다 다른 값을 줄 수 있다 |
| `POST /photos/trash` | `{photo_ids, confirmed_count}` |
| `POST /photos/restore` | `{photo_ids, confirmed_count}` |
| `POST /photos/purge` | `{photo_ids, confirmed_count}`. "지금 비우기". 되돌릴 수 없다 |
| `POST /changes/:id/undo` | `{confirmed_count}`. 수정, 휴지통, 복구를 `change_id`로 되돌린다. 한 장이면 `{}`를 보낸다 |
| `POST /uploads` | `{sha256, file_name}`. 올릴 주소를 준다 |
| `POST /photos` | 업로드가 끝난 사진을 기록한다 |

`set`으로 바꿀 수 있는 값은 `folder_id`, `favorite`, `film_stock`, `roll_no`, `taken_at_override`, `location_override`, `place_name`이다.

되돌리기를 포함해 두 장 이상이면 사용자가 확인한 장 수를 `confirmed_count`로 보낸다. 없거나 실제 장 수와 다르면 아무것도 바꾸지 않고 409와 `target_count`를 준다.

되돌리려는 사진 중 그 뒤에 같은 값이 또 바뀐 것이 있으면 전부 되돌리지 않고 409 `changed_later`와 그 사진의 id를 준다. 장 수 확인보다 먼저 알린다.

폴더 이름은 앞뒤 공백을 빼고 NFC로 맞춰 저장한다. 같은 위치에 그 이름이 있으면 409 `folder_name_taken`, 비었으면 400 `folder_name_empty`다.

이름은 맞춘 뒤 100자까지다. 유니코드 코드 포인트로 세고(Swift의 `unicodeScalars.count`), 넘으면 400 `folder_name_too_long`과 `max_length`를 준다. 맞추기 전 이름이 UTF-16으로 1,000을 넘어도 같은 오류다. 앱이 이름을 맞춰서 보내면 100자만 확인하면 된다.

사진이 폴더에 들어오거나 나가면 그 폴더의 `updated_at`이 바뀐다. 휴지통에 있는 사진은 폴더에 없는 것으로 본다. 부모 폴더의 시각은 바꾸지 않는다.

본문은 `application/json`만 받고 1,900,000바이트까지다. 한 번에 바꿀 수 있는 사진은 5,000장이다. `exif_json`은 500,000바이트까지다.

지우는 중인 사진이 하나라도 섞이면 수정, 휴지통, 복구, 되돌리기는 아무것도 바꾸지 않고, `POST /uploads`와 `POST /photos`도 있는 사진이라고 답하지 않는다. 모두 409 `photo_purging`과 `photo_ids`를 준다.

에러는 `{"error": "photo_not_found", "photo_ids": [...]}`처럼 온다. 앱은 `error`로 구분한다.

## 업로드

1. `POST /uploads`에 해시와 파일 이름을 보낸다.
2. `status`가 `exists`면 이미 기록된 사진이다. R2의 원본까지 확인한 것은 아니다. 함께 온 `photo.deleted_at`이 있으면 휴지통에 있는 사진이라 30일이 지나면 지워진다.
3. `upload`면 `uploads`의 `original`, `thumb_sm`, `thumb_lg`를 각각 올린다. `null`은 이미 올라간 파일이다.
4. 받은 `method`, `url`, `headers`를 그대로 쓴다. 헤더도 서명에 들어가서 빠지면 403이다. 412는 같은 파일이 이미 있다는 뜻이라 성공으로 본다.
5. 세 파일이 모두 올라간 뒤 `POST /photos`로 기록한다. 폰에 있는 원본의 `md5`를 함께 보낸다. 이미 기록된 사진이어도 R2에 있는 원본을 확인해서, 없거나 크기나 md5가 다르면 409다.

SHA-256이 아니라 md5로 비교하는 이유는 서명된 주소로 올린 파일의 SHA-256이 R2 정보에 남지 않아서다. 로컬 R2에서 확인한 사실이고, 실제 R2는 #18에서 확인한다.

같은 내용이 확장자만 다르게 오면 이미 올라간 원본을 쓴다. 원본이 올라오기 전에 확장자가 다른 주소를 둘 다 발급받으면 원본이 두 벌 생길 수 있다.

### 폰의 원본을 지우기 전에 지킬 것 (#15)

- `POST /uploads`의 `exists`만 믿고 폰의 원본을 지우지 않는다. `POST /photos`까지 성공한 사진만 지운다.
- `POST /photos`가 성공해도 응답에 `deleted_at`이 있으면 지우지 않는다. 휴지통에 있는 사진이라 30일이 지나거나 사용자가 비우면 R2에서도 지워진다.
- `sha256`과 `md5`는 실제로 올린 바로 그 바이트에서 계산한다.
- 폰의 원본을 지우기 직전에, 올린 뒤로 원본이 바뀌지 않았는지 확인한다.

로컬 R2도 서명된 주소를 받는다. wrangler의 실험 기능인 `local_dev.experimental_s3_credentials`를 쓰므로 wrangler를 올릴 때 업로드 테스트를 확인한다.

## 휴지통 비우기

R2의 파일을 지우는 코드는 `src/jobs/purgeTrash.ts` 하나다. 정기 실행과 "지금 비우기"가 같은 코드를 거친다.

### 지우는 조건

버린 지 30일이 **넘은** 사진만 지운다. 정확히 30일(2,592,000초)이면 아직 지우지 않고, 1초라도 넘으면 지운다. 시각은 UTC 초로 바꿔 비교하므로 밀리초나 시간대 표기가 달라도 결과가 같다. 읽을 수 없는 시각이면 지우지 않는다.

"지금 비우기"를 확인한 사진은 30일을 기다리지 않는다. 요청은 `purge_requested_at`에 남고, 복구하면 취소된다.

### 지우는 순서

```
표시(purge_run_id) → 다시 읽기 → 원본 → 원본이 없는지 확인 → 썸네일 → 썸네일이 없는지 확인 → 사진 정보와 purge_log
```

| 멈추거나 실패한 때 | 사진의 상태 | 다음 실행 |
| --- | --- | --- |
| 원본이 남아 있는 것을 확인함(버킷 잠금 등) | 표시를 풀고 휴지통에 남음. 복구할 수 있음 | 바로 다시 시도 |
| 그 밖의 모든 때 | 표시가 남아 복구할 수 없음. 원본이 없을 수 있어서다 | 표시한 지 1시간이 지나면 이어서 지움 |

1시간을 기다리는 이유는 먼저 온 실행이 아직 지우는 중일 수 있어서다. 한 실행은 5분이 지나면 R2에 새로 지우기를 요청하지 않는다.

한 번에 100장까지 처리한다. R2 요청 500번, D1 문장은 batch 안까지 모두 세어 40개 안쪽이라 Worker 무료 플랜의 한도(1,000번, 50개)보다 적다. 오래 시도하지 않은 사진부터 맡아서, 잠긴 사진이 많아도 나머지가 밀리지 않는다.

### 휴지통 화면이 쓰는 것

`GET /photos/trash`는 사진마다 아래 값을 더해 준다. 다른 라우트의 사진 응답에는 없다.

| 값 | 뜻 |
| --- | --- |
| `purge_requested_at` | "지금 비우기"를 누른 시각. 값이 있는데 사진이 남아 있으면 다음 실행에서 지워진다 |
| `purging` | `true`면 지우는 중이라 복구할 수 없다 |
| `purge_error` | 마지막 실행이 다 지우지 못한 이유. 아래 `reason`과 같다 |

`POST /photos/purge`에는 화면에 보인 사진의 id를 보낸다. 그래서 확인한 뒤 휴지통에 들어온 사진은 지워지지 않는다. 다른 작업과 달리 한 장이어도 `confirmed_count`가 필요하다.

```json
{
  "purged_photo_ids": ["..."],
  "failed": [{ "photo_id": "...", "reason": "original_remains" }],
  "not_attempted_count": 0
}
```

| `reason` | 뜻 | 복구 |
| --- | --- | --- |
| `original_remains` | 원본이 남아 있다. 올린 지 30일이 안 돼 잠긴 사진이면 잠금이 풀린 뒤 지워진다 | 할 수 있음 |
| `unconfirmed` | 파일이 지워졌는지 확인하지 못했다 | 할 수 없음 |
| `thumbs_remain` | 원본은 지웠고 썸네일이 남았다 | 할 수 없음 |
| `record_failed` | 파일은 다 지웠고 사진 정보가 남았다 | 할 수 없음 |

`not_attempted_count`는 요청을 남겼지만 이번에 시도하지 않은 장 수다. 100장을 넘었거나 다른 실행이 지우는 중이면 생긴다. 그대로 두면 정기 실행이 지우고, 바로 이어서 지우려면 `GET /photos/trash`를 다시 읽어 남은 사진으로 또 보낸다. 응답을 받지 못했어도 요청은 남았을 수 있으니 목록을 다시 읽는다.

| 거절 | 언제 |
| --- | --- |
| 409 `confirmation_required`, `target_count` | 장 수가 없거나 다름 |
| 409 `not_in_trash`, `photo_ids` | 그사이 복구한 사진이 섞임 |
| 404 `photo_not_found`, `photo_ids` | 이미 다 지워진 사진이 섞임 |

거절하면 아무것도 지우지 않고 요청도 남기지 않는다.

### 정기 실행

코드만 있고 켜져 있지 않다. 로컬에서는 `npm run dev`를 띄운 뒤 직접 부른다. 로컬 DB와 R2만 바뀐다.

```bash
curl http://localhost:8787/cdn-cgi/handler/scheduled
```

### 배포하기 전에 할 것 (#18)

- 로그인을 먼저 붙인다. `localhost` 검사는 인증이 아니라서 그대로 열면 누구나 비우기를 부를 수 있다.
- 지우기 권한을 purge 전용으로 나눈다. 지금은 앱의 라우트와 정기 실행이 한 Worker라 바인딩도 하나다. 별도 Worker로 나누면 `POST /photos/purge`는 요청만 남기고 지우기는 그쪽이 맡으면 된다.
- 비우는 Worker가 DB와 같은 환경의 버킷에 연결됐는지 사람이 확인한다. 다른 버킷이면 원본이 없는 것으로 보고 사진 정보만 지운다.
- 잠긴 사진을 staging에서 비워 본다. Cloudflare 문서는 S3 API로 잠긴 파일 하나를 지우면 409, 여러 개를 지우면 200이 온다고 한다. Worker 바인딩은 어떻게 오는지 적혀 있지 않다. 어느 쪽이든 원본이 남았으면 지우지 않은 것으로 다루지만 실제 R2에서 본 것은 아니다.
- 실패한 것으로 본 지우기가 나중에 적용되는 일이 없는지도 같이 본다. 표시를 푼 뒤에 원본이 지워지면 원본 없는 사진을 복구하게 된다.
- 정기 실행 간격을 정해 `triggers.crons`를 켠다. 한 번에 100장이라 하루 한 번이면 1,000장을 비우는 데 열흘이 걸린다.
