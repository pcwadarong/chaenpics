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
| `GET /photos/:id` | 사진 한 장. 휴지통 사진도 준다 |
| `PATCH /photos` | `{photos: [{id, set}], confirmed_count}`. 사진마다 다른 값을 줄 수 있다 |
| `POST /photos/trash` | `{photo_ids, confirmed_count}` |
| `POST /photos/restore` | `{photo_ids, confirmed_count}` |
| `POST /changes/:id/undo` | `{confirmed_count}`. 위 세 작업을 `change_id`로 되돌린다. 한 장이면 `{}`를 보낸다 |
| `POST /uploads` | `{sha256, file_name}`. 올릴 주소를 준다 |
| `POST /photos` | 업로드가 끝난 사진을 기록한다 |

`set`으로 바꿀 수 있는 값은 `folder_id`, `favorite`, `film_stock`, `roll_no`, `taken_at_override`, `location_override`, `place_name`이다.

되돌리기를 포함해 두 장 이상이면 사용자가 확인한 장 수를 `confirmed_count`로 보낸다. 없거나 실제 장 수와 다르면 아무것도 바꾸지 않고 409와 `target_count`를 준다.

되돌리려는 사진 중 그 뒤에 같은 값이 또 바뀐 것이 있으면 전부 되돌리지 않고 409 `changed_later`와 그 사진의 id를 준다. 장 수 확인보다 먼저 알린다.

폴더 이름은 앞뒤 공백을 빼고 NFC로 맞춰 저장한다. 같은 위치에 그 이름이 있으면 409 `folder_name_taken`, 비었으면 400 `folder_name_empty`다.

이름은 맞춘 뒤 100자까지다. 유니코드 코드 포인트로 세고(Swift의 `unicodeScalars.count`), 넘으면 400 `folder_name_too_long`과 `max_length`를 준다. 맞추기 전 이름이 UTF-16으로 1,000을 넘어도 같은 오류다. 앱이 이름을 맞춰서 보내면 100자만 확인하면 된다.

사진이 폴더에 들어오거나 나가면 그 폴더의 `updated_at`이 바뀐다. 휴지통에 있는 사진은 폴더에 없는 것으로 본다. 부모 폴더의 시각은 바꾸지 않는다.

본문은 `application/json`만 받고 1,900,000바이트까지다. 한 번에 바꿀 수 있는 사진은 5,000장이다. `exif_json`은 500,000바이트까지다.

에러는 `{"error": "photo_not_found", "photo_ids": [...]}`처럼 온다. 앱은 `error`로 구분한다.

## 업로드

1. `POST /uploads`에 해시와 파일 이름을 보낸다.
2. `status`가 `exists`면 이미 기록된 사진이다. R2의 원본까지 확인한 것은 아니다. 함께 온 `photo.deleted_at`이 있으면 휴지통에 있는 사진이라 30일 뒤 지워진다.
3. `upload`면 `uploads`의 `original`, `thumb_sm`, `thumb_lg`를 각각 올린다. `null`은 이미 올라간 파일이다.
4. 받은 `method`, `url`, `headers`를 그대로 쓴다. 헤더도 서명에 들어가서 빠지면 403이다. 412는 같은 파일이 이미 있다는 뜻이라 성공으로 본다.
5. 세 파일이 모두 올라간 뒤 `POST /photos`로 기록한다. 폰에 있는 원본의 `md5`를 함께 보낸다. 이미 기록된 사진이어도 R2에 있는 원본을 확인해서, 없거나 크기나 md5가 다르면 409다.

SHA-256이 아니라 md5로 비교하는 이유는 서명된 주소로 올린 파일의 SHA-256이 R2 정보에 남지 않아서다. 로컬 R2에서 확인한 사실이고, 실제 R2는 #18에서 확인한다.

같은 내용이 확장자만 다르게 오면 이미 올라간 원본을 쓴다. 원본이 올라오기 전에 확장자가 다른 주소를 둘 다 발급받으면 원본이 두 벌 생길 수 있다.

### 원본을 지우기 전에 지킬 것 (#13, #15)

- `POST /uploads`의 `exists`만 믿고 폰의 원본을 지우지 않는다. `POST /photos`까지 성공한 사진만 지운다.
- `POST /photos`가 성공해도 응답에 `deleted_at`이 있으면 지우지 않는다. 휴지통에 있는 사진이라 30일 뒤 R2에서도 지워진다.
- `sha256`과 `md5`는 실제로 올린 바로 그 바이트에서 계산한다.
- 폰의 원본을 지우기 직전에, 올린 뒤로 원본이 바뀌지 않았는지 확인한다.

로컬 R2도 서명된 주소를 받는다. wrangler의 실험 기능인 `local_dev.experimental_s3_credentials`를 쓰므로 wrangler를 올릴 때 업로드 테스트를 확인한다.
