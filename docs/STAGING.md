# staging 만들기 (Cloudflare)

이슈 #18의 Cloudflare 부분을 실제로 만드는 순서다. 소유자가 자기 맥에서 `npx wrangler login`을 한 뒤 위에서부터 차례로 실행한다.
레포의 설정(`api/wrangler.jsonc`의 `env.staging`)은 이 순서대로 만든 것에 맞춰 두었고, 실제 값은 레포에 넣지 않는다.

Sign in with Apple은 유료 Apple 계정이 생긴 뒤에 따로 붙인다. Apple Developer 사이트에서 만들 값은 [APPLE.md](APPLE.md)에 있다. 배포한 서버는 로그인 세션이 없는 요청을 모두 401 `unauthorized`로 거절해서, 로그인(APPLE.md "남은 구현" 1, 2)이 붙기 전에는 앱으로 올리고 지우는 확인을 할 수 없다. 이 문서에서는 만들기, 잠금 확인, 배포와 예약 실행 켜기(11번), 환경 이름 적기(12번)까지 한다.

## 먼저 알아 둘 것

> **staging에는 가짜 사진만 올린다.** 버킷 잠금을 걸면 올린 파일은 30일 동안 소유자 본인도 지울 수 없다. 실제 사진을 실수로 올리면 30일 동안 그대로 남는다. 시험 파일은 아래처럼 직접 만든 글자 파일이나 목데이터 이미지만 쓴다(AGENTS.md 0-8).

> **R2를 처음 켤 때 결제 수단 등록을 요구할 수 있다.** 무료 한도(저장 10GB) 안에서 쓰더라도 대시보드의 R2 화면에서 결제 정보를 먼저 넣으라고 할 수 있다. Workers와 D1은 무료 플랜으로 된다.

> **prod는 이 문서로 만들지 않는다.** staging에서 아래 "다 했는지 보기" 중 업로드, 휴지통, 복구, 앱이 받은 주소로 지우기 거절이 끝난 뒤 [PROD.md](PROD.md)의 순서로 따로 연다. 백업 복원과 예약 실행(11번)은 prod를 여는 조건이 아니다. 윈도우 백업은 prod에 올린 폰 사진을 사진 앱에서 지우기 전에 prod로 한다. prod 버킷 이름을 staging 설정에 넣지 않게, `staging/config.ts`는 이름에 `staging`이 없는 버킷을 거절한다.

| 표시 | 뜻 |
| --- | --- |
| ⚠️ 되돌릴 수 없음 | 실행한 뒤 30일 동안 무를 수 없거나, 무르려면 지우는 작업이 필요하다 |
| ✅ 되돌릴 수 있음 | 지우거나 다시 실행하면 처음으로 돌아간다 |

## 만드는 것

| 무엇 | 이름 | 레포에 적는 곳 |
| --- | --- | --- |
| Worker | `chaenpics-api-staging` | `api/wrangler.jsonc`의 `env.staging.name` |
| D1 데이터베이스 | `chaenpics-staging` | 이름만 `database_name`에. id는 자리 표시자 |
| R2 버킷 | 직접 정한다. `staging`이 들어가야 한다 | 자리 표시자만 |
| R2 버킷 잠금 규칙 | 모든 파일, 올린 뒤 30일 | 적지 않는다 |
| R2 서명 토큰 | staging 버킷 하나에만 Object Read & Write | 적지 않는다. Worker secret으로만 넣는다 |

실제 D1 id와 버킷 이름은 셸 환경 변수로 들고 다니고, `npm run staging:config`가 커밋하지 않는 `api/wrangler.staging.local.jsonc`에 채운다(`.gitignore`의 `wrangler.*.local.jsonc`). 계정 id, 토큰, 키는 비밀번호 관리자에 두고 레포와 `.env`에 쓰지 않는다.

## 0. 준비 ✅

모든 명령은 `api/` 폴더에서 터미널 창 하나로 친다. 중간에 `export`한 값은 그 창에만 남아서, 창을 닫으면 0번의 `export`부터 다시 한다.

```bash
cd api
export WRANGLER_SEND_METRICS=false   # wrangler가 사용 통계를 Cloudflare에 보내지 않게 한다
npm ci --registry https://registry.npmjs.org
npm run staging:check      # 원격 없이 staging 설정을 검사한다. 여기서 막히면 다음으로 가지 않는다
npx wrangler login         # 브라우저가 열린다
npx wrangler whoami        # 로그인한 계정과 계정 id를 본다. 계정 id는 비밀번호 관리자에 적는다
```

계정이 여럿이면 `export CLOUDFLARE_ACCOUNT_ID=<계정 id>`로 고른다. 이 값도 셸에만 둔다.

버킷 이름을 정해 셸에 둔다. 소문자, 숫자, 하이픈으로 3~63자이고 `staging`이 들어가야 한다.

```bash
export CHAENPICS_STAGING_BUCKET=<정한 버킷 이름>
```

## 1. D1 만들기 ✅

```bash
npx wrangler d1 create chaenpics-staging --location apac
```

이름은 `chaenpics-staging` 그대로 쓴다. 설정의 `database_name`과 같아야 한다.

> **설정 파일에 추가할지 물으면 반드시 No(아니오)를 고른다.** Yes를 고르면 wrangler가 `api/wrangler.jsonc`를 다시 써서 모든 줄 모양이 바뀌고, 실제 id와 `remote: true`가 들어가 커밋될 수 있다(prod에서 확인했다). 2번의 버킷에서 같은 질문이 나와도 No다. Yes를 골랐으면 `api/`에서 **그 파일만** `git checkout -- wrangler.jsonc`로 되돌리고 `git status --short`가 비는지 본다.

id는 출력에서 복사하지 않고, 계정의 D1 목록에서 이름으로 꺼내 셸에 둔다.

```bash
export CHAENPICS_STAGING_D1_ID=$(npx wrangler d1 list --json | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{const r=JSON.parse(s).filter(d=>d.name==="chaenpics-staging");if(r.length!==1)process.exit(1);console.log(r[0].uuid)})')
echo "$CHAENPICS_STAGING_D1_ID"
```

uuid 한 줄이 나와야 한다. 빈 줄이면 `chaenpics-staging`을 하나로 찾지 못한 것이니 6번으로 가지 않는다.

무르려면 `npx wrangler d1 delete chaenpics-staging`이다. 아직 빈 DB라 잃는 것이 없다.

## 2. R2 버킷 만들기 ✅

```bash
npx wrangler r2 bucket create "$CHAENPICS_STAGING_BUCKET" --location apac
```

빈 버킷은 대시보드나 wrangler로 지울 수 있다. 3번의 잠금을 걸고 파일을 하나라도 올린 뒤에는 30일 동안 지울 수 없다.

## 3. 버킷 잠금 걸기 ⚠️ 되돌릴 수 없음

```bash
npx wrangler r2 bucket lock add "$CHAENPICS_STAGING_BUCKET" keep-30-days "" --retention-days 30
npx wrangler r2 bucket lock list "$CHAENPICS_STAGING_BUCKET"
```

`""`는 모든 경로에 건다는 뜻이다. `lock list`에 `keep-30-days`, 모든 경로, 30일이 보여야 한다.

이 뒤로 올린 파일은 올린 때부터 30일 동안 누구도 지우거나 덮어쓸 수 없다. 버킷도 비어야 지울 수 있어서, 파일을 하나 올리면 버킷도 30일 동안 남는다.
잠금 규칙은 계정 관리자가 지울 수 있지만 AGENTS.md 0-7에 따라 끄거나 바꾸지 않는다.

## 4. 잠금이 거절하는지 확인 ⚠️ 되돌릴 수 없음

이슈 #18의 끝난 기준 "잠긴 파일의 삭제와 덮어쓰기가 staging에서 거절돼요"를 여기서 확인한다. 시험 파일은 30일 동안 남는다.

```bash
printf 'chaenpics staging lock check\n' > /tmp/lock-check.txt
npx wrangler r2 object put "$CHAENPICS_STAGING_BUCKET/lock-check/first.txt" --file /tmp/lock-check.txt --remote
```

| 시도 | 명령 | 기대 |
| --- | --- | --- |
| 덮어쓰기 | 위 `put`을 같은 키로 한 번 더 | 거절 |
| 지우기 | `npx wrangler r2 object delete "$CHAENPICS_STAGING_BUCKET/lock-check/first.txt" --remote` | 출력으로 판정하지 않는다. 아래 `object get`과 5번의 `rclone deletefile`이 판정한다 |
| 남았는지 | `npx wrangler r2 object get "$CHAENPICS_STAGING_BUCKET/lock-check/first.txt" --remote --pipe` | 처음 내용 그대로 |

> **`object delete`는 거절됐는데도 `Delete complete.`라고 찍을 수 있다**(prod에서 잠긴 파일로 확인했다. 직후 `object get`은 성공했다). 지우기가 막혔는지는 `object get`이 파일을 돌려주는지와 5번의 `rclone deletefile`이 409 `ObjectLockedByBucketPolicy`로 거절되는지로 본다. 덮어쓰기도 같은 409로 거절된다.

> **하나라도 통과하면 멈춘다.** 덮어쓰기가 성공했거나, `object get`이 파일을 못 찾거나 내용이 다르거나, `rclone deletefile`이 지웠다면 잠금이 걸리지 않은 것이다. 다음 단계로 가지 않고 3번의 `lock list`부터 다시 본다. 이 확인은 `wrangler login`의 권한(계정 전체)으로 한다. 가장 센 권한으로도 지워지지 않는 걸 보는 것이다.

## 5. 서명 토큰 만들기 ✅

Worker가 앱에 줄 업로드·다운로드 주소에 서명하는 키다. wrangler로는 만들 수 없어서 대시보드에서 만든다.

1. 대시보드 → R2 → API 토큰 관리 → API 토큰 만들기
2. 권한: **Object Read & Write**. 업로드 주소에 서명해야 해서 읽기 전용으로는 안 된다
3. 적용 대상: **특정 버킷만** → staging 버킷 하나. 계정의 모든 버킷을 고르지 않는다
4. 만든 뒤 보이는 Access Key ID와 Secret Access Key를 비밀번호 관리자에 적는다. 한 번만 보인다

> **이 토큰은 파일을 지울 수 있다고 보고 다룬다.** Cloudflare 문서는 Object Read & Write에서 지우기만 뺄 수 있는지 밝히지 않는다. 그래서 막는 장치는 세 겹이다. 토큰은 staging 버킷 하나에만 닿고, Worker는 GET과 PUT 주소만 서명하며(`api/src/storage.ts`, 메서드도 서명에 들어간다), 올린 지 30일이 안 된 파일은 잠금이 막는다. 앱은 이 토큰을 받지 않는다.

이 토큰으로도 4번의 시험 파일이 지워지지 않는지 본다. rclone이 필요하다(없으면 `brew install rclone`). rclone 설정 파일에 남기지 않게 환경 변수로만 넘긴다.

```bash
read -rs R2_ACCESS_KEY_ID && export R2_ACCESS_KEY_ID          # 붙여 넣고 엔터. 화면에 안 보인다
read -rs R2_SECRET_ACCESS_KEY && export R2_SECRET_ACCESS_KEY
export R2_S3_ENDPOINT="https://<계정 id>.r2.cloudflarestorage.com"
export RCLONE_CONFIG_STG_TYPE=s3 RCLONE_CONFIG_STG_PROVIDER=Cloudflare \
  RCLONE_CONFIG_STG_ACCESS_KEY_ID="$R2_ACCESS_KEY_ID" RCLONE_CONFIG_STG_SECRET_ACCESS_KEY="$R2_SECRET_ACCESS_KEY" \
  RCLONE_CONFIG_STG_ENDPOINT="$R2_S3_ENDPOINT"

rclone ls "stg:$CHAENPICS_STAGING_BUCKET/lock-check"                   # 보여야 한다
rclone deletefile "stg:$CHAENPICS_STAGING_BUCKET/lock-check/first.txt" # 409 ObjectLockedByBucketPolicy로 거절돼야 한다. 지우기가 막혔는지를 가르는 판정이다
```

마지막으로 대시보드 → R2 → API 토큰 관리에서 만든 토큰의 적용 대상이 staging 버킷 하나로만 보이는지 확인한다. 모든 버킷이면 토큰을 지우고 다시 만든다.
rclone으로는 이 범위를 확인할 수 없다. 버킷 목록을 보려면 계정 권한이 필요해서, 범위가 staging 하나든 계정 전체든 Object Read & Write 토큰은 똑같이 권한 오류가 난다.

## 6. staging 설정 채우기 ✅

```bash
npx wrangler d1 list       # chaenpics-staging 줄의 id가 아래 값과 같은지 본다
echo "$CHAENPICS_STAGING_D1_ID"
npm run staging:config
```

`CHAENPICS_STAGING_D1_ID`와 `CHAENPICS_STAGING_BUCKET`으로 `api/wrangler.staging.local.jsonc`를 만든다. 이 파일은 커밋하지 않는다. `git status`에 보이면 멈추고 `.gitignore`를 확인한다.
아래 wrangler 명령에는 모두 `--config wrangler.staging.local.jsonc --env staging`을 붙인다. 빠뜨리면 로컬 설정을 읽어서 staging에 닿지 않는다.

> **`wrangler.jsonc`가 바뀌면 배포 전에 이 파일을 다시 만든다.** 이 파일은 만든 때의 `wrangler.jsonc`를 복사한 것이라 뒤에 더한 vars(`APPLE_BUNDLE_ID`, `APNS_KEY_ID`, `APPLE_TEAM_ID`)가 들어 있지 않다. 옛 파일로 배포하면 오류 없이 그 칸이 빈 Worker가 올라간다. `APPLE_BUNDLE_ID`가 없으면 앱 로그인이 모두 `aud`에서 거절되고, APNs 두 칸이 없으면 푸시를 보내지 않는다. 그래서 8번 배포는 늘 `npm run staging:config`로 시작한다.

## 7. D1 마이그레이션 ✅

```bash
npx wrangler d1 migrations apply DB --remote --config wrangler.staging.local.jsonc --env staging
```

`api/migrations/`를 빈 staging DB에 적용한다. 마이그레이션은 추가만 하므로 다시 실행해도 이미 적용한 것은 건너뛴다. 시드는 넣지 않는다. 시드는 로컬에만 들어가게 막혀 있다(`api/seed/run.ts`).

## 8. 배포 ✅

**아래 블록은 첫 배포용이다.** R2 열쇠 세 값(`R2_S3_ENDPOINT`, `R2_ACCESS_KEY_ID`, `R2_SECRET_ACCESS_KEY`)을 셸에서 읽어 넣는다. 이미 배포한 Worker를 다시 배포할 때, 또는 새 창에서는 이 값이 비어 있으니 아래 "다시 배포할 때"를 쓴다.

설정의 `secrets.required` 때문에 첫 배포 때 secret 세 개를 같이 넣어야 한다. 레포 밖 임시 파일로 넘기고 바로 지운다.

```bash
npm run staging:config   # 6번. 지금 wrangler.jsonc로 설정을 다시 만든다
secrets=$(mktemp)   # /var/folders 아래, 레포 밖
node -e 'const e = process.env; console.log(JSON.stringify({ R2_S3_ENDPOINT: e.R2_S3_ENDPOINT, R2_ACCESS_KEY_ID: e.R2_ACCESS_KEY_ID, R2_SECRET_ACCESS_KEY: e.R2_SECRET_ACCESS_KEY }))' > "$secrets"
npx wrangler deploy --config wrangler.staging.local.jsonc --env staging --secrets-file "$secrets"
rm -P "$secrets"
```

배포할 때와 `wrangler secret put`을 할 때 "vars exist at the top level, but not on env.staging.vars" 경고가 나온다. R2의 세 값은 vars가 아니라 secret으로 넣고, `LOCAL_DEV`는 로컬에만 두어서 나는 경고라 그대로 둔다. `LOCAL_DEV`를 staging에 넣으면 안 된다.

로그인(#18)이 붙은 뒤에는 `SESSION_SECRET`과 `BACKUP_TOKEN`도 `secrets.required`에 있다. [APPLE.md](APPLE.md) 7번으로 먼저 넣어 두지 않으면 배포가 "required secrets have not been set"으로 멈춘다. 위 `--secrets-file`에는 넣지 않는다(두 값은 만들자마자 `wrangler secret put`으로만 넘긴다).

### 다시 배포할 때

secret은 한 번 넣으면 다시 배포해도 남는다. Cloudflare 문서는 `--secrets-file`에 없는 secret은 이전 버전에서 그대로 이어진다고 적는다([Secrets, Upload secrets alongside code](https://developers.cloudflare.com/workers/configuration/secrets/), 2026-12-26 확인). 그래서 다시 배포할 때는 `--secrets-file`을 쓰지 않는다. 새 창에서 위 첫 배포 블록을 치면 R2 열쇠 변수가 비어 있어 빈 값이 들어간다.

```bash
npm run staging:config && npx wrangler deploy --config wrangler.staging.local.jsonc --env staging || echo "멈췄다: 위 출력을 본다"
```

`staging:config`가 실패하면(변수가 비어 있을 때) `&&` 때문에 배포하지 않고 멈춘다. 변수가 비었으면 12번 맨 앞의 블록을 먼저 친다. 배포가 `required secrets have not been set`으로 멈추면 secret이 정말 없는 것이니, 위 첫 배포 블록이나 [APPLE.md](APPLE.md) 7번으로 넣는다. 이 블록은 문서만 보고 적었고 staging에서 돌려 본 적은 없다(PROD.md 17번과 같다).

계정에 `workers.dev` 서브도메인이 없으면 처음 배포할 때 하나 정하라고 묻는다. 배포가 끝나면 출력에 나온 주소로 확인한다.

```bash
curl -s https://chaenpics-api-staging.<내 workers.dev 서브도메인>/folders
# {"error":"unauthorized"} 와 401이 와야 한다. 사진 목록이 오면 멈추고 서버를 내린다
```

무르려면 `npx wrangler delete --config wrangler.staging.local.jsonc --env staging`이다. Worker만 내리고 D1과 R2는 그대로 둔다.

## 9. 웹 올리기 (Pages) ✅

맥 웹 뷰어(`web/`)를 Cloudflare Pages에 올려 `https` 주소를 만든다. 이 주소가 있어야 [APPLE.md](APPLE.md) 4번의 Services ID에 돌아올 주소를 적을 수 있다. 8번의 Worker가 먼저 있어야 한다.

| 무엇 | 이름 | 레포에 적는 곳 |
| --- | --- | --- |
| Pages 프로젝트 | `chaenpics-web-staging` | `web/wrangler.jsonc`의 `name` |
| `/api`를 넘길 Worker | `chaenpics-api-staging`(8번) | `web/wrangler.jsonc`의 `services` |

브라우저는 웹 주소의 `/api/...`를 부르고, Pages Functions(`web/functions/api/[[path]].ts`)가 앞의 `/api`를 떼어 서비스 바인딩으로 Worker에 넘긴다. 메서드, 본문, 헤더(`Cookie`, `Origin`)를 그대로 넘기고 응답(`Set-Cookie`, 302)도 고치지 않는다. 웹과 api가 같은 출처라 Worker에 CORS를 더하지 않고, Worker 주소를 웹에 적지 않는다.

> 이미 10번으로 로그아웃했으면 `api/`에서 `npx wrangler login`부터 다시 하고, 9번이 끝나면 10번으로 다시 로그아웃한다.

8번에 이어 같은 창에서 레포 맨 위로 돌아와 친다. 새 창이면 0번처럼 `export WRANGLER_SEND_METRICS=false`를 먼저 한다. wrangler는 api의 것을 같이 쓰고, 로그인도 0번의 것이 그대로 쓰인다.

```bash
cd web
npm ci --registry https://registry.npmjs.org
npm test
npm run build              # 가짜 로그인이 빠졌는지도 확인한다(web/README "가짜 로그인")

# 처음 한 번만. 이름이 겹친다고 하면 멈추고 web/wrangler.jsonc의 name과 같이 바꾼다
../api/node_modules/.bin/wrangler pages project create chaenpics-web-staging --production-branch main

../api/node_modules/.bin/wrangler pages deploy --branch main
```

배포가 끝나면 출력에 주소가 두 개 나온다. 배포마다 바뀌는 `https://<해시>.chaenpics-web-staging.pages.dev`가 아니라, 바뀌지 않는 `https://<staging 웹 주소>`(보통 `chaenpics-web-staging.pages.dev`, 이름이 겹치면 뒤에 글자가 붙는다)를 쓴다. 대시보드 → Workers & Pages → `chaenpics-web-staging`에서도 볼 수 있다.

```bash
curl -s -w ' %{http_code}\n' https://<staging 웹 주소>/api/folders
# {"error":"unauthorized"} 401이 와야 한다. Worker가 답한 것이라 프록시가 닿았다는 뜻이다
# {"error":"api_unavailable"} 502면 바인딩이 Worker를 찾지 못한 것이다. 8번의 Worker 이름과 web/wrangler.jsonc를 견준다
```

> **`--branch main`을 빠뜨리면 미리보기로 올라간다.** wrangler가 지금 git 브랜치 이름으로 올려서, 바뀌지 않는 주소가 아니라 `<브랜치>.chaenpics-web-staging.pages.dev`에만 나온다. 미리보기 주소는 출처가 달라서 로그인 쿠키와 `WEB_ORIGIN` 검사가 맞지 않는다.

나온 주소는 이렇게 쓴다. Pages 프로젝트 이름과 `*.pages.dev` 주소는 누구나 볼 수 있는 공개 값이라 레포에 적어도 된다(예: `chaenpics-web-staging.pages.dev`). 계정 id와 Worker 주소(`workers.dev` 서브도메인)는 계속 적지 않는다.

| 어디에 | 무엇을 | 언제 |
| --- | --- | --- |
| Apple Services ID의 Domains | `chaenpics-web-staging.pages.dev`(`https://` 없이) | APPLE.md 4번 |
| Apple Services ID의 Return URLs | `https://chaenpics-web-staging.pages.dev/login` | APPLE.md 4번 |
| Worker vars `WEB_ORIGIN` | `https://chaenpics-web-staging.pages.dev`(끝에 `/` 없이) | 공개 이름이라 `api/wrangler.jsonc`의 `env.staging.vars`에 커밋했다(6c). 대시보드에 넣으면 다음 `wrangler deploy`가 설정의 값으로 되돌린다. 비어 있으면 Worker는 웹의 쓰기 요청과 웹 로그인을 모두 거절한다. 바꾸면 api를 다시 배포한다 |

무르려면 `../api/node_modules/.bin/wrangler pages project delete chaenpics-web-staging`이다. Pages에는 화면 파일만 있어서 D1과 R2는 그대로다.

## 9-1. 버킷 CORS 걸기 ✅

웹(`https://chaenpics-web-staging.pages.dev`)은 올릴 때 R2의 서명된 PUT 주소로, 내보낼 때 서명된 GET 주소로 브라우저가 직접 부른다. R2는 다른 출처라 버킷에 CORS가 없으면 브라우저가 요청을 막는다(로컬은 같은 출처라 거치지 않아서 지금까지 드러나지 않았다). 앱(iOS)은 브라우저가 아니라 CORS와 상관없다. 규칙은 [`api/staging/r2-cors.json`](../api/staging/r2-cors.json)에 있다.

| 항목 | 값 | 왜 |
| --- | --- | --- |
| 출처 | `https://chaenpics-web-staging.pages.dev` 하나 | `WEB_ORIGIN`과 같다. 와일드카드와 미리보기 주소는 열지 않는다 |
| 메서드 | `GET`, `PUT` | 내려받기와 올리기뿐이다. `DELETE`를 열지 않는다(AGENTS.md 0-2, 0-3) |
| 요청 헤더 | `content-type`, `if-none-match`, `x-amz-checksum-sha256` | 뒤의 둘은 서명에 든 값(`api/src/storage.ts`), `content-type`은 브라우저가 Blob의 형식으로 붙인다. 이 셋이 있으면 브라우저가 먼저 묻는 확인(preflight)을 한다 |
| 응답 헤더 노출 | 없음 | 웹은 R2 응답 헤더를 읽지 않는다. 읽는 일이 생기면 규칙과 검사를 같이 고친다 |
| 캐시 | 3600초 | 같은 확인을 한 시간 동안 다시 하지 않는다 |

`api/`에서 친다. 9번 전에도 할 수 있다(버킷만 있으면 된다).

```bash
npx wrangler r2 bucket cors set "$CHAENPICS_STAGING_BUCKET" --file staging/r2-cors.json
npx wrangler r2 bucket cors list "$CHAENPICS_STAGING_BUCKET"
```

`set`은 버킷의 CORS 규칙을 통째로 바꾸고 덮어쓸지 묻는다(`-y`로 건너뛸 수 있다). `list`에 위 표와 같은 출처, 메서드, 헤더만 보여야 한다. `DELETE`나 `*`가 보이면 멈추고 파일을 다시 본다.

**브라우저에서 확인한다.** staging 웹에 로그인할 수 있게 된 뒤(APPLE.md), 가짜 사진 한 장을 올리고 개발자 도구의 Network 탭에서 R2로 간 `OPTIONS`와 `PUT`이 모두 성공하는지 본다. 올린 사진을 ZIP으로 내보내서 GET도 막히지 않는지 본다. 막히면 콘솔에 `blocked by CORS policy`가 찍힌다. 이 확인은 로그인 뒤에야 할 수 있다.

> **올린 사진은 30일 동안 지울 수 없다**(3번의 잠금). 확인용으로 올리는 것은 직접 만든 가짜 사진 한 장으로 한다(AGENTS.md 0-8).

> **이 규칙은 버킷 잠금과 별개다.** CORS는 브라우저가 읽고 쓰는 것만 정하고, 잠금(3번)은 건드리지 않는다. 규칙을 바꾸거나 지워도 파일은 그대로다.

레포의 규칙 파일이 넓어지지 않았는지는 `api/`에서 `npm run staging:check`가 본다(출처가 `WEB_ORIGIN`과 같은지, 와일드카드와 `DELETE`가 없는지, 웹이 보내지 않는 헤더가 없는지). 이 검사는 원격에 닿지 않는다. 버킷에 실제로 걸린 규칙은 `cors list`로 본다.

무르려면 `npx wrangler r2 bucket cors delete "$CHAENPICS_STAGING_BUCKET"`이다. 규칙이 없어지면 웹의 올리기와 내보내기만 브라우저에서 막히고, 앱과 저장된 파일은 그대로다. 웹 주소가 바뀌면 `api/wrangler.jsonc`의 `WEB_ORIGIN`, `r2-cors.json`의 출처, 9번의 Apple 주소를 같이 고치고 다시 `set`한다.

## 10. 로그아웃 ✅

```bash
npx wrangler logout
unset R2_ACCESS_KEY_ID R2_SECRET_ACCESS_KEY R2_S3_ENDPOINT CLOUDFLARE_ACCOUNT_ID \
  RCLONE_CONFIG_STG_TYPE RCLONE_CONFIG_STG_PROVIDER RCLONE_CONFIG_STG_ACCESS_KEY_ID \
  RCLONE_CONFIG_STG_SECRET_ACCESS_KEY RCLONE_CONFIG_STG_ENDPOINT
```

`wrangler login`의 권한은 계정 전체라 파일과 버킷을 지울 수 있다. 개발하는 맥에 지우기 권한이 남지 않게, 만들기가 끝나면 로그아웃한다(AGENTS.md 0-3).

## 11. 예약 실행 켜기 ⚠️ 되돌릴 수 없음

앱과 웹 로그인이 staging에서 된 뒤에 한다. 예약 실행(`api/src/index.ts`의 `scheduled`)은 하루 한 번, 한국 시각 새벽 4시에 돈다(`api/wrangler.jsonc`의 `env.staging.triggers`, cron은 UTC로 `0 19 * * *`). 한 번 돌 때 세 단계를 차례로 하고, 한 단계가 실패해도 나머지는 돈다.

| 순서 | 하는 일 |
| --- | --- |
| 1 | 휴지통 비우기. 버린 지 30일이 넘은 사진과 "지금 비우기"를 확인한 지 24시간이 넘은 사진의 원본을 R2에서 지운다. **한 번에 25장까지라 하루에 25장까지만 비운다** |
| 2 | 알림. 백업과 블로그 대기 알림을 켠 기기에 보낸다 |
| 3 | 하루 메모 글 지우기. 지운 지 30일이 넘은 하루 메모의 글을 변경 기록에서 없앤다 |

> **이 설정이 들어간 채 배포하면 그날 새벽부터 staging의 사진이 실제로 지워진다.** 지운 원본은 되살릴 수 없다(맥 백업에 있으면 거기서만 돌아온다). 그래서 이 설정을 넣는 PR은 아래 1번의 손 확인이 다 끝난 뒤에 머지한다. prod에는 넣지 않는다.

### 켜는 순서

**1. 손 확인.** 소유자가 staging에서 직접 만든 가짜 사진으로 한다(AGENTS.md 0-8). 하나라도 표와 다르면 멈추고 이슈 #18에 남긴다. 1일차 다시 요청 전에 띄울 `wrangler tail`은 로그인이 필요하다. 10번에서 로그아웃한 상태라 `api/`에서 `npx wrangler login`을 하고 띄우고, 확인이 끝나면 10번대로 로그아웃한다.

| 확인 | 하는 법 | 정상 |
| --- | --- | --- |
| 업로드 | 앱에서 가짜 사진 2~3장, 웹에서 JPEG 1장을 올린다 | 앱과 웹 양쪽 받은 편지함에 다 보인다 |
| 앱이 받은 주소로 지우기 | 앱이 받은 원본 GET 주소에 `curl -X DELETE`를 보낸다 | 거절되고, 같은 주소로 GET하면 파일이 그대로 온다 |
| 휴지통과 복구 | 한 장을 휴지통에 넣고 복구한 뒤 다시 휴지통에 넣는다 | 복구하면 원래 폴더에 돌아오고, 다시 넣으면 휴지통에 보인다 |
| 0일차 지금 비우기 | 휴지통의 그 사진을 장 수 확인 뒤 "지금 비우기"한다 | 알림창에 "24시간 뒤에 지워요"가 뜨고, 폰에 "24시간 뒤 사진 1장을 완전히 지워요" 푸시가 온다(같은 폰에서 앱을 보고 있으면 iOS가 띄우지 않으니 다른 기기나 잠금 화면으로 본다). 휴지통에는 "24시간 뒤 완전히 지워짐"으로 보인다 |
| 1일차 다시 요청 | 24시간이 지난 뒤 앱을 연다. 앱이 같은 사진으로 다시 요청한다 | **`original_remains`로 실패하는 게 정상이다.** 올린 지 30일이 안 돼 버킷 잠금(3번)이 막는다. 사진은 휴지통에 남고 복구할 수 있다. `wrangler tail`에는 `delete: The object is locked by the bucket policy. (10069)`가 찍힌다(2026-12-26 확인). 다른 메시지가 찍히고 `unconfirmed`로 실패하면 거절을 알아보지 못한 것이니 멈추고 이슈 #18에 남긴다 |
| 백업 | `scripts/backup.sh`를 staging 버킷에 돌리고 `scripts/verify-backup.ts`로 서버 목록과 견준다([BACKUP.md](BACKUP.md), 윈도우는 [BACKUP-WINDOWS.md](BACKUP-WINDOWS.md)) | 빠진 파일과 SHA-256이 다른 파일이 없다. 한 장을 열어 본다 |
| 웹 전체 빼내기 | 웹에서 "전체 빼내기"를 한다 | 장 수와 SHA-256이 서버와 같다 |

**2. 이 설정이 든 PR을 머지한다.**

**3. 다시 배포한다.** `npx wrangler login`을 하고 8번의 "다시 배포할 때" 블록을 친다. 새 창이면 12번 맨 앞의 블록으로 변수를 먼저 채운다. 배포 출력의 트리거 줄에 `schedule: 0 19 * * *`가 보여야 한다.

> **옛 `wrangler.staging.local.jsonc`로 배포하면 예약 실행이 켜지지 않는다.** 이 파일은 만든 때의 `wrangler.jsonc`를 복사한 것이라 `triggers`가 없다. 오류 없이 cron 없는 Worker가 올라가서, 다음 날 로그가 비어 있을 때에야 알게 된다(6번의 함정과 같다).

**4. 첫 실행 로그를 본다.** 한국 시각 새벽 4시 전에 띄워 둔다.

```bash
npx wrangler tail --config wrangler.staging.local.jsonc --env staging
```

| 로그 | 정상 |
| --- | --- |
| `휴지통 비우기: 0장 지움, n장 남음` | 지움은 0장이어야 한다. 30일이 넘은 사진이 없어서다. 남음은 1번에서 "지금 비우기"를 한 사진 수다. 잠금이 풀릴 때까지 매일 다시 시도하고 남는다 |
| `끈 라이브 포토 영상: 0개 지움, 0개 남음` | 라이브를 끈 지 30일이 넘은 영상이 없어서 0이다 |
| `알림: 보냄 [...], 일주일 안에 보내서 쉼 [...], ...` | 1번에서 백업을 했으면 백업 알림은 나오지 않는다. 푸시가 폰에 오는지는 [APPLE.md](APPLE.md) "APNs에 닿는지 보기" 2를 본다 |
| `하루 메모 글 지우기: 기록 0줄` | 지운 지 30일이 넘은 하루 메모가 없어서 0이다 |
| `... 실패: ...` | 정상이 아니다. 그 단계만 실패하고 나머지는 돈다. 메시지를 이슈 #18에 남긴다 |

지움이 1장 이상이면 멈추고 끈다(아래 "끄기"). 30일이 안 된 사진이 지워졌다는 뜻이다. 로그를 다 봤으면 10번대로 로그아웃한다.

**지나간 실행은 대시보드에서 본다.** staging Worker는 로그를 Workers Logs에 7일 남긴다(`api/wrangler.jsonc`의 `observability`). 새벽에 tail을 띄워 두지 못했으면 대시보드 → Workers & Pages → `chaenpics-api-staging` → Observability에서 그 시각의 `scheduled` 실행을 연다. 위 표의 줄과 실행 결과(`ok`, `exception`)가 같이 보인다. 브라우저의 대시보드 로그인만 쓰고 `wrangler login`은 하지 않아서 맥에 계정 권한이 남지 않는다. 7일이 지나면 지워지니 이상한 줄은 그 안에 이슈 #18에 옮겨 둔다.

**5. 알림을 종류별로 꺼 본다.** 설정 탭에서 한 종류를 끄고 다음 실행 로그와 폰을 본다. 끈 종류는 폰에 오지 않는다. 켜 둔 종류는 일주일 안에 두 번 오지 않고 로그의 `일주일 안에 보내서 쉼`에 나온다(#20).

**6. 30일 뒤에 지워졌는지 본다.** 1번에서 올린 사진의 잠금이 풀린 다음 실행에서, "지금 비우기"를 한 사진이 실제로 지워져야 한다. 아래 `d1 execute`도 로그인이 필요해서 `npx wrangler login`부터 다시 한다.

```bash
npx wrangler d1 execute DB --remote --config wrangler.staging.local.jsonc --env staging \
  --command "SELECT photo_id, deleted_at, requested_at, purged_at FROM purge_log"
```

그 사진이 `purge_log`에 한 줄 있고, 앱과 웹의 휴지통에서 사라지고, 맥의 백업 디스크에는 그대로 있어야 한다. 확인이 끝나면 10번대로 로그아웃한다.

### 휴지통 비우기를 한 Worker에 두는 이유

휴지통 비우기는 별도 Worker로 떼지 않고 API Worker 하나에 둔다(소유자 결정 2026-12-26). 떼어도 API Worker는 업로드 주소에 서명하려고 R2 키(Object Read & Write)를 가져야 하고, R2 토큰에는 "쓰기는 되고 지우기는 안 됨"이 없어서(5번) 그 키로 여전히 지울 수 있다. 권한이 실제로 갈리지 않는데 설정, secret, 배포 순서가 두 벌이 되고, 두 Worker의 코드 버전과 D1 마이그레이션이 어긋나면 지우는 쿼리가 옛 스키마로 도는 위험이 생긴다. 대신 지우기는 세 겹으로 막는다. 올린 지 30일 안의 파일은 버킷 잠금이 막고, R2를 지우는 코드는 `api/src/jobs/purgeTrash.ts` 하나뿐이라는 것을 타입과 `api/test/safety.test.ts`가 지키고, 앱과 웹은 키 없이 Worker가 서명한 GET, PUT 주소만 받는다. Cloudflare가 지우기 없는 쓰기 토큰을 내놓으면 그때 다시 본다.

### prod에서 켜기 전에 할 것

버킷과 DB의 환경 이름을 견주는 확인은 코드에 넣었다(12번, `api/README.md` "환경 이름 확인"). prod 예약 실행은 아래를 끝내고, prod 버킷 잠금과 토큰을 소유자가 직접 본 뒤 따로 켠다. 자세한 것은 `api/README.md` "배포하기 전에 할 것"에 있다.

| 할 것 | 왜 |
| --- | --- |
| prod 버킷과 DB에 환경 이름 `prod`를 적는다(12번의 명령을 prod 값으로) | 비우기는 버킷과 DB의 이름이 같을 때만 돈다. 적지 않으면 prod 비우기가 멈춘 채로 남는다 |

지우기 요청이 결과를 알 수 없는 오류로 끝났을 때 복구를 막는 것은 넣었다. 잠금 거절(10069)만 지우지 않은 것으로 보고 복구를 풀며, 나머지는 원본이 보여도 막아 두고 1시간 뒤 다음 실행이 이어서 지운다(`api/README.md` "지우기 요청의 결과를 셋으로 나눈다").

### 끄기

`api/wrangler.jsonc`의 `env.staging.triggers`를 빼고 8번의 "다시 배포할 때" 블록으로 다시 배포한다. 급하면 대시보드의 Worker 설정에서 cron 트리거를 지운다. 이렇게 끈 것은 다음 배포가 레포의 설정으로 다시 켠다.

## 12. 환경 이름 적기 ⚠️ 되돌릴 수 없음

**새 창이면 먼저 이 블록을 친다.** 환경 변수는 창마다 따로라서, 0번에서 채운 값은 새 창에 없다. 이미 만든 `wrangler.staging.local.jsonc`에 버킷 이름과 D1 id가 들어 있어서, 거기서 꺼내 채우면 된다. `cd`의 경로는 레포를 받은 곳으로 바꾼다.

```bash
cd ~/chaenpics/api
export WRANGLER_SEND_METRICS=false
export CHAENPICS_STAGING_BUCKET=$(sed -n 's/.*"bucket_name": "\([^"]*staging[^"]*\)".*/\1/p' wrangler.staging.local.jsonc | head -1)
export CHAENPICS_STAGING_D1_ID=$(sed -n 's/.*"database_id": "\([0-9a-f-]\{36\}\)".*/\1/p' wrangler.staging.local.jsonc | head -1)
[[ -n "$CHAENPICS_STAGING_BUCKET" && -n "$CHAENPICS_STAGING_D1_ID" ]] && echo "준비됐다" && npx wrangler login || echo "멈춘다: 설정 파일에서 값을 못 찾았거나 로그인하지 못했다"
```

`준비됐다`가 나오고 브라우저에서 로그인하면 아래 1번으로 간다. `멈춘다:`면 `wrangler.staging.local.jsonc`가 없거나 비었다는 뜻이다. 비밀번호 관리자의 버킷 이름과 D1 id로 0번의 `export` 두 줄(`CHAENPICS_STAGING_BUCKET`, `CHAENPICS_STAGING_D1_ID`)을 직접 치고 `npx wrangler login`을 한다.

> **변수가 빈 채로 `npm run staging:config`를 치면 설정 파일은 지워지지 않는다.** `staging/config.ts`는 빈 값이면 `환경 변수를 채워 주세요:`를 찍고 파일을 쓰지 않은 채 끝낸다. staging은 prod와 달리 지난번 파일을 먼저 지우지도 않아서(`clearPreviousOutputs`는 prod만 지운다) 옛 파일이 그대로 남는다. 반대로 틀린 값이 들어 있으면 그 값으로 파일을 덮어쓴다. 그래서 위 블록의 `준비됐다`부터 보고 1번의 이름 확인을 건너뛰지 않는다.

휴지통 비우기는 시작할 때 버킷의 `meta/environment` 파일과 DB의 `environment` 표에 적힌 이름을 견주고, 둘 다 있고 같을 때만 지운다(`api/README.md` "환경 이름 확인"). staging DB에 prod 버킷이 묶이는 실수가 있어도 다른 환경의 원본을 지우지 않게 하려는 것이다. 이름이 없으면 비우기만 멈추고 알림과 하루 메모 글 지우기, 앱의 다른 기능은 그대로 돈다. 그래서 이름을 넣기 전에 배포해도 안전하고, 넣은 다음 날부터 비우기가 다시 돈다.

> **버킷 파일은 한 번 쓰면 30일 동안 고치거나 지울 수 없다.** 3번의 잠금은 경로 없이 걸어서 버킷의 모든 파일에 걸리고, 지우기뿐 아니라 같은 키에 다시 쓰는 것(덮어쓰기)도 409 `ObjectLockedByBucketPolicy`로 거절한다([R2 Bucket locks](https://developers.cloudflare.com/r2/buckets/bucket-locks/): "Rules without prefix apply to all objects in the bucket", "This includes overwrites, deletes"). 잘못된 이름이나 엉뚱한 버킷에 쓰면 그 30일 동안 비우기가 멈추거나, 그 버킷에 쓰레기 파일이 남는다. 그래서 아래 1번에서 버킷 이름부터 확인한다.
>
> 잠금이 30일을 언제부터 세는지(올린 때인지)는 공식 문서에 적혀 있지 않다. 이 문서의 다른 곳처럼 "올린 뒤 30일"로 보고, 그 뒤에도 고쳐야 하면 먼저 `object get`으로 지금 값을 보고 한다.

DB의 줄도 한 번 넣으면 고칠 수 없다. 표의 트리거가 두 번째 넣기와 고치기를 거절한다. 잘못 넣었으면 그 줄을 없애고 다시 넣는다. 없애는 동안은 비우기가 멈출 뿐이다.

모든 명령은 `api/`에서 위 블록(또는 0번의 `export`와 `npx wrangler login`)을 한 창으로 친다. 6번처럼 `npm run staging:config`로 설정 파일을 먼저 다시 만든다.

아래 블록은 zsh 창에 그대로 붙여 넣는다. 확인하는 줄은 `exit`로 창을 닫지 않고, 조건이 맞을 때만 `&&` 뒤의 명령이 이어서 돈다. 맞지 않으면 `멈춘다:`를 찍고 다음 명령을 돌리지 않는다. 코드 블록 안에 `#` 설명을 두지 않는다. zsh는 설정(`interactive_comments`)이 꺼져 있으면 `#` 뒤도 명령의 인자로 넘긴다.

**1. 버킷 이름을 확인한다.** 셸 변수, 배포할 Worker의 설정 파일(`wrangler.staging.local.jsonc`), 계정에 실제로 있는 버킷(`r2 bucket list`) 셋이 같은 이름이어야 한다. 이름은 비어 있지 않고 `staging`이 들어가고 `prod`가 없어야 한다.

```bash
npm run staging:config
bucket="$CHAENPICS_STAGING_BUCKET"
[[ -n "$bucket" && "$bucket" == *staging* && "$bucket" != *prod* ]] && grep -qF "\"bucket_name\": \"$bucket\"" wrangler.staging.local.jsonc && echo "이름 확인: $bucket" || echo "멈춘다: 이름이 비었거나 staging이 없거나 prod가 있거나 설정 파일과 다르다"
npx wrangler r2 bucket list
npx wrangler r2 object get "$bucket/meta/environment" --remote --pipe
```

`r2 bucket list`에 그 이름이 있어야 한다. 마지막 줄은 처음이면 없다는 오류가 맞다. 이미 값이 나오면 쓰지 않는다. 그 값이 `staging`이면 3번은 건너뛰고 4번으로 간다. 다른 값이면 멈추고 이슈에 남긴다.

**2. 마이그레이션을 적용하고 DB에 한 줄 넣는다.** 마이그레이션 `0015_environment.sql`이 표를 만든다. 7번과 같은 명령이라 이미 적용한 것은 건너뛴다.

```bash
npx wrangler d1 migrations apply DB --remote --config wrangler.staging.local.jsonc --env staging
npx wrangler d1 execute DB --remote --config wrangler.staging.local.jsonc --env staging \
  --command "INSERT INTO environment (id, name) VALUES (1, 'staging')"
```

**3. 버킷에 파일을 쓴다.** ⚠️ 여기서부터 30일 동안 고칠 수 없다. 1번의 확인이 끝났을 때만 친다. 창을 새로 열었을 수 있어서 쓰기 바로 앞에서 1번의 이름 확인을 다시 하고, 맞을 때만 `&&`로 이어서 쓴다.

```bash
bucket="$CHAENPICS_STAGING_BUCKET"
label=$(mktemp)
printf 'staging\n' > "$label"
[[ -n "$bucket" && "$bucket" == *staging* && "$bucket" != *prod* ]] && grep -qF "\"bucket_name\": \"$bucket\"" wrangler.staging.local.jsonc && npx wrangler r2 object put "$bucket/meta/environment" --file "$label" --content-type text/plain --remote || echo "멈췄거나 쓰지 못했다. 위 출력을 본다"
rm -f "$label"
```

`--remote`를 빠뜨리면 로컬 R2에 쓰고 끝난다. 끝 줄바꿈은 비우기가 빼고 본다. 대소문자는 그대로 보니 `staging` 그대로 쓴다.

**4. 두 쪽을 확인한다.**

```bash
npx wrangler d1 execute DB --remote --config wrangler.staging.local.jsonc --env staging --command "SELECT id, name FROM environment"
[[ -n "$CHAENPICS_STAGING_BUCKET" ]] && npx wrangler r2 object get "$CHAENPICS_STAGING_BUCKET/meta/environment" --remote --pipe || echo "멈춘다: CHAENPICS_STAGING_BUCKET이 비었다"
```

| 확인 | 정상 |
| --- | --- |
| `SELECT` | `id` 1, `name` `staging` 한 줄 |
| `object get` | `staging` |

**5. 다시 배포한다.** 8번의 "다시 배포할 때" 블록을 친다. 마이그레이션(2번)을 배포보다 먼저 해야 한다. 표 없이 배포하면 비우기가 "DB 읽지 못함"으로 멈춘다(지우지는 않는다).

**6. 다음 예약 실행 로그를 본다.** 11번의 4처럼 `wrangler tail`을 띄우거나, 지나간 실행이면 11번 4 끝의 대시보드에서 본다.

| 로그 | 뜻 |
| --- | --- |
| `휴지통 비우기: n장 지움, m장 남음` | 이름이 맞아 비우기가 돌았다 |
| `환경 이름이 맞지 않아 휴지통 비우기를 멈췄다: DB ..., 버킷 ..., Worker 설정 ...` 다음 `휴지통 비우기 실패: environment_unverified` | 비우기만 멈췄다. `없음`, `읽지 못함`, `모르는 값`이 찍힌 쪽을 2~4번으로 다시 본다 |

### prod에서는

순서와 명령은 같고 값만 바꾼다. prod는 [PROD.md](PROD.md) 9번에 블록마다 값을 다시 적어 옮겨 두었다(새 창에서도 그 블록만 치면 되게). prod 버킷 이름은 `prod`가 들어가고 `staging`이 없어야 한다.

> **staging과 prod의 이름을 섞어 쓰지 않는다.** prod 버킷에 `staging`을 쓰면 30일 동안 prod 비우기가 멈춘다. 이름이 맞지 않는 쪽으로 틀리면 지우지 않고 멈추지만, 버킷과 DB에 둘 다 틀린 같은 이름을 쓰면 이 확인이 막지 못한다. PROD.md 9번 1의 버킷 확인을 건너뛰지 않는다.

백업(`scripts/backup.sh`)은 `originals/`, `live/`, `thumbs/`만 받아서 이 파일은 백업 디스크에 가지 않는다. D1 백업에는 `environment`의 줄이 들어가서, 다른 환경의 D1에 되살리면 이름이 따라간다(`api/README.md` "D1 되살리기").

## 다 했는지 보기

| 확인 | 어디서 | 지금 할 수 있나 |
| --- | --- | --- |
| 잠긴 파일의 덮어쓰기가 거절되고(409), 지우기 뒤에도 `object get`이 파일을 돌려준다. `rclone deletefile`도 409로 거절된다 | 4번, 5번 | 된다 |
| 서명 토큰이 staging 버킷 하나에만 닿는다 | 5번 끝, 대시보드의 API 토큰 관리에서 적용 대상 | 된다 |
| 배포한 서버가 로그인 없는 요청을 거절한다 | 8번 | 된다 |
| 웹 주소의 `/api`가 Worker에 닿는다 | 9번. 401 `unauthorized`가 오면 닿은 것 | 된다 |
| 웹에서 올리고 내보내는 요청이 브라우저 CORS에 막히지 않는다 | 9-1. `cors list`는 지금, 브라우저 확인은 로그인 뒤 | 규칙 걸기는 된다, 브라우저 확인은 로그인 뒤 |
| 앱이 받은 주소로 지우기를 시도하면 거절된다 | 로그인 뒤. 앱이 받은 GET 주소에 DELETE를 보내 본다 | 로그인 뒤 |
| 업로드, 휴지통, 복구, 지금 비우기를 한 번씩 | 로그인 뒤. 가짜 사진으로 | 로그인 뒤 |
| 백업 복원. prod를 여는 조건은 아니다(prod는 폰 사진을 사진 앱에서 지우기 전에 [PROD.md](PROD.md) 16번 6으로 한다) | 로그인 뒤. `scripts/backup.sh`를 staging 버킷에 돌리고 `scripts/verify-backup.ts`로 확인한 뒤 디스크에서 되살려 열어 본다([BACKUP.md](BACKUP.md) "staging에서 해 보기", 윈도우는 [BACKUP-WINDOWS.md](BACKUP-WINDOWS.md)를 `$BackupEnv = "staging"`으로) | 로그인 뒤 |
| 예약 실행(휴지통 비우기, 알림, 하루 메모 글 지우기) 켜기 | 11번. 손 확인이 끝난 뒤 그 PR을 머지하고 배포한다 | 로그인 뒤 |
| 버킷과 DB에 환경 이름 `staging`을 적는다 | 12번. 적기 전에는 비우기만 멈춘다 | 된다 |
