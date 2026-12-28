# prod 만들기 (Cloudflare)

진짜 사진이 들어갈 서버(prod)를 만드는 순서다. 소유자가 자기 맥에서 위에서부터 한 단계씩 친다. 에이전트는 이 문서의 원격 명령을 실행하지 않는다.
레포의 설정(`api/wrangler.jsonc`의 `env.prod`, `web/wrangler.prod.jsonc`, `ios/Config/Prod.xcconfig`)은 이 순서에 맞춰 두었고, 실제 값은 레포에 넣지 않는다.

2026-12-26에 소유자가 이 순서로 prod를 처음부터 끝까지 만들었다. 이 문서는 그때 겪은 것에 맞춰 고쳤다. 확인된 것과 확인되지 않은 것은 맨 끝 "다 했는지 보기"와 "아직 해 보지 않은 것"에 나눠 적었다.

명령은 staging과 거의 같다. 다른 점은 셋이다. 명령마다 `--config wrangler.prod.local.jsonc --env prod`를 붙이고, 되돌릴 수 없는 명령 앞에는 조건이 맞을 때만 이어서 도는 확인 줄이 있고, 예약 실행(cron)은 켜지 않는다.

## 먼저 알아 둘 것

> **prod 버킷에 들어간 파일은 30일 동안 누구도 지우거나 고칠 수 없다.** 4번의 잠금 뒤로는 시험 파일, 환경 이름 파일, 진짜 사진 모두 같다. 그래서 ⚠️ 단계 앞의 확인 줄이 `멈춘다:`를 찍으면 다음 명령을 치지 않는다.

> **비밀 값을 채팅, 이슈, 레포의 파일에 붙여 넣지 않는다.** 토큰과 키는 비밀번호 관리자에서 `read -rs`(화면에 안 보이는 입력)나 클립보드로 셸에 바로 넣는다. 이 문서의 명령이 만드는 임시 파일은 레포 밖(`mktemp`)에 생기고 쓰자마자 지운다. 막히면 출력에서 토큰, 계정 id, 버킷 이름, `workers.dev` 주소를 지우고 남긴다.

> **서버를 먼저 배포하고 앱을 나중에 설치한다.** 새 앱은 서버가 주는 `purge_after`와 `waiting_count`로 비우기의 "24시간 뒤"를 말한다. 옛 서버에 새 앱이 붙으면 확인 창은 "24시간 뒤, 그 전에 복구하면 취소"라고 하는데 옛 서버는 그 자리에서 지운다.

> **이 창은 prod 전용이다.** staging 일을 하려면 창을 따로 연다. 한 창에 staging 값과 prod 값이 섞이면 staging 버킷이 prod 설정에 들어갈 수 있다(0번).

레포에 적는 값과 적지 않는 값은 이렇다(AGENTS.md 0-1의 예외 기록).

| 값 | 레포에 | 두는 곳 |
| --- | --- | --- |
| 웹 주소 `https://chaenpics-web-prod.pages.dev` | 적는다 | `api/wrangler.jsonc`의 `WEB_ORIGIN`, `web/wrangler.prod.jsonc` |
| api 주소(`chaenpics-api-prod.<내 workers.dev 서브도메인>.workers.dev`) | 적지 않는다 | `ios/Config/Prod.local.xcconfig`(커밋하지 않음), 윈도우 백업의 저장 값 |
| 버킷 이름, D1 id, 계정 id | 적지 않는다 | 비밀번호 관리자의 "chaenpics prod" 항목, 셸 환경 변수 |
| 토큰과 키(R2 서명 토큰, `SESSION_SECRET`, `BACKUP_TOKEN`, APNs `.p8`) | 적지 않는다 | 비밀번호 관리자, Worker secret |

| 표시 | 뜻 |
| --- | --- |
| ⚠️ 되돌릴 수 없음 | 실행한 뒤 30일 동안 무를 수 없다 |
| ✅ 되돌릴 수 있음 | 지우거나 다시 실행하면 처음으로 돌아간다 |
| 🛑 멈추는 확인 | 조건이 맞을 때만 `&&` 뒤의 명령이 돈다. 맞지 않으면 `멈춘다:`를 찍고 아무것도 하지 않는다 |

### 시작하기 전에

하나라도 아니면 시작하지 않는다.

| 확인 | 어디서 |
| --- | --- |
| staging의 "다 했는지 보기" 표 중 업로드, 휴지통, 복구, 앱이 받은 주소로 지우기 거절이 끝났다 | [STAGING.md](STAGING.md) 맨 끝 |
| staging에 환경 이름 `staging`을 적었다 | STAGING.md 12번 |
| 비밀번호 관리자에 "chaenpics prod" 항목을 새로 만들었다. 버킷 이름, R2 서명 토큰 두 값, `BACKUP_TOKEN`을 여기에 적는다. D1 id도 적어 두지만 기록용이다. 셸에는 손으로 붙여 넣지 않고 2번의 `prod_d1_id`가 계정에서 꺼낸다 | |
| APNs 키(`.p8`)가 비밀번호 관리자에 있다. staging과 같은 키를 쓴다 | [APPLE.md](APPLE.md) 6번 |

윈도우 백업(BACKUP-WINDOWS)은 시작 조건이 아니다. 폰 사진을 올린 뒤, **폰의 사진을 사진 앱에서 지우기 전에** prod로 첫 백업과 되살리기를 끝내면 된다(16번 6).

순서는 이렇다. 폰의 진짜 사진 몇 장(16번 4)이 먼저이고, 컴퓨터의 사진을 한꺼번에 올리는 일(18번)은 나중이다. Workers Paid(17번)는 컴퓨터 사진을 올리기 바로 전에만 켠다.

## 만드는 것

| 무엇 | 이름 | 레포에 적는 곳 |
| --- | --- | --- |
| Worker | `chaenpics-api-prod` | `api/wrangler.jsonc`의 `env.prod.name` |
| D1 데이터베이스 | `chaenpics-prod`, 위치 `apac` | 이름만 `database_name`에. id는 자리 표시자 `__CHAENPICS_PROD_D1_ID__` |
| R2 버킷 | 직접 정한다. `prod`가 들어가고 `staging`이 없어야 한다. 위치 `apac` | 자리 표시자 `__CHAENPICS_PROD_BUCKET__`만 |
| R2 버킷 잠금 규칙 | `keep-30-days`, 모든 파일, 30일 | 적지 않는다 |
| R2 서명 토큰 | prod 버킷 하나에만 Object Read & Write. staging 토큰을 다시 쓰지 않는다 | 적지 않는다. Worker secret으로만 |
| 환경 이름 | DB `environment` 표와 버킷 `meta/environment`에 `prod` | 적지 않는다 |
| Pages 프로젝트 | `chaenpics-web-prod` | `web/wrangler.prod.jsonc`의 `name` |
| Worker secret | 새 `SESSION_SECRET`, 새 `BACKUP_TOKEN`, staging과 같은 `APNS_PRIVATE_KEY`, 첫 로그인 뒤 `OWNER_APPLE_SUB` | 적지 않는다 |
| Apple Services ID | staging과 같은 `com.pcwadarong.chaenpics.web`에 prod 도메인과 돌아올 주소를 더한다 | `api/wrangler.jsonc`, `web/src/auth/appleId.ts`에 이미 있다 |
| 폰의 앱 | staging과 같은 번들 id `com.pcwadarong.chaenpics`. prod 앱을 깔면 staging 앱을 덮는다 | `ios/project.yml`의 `ChaenpicsProd` 스킴 |

## 멈췄다가 이어서 하기

한 번에 다 하지 않아도 된다. 멈췄으면 다음에 아래 "이어서 하기" 블록을 친 뒤 표의 "다음" 번호로 간다. **이미 끝낸 단계(특히 2번 D1, 3번 버킷)를 다시 치지 않는다.** 다시 치면 같은 이름이 있다는 오류가 나거나, 새 이름으로 하나를 더 만들게 된다.

**이어서 하기.** 0번을 친 뒤 같은 창에서 친다. 0번은 함수를 만들고 변수를 비우므로, 새 창이거나 0번을 다시 붙여 넣었으면 늘 이 블록도 친다. 버킷 이름은 비밀번호 관리자의 "chaenpics prod"에서 복사해 따옴표 안에 붙여 넣는다. 아직 만들지 않은 값의 줄은 건너뛴다. 2번 D1 전에 멈췄으면 `prod_d1_id`, `prod_d1_ok` 줄을 모두 건너뛴다(치면 `멈춘다:`가 나온다).

```bash
npx wrangler login
prod_d1_id
export CHAENPICS_PROD_BUCKET="<비밀번호 관리자의 버킷 이름>"
prod_d1_ok && echo "D1 확인: chaenpics-prod"
echo "버킷: $CHAENPICS_PROD_BUCKET"
```

`D1 확인`이 나오고 버킷 이름이 비밀번호 관리자와 같아야 한다. `prod_d1_id`는 계정의 D1 목록에서 이름이 `chaenpics-prod`인 것 하나의 id를 셸에 둔다. `멈춘다:`면 로그인한 계정이 맞는지, 2번을 했는지 본다. 다음이 7~10번이면 6번의 `read -rs` 두 줄과 `export R2_S3_ENDPOINT` 줄도 친다.

| 끝낸 단계 | 남는 것 | 다음 | 무르려면 |
| --- | --- | --- | --- |
| 1. 준비 | 없음 | 0번, 1번부터 | |
| 2. D1 | 빈 DB | 3번 | `d1 delete chaenpics-prod` |
| 3. 버킷 | 빈 버킷 | 4번 | 대시보드에서 버킷 삭제 |
| 4. 잠금 ⚠️ | 잠긴 빈 버킷 | 5번 | 규칙은 끄지 않는다(AGENTS.md 0-7). 빈 버킷을 지울 수 있는지는 해 보지 않았다 |
| 5. 잠금 확인 ⚠️ | 시험 파일. 버킷을 30일 동안 지울 수 없다 | 6번 | 30일 기다린다 |
| 6. 서명 토큰 | 대시보드의 토큰 | 7번 | 대시보드에서 토큰 삭제 |
| 7. 설정 | 맥에만 있는 두 파일 | 8번 | 다시 만들면 덮인다 |
| 8. 마이그레이션 | 빈 표 | 9번 | `d1 delete`로 DB째 |
| 9. 환경 이름 ⚠️ | 버킷 파일은 30일 동안 못 고친다. DB 줄은 지우고 다시 넣을 수 있다 | 10번 | "다시 시작하기" |
| 10. 배포 | 401로 거절하는 Worker. `OWNER_APPLE_SUB`가 없어 아무도 로그인하지 못한다 | 11번 | `wrangler delete`로 Worker만 |
| 11~13. 웹, CORS, Apple | 화면, 규칙, Apple 설정 | 다음 번호 | 각 절의 "무르려면" |
| 14. 폰의 앱 | prod 앱. staging 앱은 덮여 사라진다 | 15번 | `ChaenpicsStaging`으로 다시 깐다 |
| 15. 로그아웃 | 빠뜨리면 맥에 계정 전체 권한(지우기 포함)이 **남아 위험하다** | 16번 | |
| 16번 1~3. 사진 없는 확인 | 바뀐 것 없음 | 16번 4 | |
| 16-4. 진짜 사진 ⚠️ | 30일 동안 지울 수 없다. 사본은 R2와 폰 둘 | 16번 5 | 무르지 않는다 |
| 16번 5. 지우기 거절 | 바뀐 것 없음 | 16번 6 | |
| 16번 6. 첫 백업과 되살리기 | 윈도우 외장 디스크의 사본, 대시보드의 prod용 D1 읽기 토큰과 R2 읽기 토큰(윈도우에 저장한 값) | 컴퓨터 사진을 올릴 때가 되면 17번. 폰 사진을 사진 앱에서 지우기 전에 끝낸다 | |
| 17번. Workers Paid 켜고 다시 배포(컴퓨터 사진을 올리기 바로 전) | 유료 플랜(월 $5) | 18번 | 17번 "끄는 때와 끄기" |

| 순서를 바꿔 치면 | 일어나는 일 |
| --- | --- |
| 9번 DB 줄을 8번(마이그레이션)보다 먼저 | `no such table: environment`로 실패하고 아무것도 바뀌지 않는다. 8번을 하고 다시 친다 |
| 10번 배포를 9번보다 먼저 | 된다. 이름을 적기 전에는 휴지통 비우기만 `environment_unverified`로 멈추고, 앱의 다른 기능은 돈다 |
| 10번 배포를 8번보다 먼저 | 앱의 요청이 표가 없어 실패한다. 사진은 올라가지 않는다. 8번을 하고 다시 배포한다 |
| 12번 CORS를 11번 웹보다 먼저 | 된다. 버킷만 있으면 된다 |
| 14번 앱 로그인을 `OWNER_APPLE_SUB`보다 먼저 | 로그인이 거절되고 tail에 `sub`가 찍힌다. 14번이 이 순서를 쓴다 |
| 진짜 사진을 4번 잠금보다 먼저 | 이 순서로는 생기지 않는다. 4번 전에는 Worker도 앱도 없다 |

---

## 0. 새 창 열고 변수 비우기 ✅

터미널 창을 새로 연다. 지금 열려 있는 창(특히 staging 일을 한 창)은 쓰지 않는다.

아래 블록은 zsh 창에 그대로 붙여 넣는다. 이 문서의 코드 블록에는 `#` 설명을 두지 않는다. zsh는 설정(`interactive_comments`)이 꺼져 있으면 `#` 뒤도 명령의 인자로 넘긴다.

```bash
cd ~/chaenpics/api
unset CHAENPICS_STAGING_BUCKET CHAENPICS_STAGING_D1_ID CHAENPICS_PROD_BUCKET CHAENPICS_PROD_D1_ID \
  R2_ACCESS_KEY_ID R2_SECRET_ACCESS_KEY R2_S3_ENDPOINT CLOUDFLARE_ACCOUNT_ID CLOUDFLARE_API_TOKEN \
  RCLONE_CONFIG_STG_TYPE RCLONE_CONFIG_STG_PROVIDER RCLONE_CONFIG_STG_ACCESS_KEY_ID \
  RCLONE_CONFIG_STG_SECRET_ACCESS_KEY RCLONE_CONFIG_STG_ENDPOINT bucket config envname label secrets
env | grep -E '^(CHAENPICS_|R2_|RCLONE_|CLOUDFLARE_)' && echo "멈춘다: 위 변수가 남았다" || echo "비었다"
export WRANGLER_SEND_METRICS=false
prod_d1_id() { local id; id=$(npx wrangler d1 list --json | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{const r=JSON.parse(s).filter(d=>d.name==="chaenpics-prod");if(r.length!==1)process.exit(1);console.log(r[0].uuid)})') && [[ -n "$id" ]] || { unset CHAENPICS_PROD_D1_ID; echo "멈춘다: 계정에서 chaenpics-prod를 하나로 찾지 못했다"; return 1; }; export CHAENPICS_PROD_D1_ID="$id"; echo "D1 id를 셸에 뒀다"; }
prod_d1_ok() { npx wrangler d1 list --json | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{const r=JSON.parse(s).find(d=>d.name==="chaenpics-prod");process.exit(r&&r.uuid===process.env.CHAENPICS_PROD_D1_ID?0:1)})' || { echo "멈춘다: CHAENPICS_PROD_D1_ID가 chaenpics-prod의 id가 아니다"; return 1; }; }
prod_config() { prod_d1_ok && npm run prod:config; }
```

`cd`의 경로는 레포를 받은 곳으로 바꾼다. 마지막 세 줄은 이 창에서 쓸 함수를 만든다. `prod_d1_id`는 D1 id를 손으로 붙여 넣지 않게, 계정의 D1 목록(`d1 list --json`)에서 이름이 `chaenpics-prod`인 것 하나를 찾아 셸에 둔다. 없거나 둘 이상이면 아무 값도 두지 않고 멈춘다. `prod_config`는 셸의 D1 id가 계정의 `chaenpics-prod`의 id일 때만 `npm run prod:config`(설정 파일 만들기)를 돌린다. 0번에서 staging 변수를 비워 `prod:config` 안의 staging id 비교(`checkDistinctD1`)가 견줄 값이 없어서, 그 자리를 이것이 맡는다. 7, 10, 17번은 `npm run prod:config`를 바로 치지 않고 늘 `prod_config`를 쓴다.

> **함수는 창마다 따로고, 창을 닫으면 사라진다.** 0번을 안 친 창(새로 연 창 포함)에서 `prod_d1_id`, `prod_config`를 치면 `command not found`가 나고 뒤의 명령이 돌지 않는다. 실제로 새 창에서 이 오류로 7번 이후가 막힌 적이 있다. 그래서 함수를 쓰는 2, 7, 10, 17번 앞에 "새 창이면 0번을 다시"라고 적어 두었다. 0번은 변수를 비우므로 다시 붙여 넣은 뒤에는 "이어서 하기" 블록도 친다.

| 보이는 것 | 뜻 |
| --- | --- |
| `비었다` | 정상. 1번으로 간다 |
| 변수 이름 줄 다음 `멈춘다: 위 변수가 남았다` | 셸 설정 파일(`~/.zshrc` 등)이 값을 넣고 있다. 그 줄을 지우고 창을 새로 연 뒤 0번부터 |

## 1. 준비 ✅

```bash
git switch main && git pull --ff-only
npm ci --registry https://registry.npmjs.org
npm run prod:check
```

| 명령 | 정상 |
| --- | --- |
| `npm run prod:check` | 원격에 닿지 않는다. 끝에 출처가 `https://chaenpics-web-prod.pages.dev` 하나, 메서드 `GET`, `PUT`인 CORS 규칙과 `prod 설정과 R2 CORS 규칙을 원격에 올리지 않고 검사했어요.`가 나온다. 다른 말이면 멈춘다 |

이제 로그인한다. 브라우저가 열리고 Cloudflare 화면에서 허락을 누른다.

```bash
npx wrangler login
npx wrangler whoami
```

`whoami`에 내 이메일과 계정 이름, Account ID가 보인다. 계정이 여럿이면 staging과 같은 계정을 고른다(`export CLOUDFLARE_ACCOUNT_ID="<Account ID>"`). Account ID는 비밀번호 관리자의 "chaenpics prod"에 적는다. 5번 rclone과 윈도우 백업에 쓴다.

## 2. D1 만들기 ✅

새 창이면 0번과 "이어서 하기"의 `npx wrangler login` 줄만 먼저 한다(`prod_d1_id`가 0번에 있다).

> **설정에 추가할지 물으면 반드시 No(아니오)를 고른다.** Yes를 고르면 wrangler가 `wrangler.jsonc`를 다시 써서 파일의 모든 줄 모양이 바뀌고, 실제 D1 id와 `remote: true`가 들어간다. 그대로 커밋하면 실제 id가 레포에 올라가고, 로컬 설정에 `remote: true`가 붙는다. 3번의 버킷 만들기에서 같은 질문이 나와도 No다.

```bash
npx wrangler d1 create chaenpics-prod --location apac
git status --short
```

`git status`에 아무것도 나오지 않아야 한다. `wrangler.jsonc`가 보이면 Yes를 고른 것이다. **그 파일만** 되돌린다(다른 파일은 건드리지 않는다).

```bash
git checkout -- wrangler.jsonc
git status --short
```

다시 `git status`가 비어야 한다. 이미 만든 D1은 그대로 두면 된다. 되돌리는 것은 설정 파일뿐이다.

이제 id를 셸에 둔다. 출력의 `database_id`를 복사하지 않는다. 계정의 D1 목록에서 이름으로 꺼낸다.

```bash
prod_d1_id
echo "$CHAENPICS_PROD_D1_ID"
```

`D1 id를 셸에 뒀다`가 나오고 uuid 한 줄이 보이면 정상이다. 그 값을 비밀번호 관리자의 "chaenpics prod"에 기록으로 적는다. `멈춘다:`면 로그인한 계정이 staging과 같은지 `npx wrangler whoami`로 본다.

| 이런 글이 나오면 | 이렇게 |
| --- | --- |
| `A database with that name already exists` | 전에 만든 것이 있다. `npx wrangler d1 list`로 보고, 빈 DB면 `prod_d1_id`를 그대로 친다. 모르면 멈춘다 |

무르려면 `npx wrangler d1 delete chaenpics-prod`다. 빈 DB라 잃는 것이 없다.

## 3. R2 버킷 만들기 ✅

이름을 정한다. 소문자, 숫자, 하이픈으로 3~63자이고 `prod`가 들어가고 `staging`이 없어야 한다. 이름과 위치는 만든 뒤 바꿀 수 없다(바꾸려면 새 버킷을 만들어 옮긴다). 비밀번호 관리자에 적고 셸에 둔다.

```bash
export CHAENPICS_PROD_BUCKET="<정한 버킷 이름>"
[[ -n "$CHAENPICS_PROD_BUCKET" && "$CHAENPICS_PROD_BUCKET" == *prod* && "$CHAENPICS_PROD_BUCKET" != *staging* && "$CHAENPICS_PROD_BUCKET" != *"<"* ]] && npx wrangler r2 bucket create "$CHAENPICS_PROD_BUCKET" --location apac || echo "멈췄거나 만들지 못했다. 위 출력을 본다"
```

🛑 앞의 `[[ ]]`가 이름을 본다. 비었거나, `prod`가 없거나, `staging`이 있거나, `<`가 남아 있으면(자리 표시자를 안 바꿨으면) 만들지 않는다.

| 보이는 것 | 뜻 |
| --- | --- |
| `Created bucket '<이름>' with default storage class of Standard.` 비슷한 줄 | 정상 |
| `멈췄거나 만들지 못했다` | 위에 wrangler 오류가 없으면 이름 검사에서 멈춘 것이다. 이름을 고쳐 `export`부터 다시 |
| `The bucket you tried to create already exists` | 이름이 겹친다. 다른 이름으로 |

무르려면 대시보드 → R2 → 그 버킷 → Settings → Delete bucket이다. 4번 잠금 전의 빈 버킷이라 지울 수 있다.

## 4. 버킷 잠금 걸기 ⚠️ 되돌릴 수 없음

🛑 멈추는 확인: 셸의 버킷 이름을 한 번 더 보고 맞을 때만 잠근다.

```bash
echo "잠글 버킷: $CHAENPICS_PROD_BUCKET"
[[ -n "$CHAENPICS_PROD_BUCKET" && "$CHAENPICS_PROD_BUCKET" == *prod* && "$CHAENPICS_PROD_BUCKET" != *staging* && "$CHAENPICS_PROD_BUCKET" != *"<"* ]] && npx wrangler r2 bucket lock add "$CHAENPICS_PROD_BUCKET" keep-30-days "" --retention-days 30 || echo "멈췄거나 잠그지 못했다. 위 출력을 본다"
npx wrangler r2 bucket lock list "$CHAENPICS_PROD_BUCKET"
```

`""`는 모든 경로라는 뜻이다. 이름, 경로, 기간을 다 주어서 따로 묻지 않는다.

| 보이는 것 | 뜻 |
| --- | --- |
| `lock list`에 `keep-30-days`, 경로 없음(모든 파일), 30일 | 정상 |
| 규칙이 없거나 다르면 | 5번으로 가지 않는다. 위 `lock add`의 출력을 본다 |

이 뒤로 올린 파일은 올린 때부터 30일 동안 누구도 지우거나 덮어쓸 수 없다. 잠금 규칙은 계정 관리자가 지울 수 있지만 AGENTS.md 0-7에 따라 끄거나 바꾸지 않는다.

## 5. 잠금이 거절하는지 확인 ⚠️ 되돌릴 수 없음

시험 파일 하나를 올린다. 사진이 아닌 글자 파일이고 30일 동안 남는다. 백업은 `originals/`, `live/`, `thumbs/`만 받아서 이 파일은 백업에 가지 않는다.

```bash
printf 'chaenpics prod lock check\n' > /tmp/lock-check.txt
[[ -n "$CHAENPICS_PROD_BUCKET" && "$CHAENPICS_PROD_BUCKET" == *prod* && "$CHAENPICS_PROD_BUCKET" != *staging* && "$CHAENPICS_PROD_BUCKET" != *"<"* ]] && npx wrangler r2 object put "$CHAENPICS_PROD_BUCKET/lock-check/first.txt" --file /tmp/lock-check.txt --remote || echo "멈췄거나 올리지 못했다. 위 출력을 본다"
```

`--remote`를 빠뜨리면 맥 안의 로컬 R2에 쓰고 끝난다. 이어서 하나씩 친다.

| 시도 | 명령 | 정상 |
| --- | --- | --- |
| 덮어쓰기 | 위 `put` 줄을 한 번 더 | 거절(409가 든 오류). 같은 키 덮어쓰기는 실제로 409로 거절됐다 |
| 지우기 | `npx wrangler r2 object delete "$CHAENPICS_PROD_BUCKET/lock-check/first.txt" --remote` | **출력으로 판정하지 않는다.** 아래 두 줄이 판정한다 |
| 남았는지 | `npx wrangler r2 object get "$CHAENPICS_PROD_BUCKET/lock-check/first.txt" --remote --pipe` | `chaenpics prod lock check`가 나와야 한다. 이것이 지우기가 막혔는지를 가르는 첫째 판정이다 |

> **`object delete`는 거절됐는데도 `Delete complete.`라고 찍을 수 있다.** 실제로 잠긴 파일에 쳤을 때 그렇게 나왔고, 바로 다음 `object get`은 성공했다. 그래서 지우기가 막혔는지는 **`object get`이 파일을 돌려주는지**와 6번의 **`rclone deletefile`이 409 `ObjectLockedByBucketPolicy`로 거절되는지**로 판정한다. `Delete complete.`만 보고 멈추거나 통과로 치지 않는다.
>
> **하나라도 통과하면 멈춘다.** 덮어쓰기가 성공했거나, `object get`이 파일을 못 찾거나 내용이 다르면 잠금이 걸리지 않은 것이다. 6번으로 가지 않고 4번의 `lock list`부터 다시 본다. 6번에서 `rclone deletefile`이 지워 버려도 같다. 이 확인은 `wrangler login`의 권한(계정 전체)으로 한다. 가장 센 권한으로도 지워지지 않는 것을 보는 것이다.

## 6. 서명 토큰 만들기 ✅

Worker가 앱에 줄 업로드·다운로드 주소에 서명하는 키다. wrangler로는 만들 수 없어 대시보드에서 만든다.

1. 대시보드 → R2 → API 토큰 관리(Manage API tokens) → API 토큰 만들기
2. 이름: `chaenpics prod signing`
3. 권한: **Object Read & Write**
4. 적용 대상: **특정 버킷만** → prod 버킷 하나. 모든 버킷이나 staging 버킷을 고르지 않는다
5. 만든 뒤 보이는 **Access Key ID**와 **Secret Access Key**를 비밀번호 관리자의 "chaenpics prod"에 적는다. 한 번만 보인다. 같은 화면의 S3 주소(`https://<Account ID>.r2.cloudflarestorage.com`)도 적는다

> **이 토큰은 파일을 지울 수 있다고 보고 다룬다**(STAGING.md 5번). 막는 장치는 토큰이 prod 버킷 하나에만 닿는 것, Worker가 GET과 PUT 주소만 서명하는 것, 30일 잠금 셋이다.

이 토큰으로도 5번의 시험 파일이 지워지지 않는지 본다. 값은 비밀번호 관리자에서 복사해 `read -rs` 줄을 친 뒤 붙여 넣고 엔터를 누른다. 화면에 안 보인다. rclone이 없으면 `brew install rclone`.

```bash
read -rs R2_ACCESS_KEY_ID && export R2_ACCESS_KEY_ID
read -rs R2_SECRET_ACCESS_KEY && export R2_SECRET_ACCESS_KEY
export R2_S3_ENDPOINT="https://<Account ID>.r2.cloudflarestorage.com"
export RCLONE_CONFIG_PROD_TYPE=s3 RCLONE_CONFIG_PROD_PROVIDER=Cloudflare \
  RCLONE_CONFIG_PROD_ACCESS_KEY_ID="$R2_ACCESS_KEY_ID" RCLONE_CONFIG_PROD_SECRET_ACCESS_KEY="$R2_SECRET_ACCESS_KEY" \
  RCLONE_CONFIG_PROD_ENDPOINT="$R2_S3_ENDPOINT"
rclone ls "prod:$CHAENPICS_PROD_BUCKET/lock-check"
rclone deletefile "prod:$CHAENPICS_PROD_BUCKET/lock-check/first.txt"
```

| 명령 | 정상 |
| --- | --- |
| `rclone ls` | `first.txt` 한 줄 |
| `rclone deletefile` | 409 `ObjectLockedByBucketPolicy`로 거절. 지워졌다면 멈춘다. 이것이 지우기가 막혔는지를 가르는 둘째 판정이다(5번의 `object delete` 출력은 믿지 않는다) |
| `rclone ls`에 `SignatureDoesNotMatch` | 키를 잘못 붙였다. `read -rs` 두 줄부터 다시 |
| `rclone ls`에 `no such host` | `R2_S3_ENDPOINT`의 `<Account ID>`를 바꾸지 않았다. 그 줄부터 다시 |

마지막으로 대시보드 → R2 → API 토큰 관리에서 이 토큰의 적용 대상이 prod 버킷 하나로만 보이는지 본다. 모든 버킷이면 토큰을 지우고 다시 만든다. rclone으로는 범위를 확인할 수 없다(STAGING.md 5번 끝).

## 7. prod 설정 채우기 ✅

🛑 멈추는 확인: 0번의 `prod_config`가 D1 id를 본 뒤에만 설정을 만든다.

**새 창이면 먼저 0번 블록을 다시 붙여 넣고 "이어서 하기" 블록을 친다.** 그러지 않으면 `command not found: prod_config`가 나고 설정이 만들어지지 않는다.

```bash
prod_config || echo "멈춘다: 설정을 만들지 않았다"
git status --short
```

| 보이는 것 | 뜻 |
| --- | --- |
| `wrangler.prod.local.jsonc을 만들었어요`, `r2-cors.prod.local.json을 만들었어요`와 CORS 규칙 | 정상. 두 파일은 `api/`에 생기고 커밋하지 않는다 |
| `git status`에 아무것도 없음 | 정상. 두 파일이 보이면 멈추고 `.gitignore`를 본다 |
| `prod 버킷 이름에는 prod가 들어가야 해요` 등 | 버킷 이름 규칙(`api/staging/fill.ts`). 3번의 이름을 본다 |
| `멈춘다: CHAENPICS_PROD_D1_ID가 ...` | `prod_d1_id`를 다시 친다(이어서 하기 블록에도 있다). id를 손으로 넣은 적이 있으면 그 값이 staging의 id였을 수 있어 여기서 멈춘 것이다 |

이 아래 wrangler 명령에는 모두 `--config wrangler.prod.local.jsonc --env prod`를 붙인다. 빠뜨리면 로컬 설정을 읽어서 prod에 닿지 않는다(맨 위 설정의 DB id가 `local`이라 원격에 닿을 곳이 없다).

> **`wrangler.jsonc`가 바뀌면 배포 전에 이 파일을 다시 만든다.** 만든 때의 복사본이라, 옛 파일로 배포하면 오류 없이 새 vars가 빠진 Worker가 올라간다(STAGING.md 6번의 함정). 그래서 배포는 늘 `prod_config`로 시작한다.

## 8. D1 마이그레이션 ✅

```bash
npx wrangler d1 migrations apply DB --remote --config wrangler.prod.local.jsonc --env prod
```

적용할 목록을 보여 주고 물으면 `y`를 누른다. 끝에 마이그레이션마다 ✅가 보이면 정상이다. 시드는 넣지 않는다(`api/seed/run.ts`가 로컬에만 들어가게 막는다).

## 9. 환경 이름 적기 ⚠️ 되돌릴 수 없음

DB와 버킷에 `prod`라고 적는다. 휴지통 비우기는 둘이 같을 때만 지운다(STAGING.md 12번, `api/README.md` "환경 이름 확인"). 블록마다 값을 다시 적어서 중간에 창을 새로 열어도 된다(그때는 "이어서 하기"부터).

> **버킷 파일은 한 번 쓰면 30일 동안 고치거나 지울 수 없다.** 잘못된 이름을 쓰면 30일 동안 prod의 휴지통 비우기가 멈춘다. 사진은 지워지지 않는 쪽으로 틀린다. 그래도 버킷과 DB에 둘 다 틀린 같은 이름(예: `staging`)을 쓰면 이 확인이 막지 못하므로 값은 `prod` 그대로 친다.

**1. 이름을 확인한다.**

```bash
bucket="$CHAENPICS_PROD_BUCKET"
[[ -n "$bucket" && "$bucket" == *prod* && "$bucket" != *staging* && "$bucket" != *"<"* ]] && grep -qF "\"bucket_name\": \"$bucket\"" wrangler.prod.local.jsonc && echo "이름 확인: $bucket" || echo "멈춘다: 이름이 비었거나 prod가 없거나 staging이 있거나 설정 파일과 다르다"
[[ -n "$bucket" ]] && npx wrangler r2 object get "$bucket/meta/environment" --remote --pipe
```

`이름 확인:` 다음의 이름이 비밀번호 관리자의 버킷 이름과 같아야 한다. 마지막 줄은 처음이면 없다는 오류(`The specified key does not exist` 비슷한 글)가 맞다. 이미 `prod`가 나오면 3번은 건너뛴다. 다른 값이 나오면 멈춘다.

**2. DB에 한 줄 넣는다.**

```bash
npx wrangler d1 execute DB --remote --config wrangler.prod.local.jsonc --env prod --command "INSERT INTO environment (id, name) VALUES (1, 'prod')"
```

`environment name is written once`가 나오면 이미 줄이 있다. 4번의 `SELECT`로 값을 보고, `prod`면 그대로 둔다.

**3. 버킷에 파일을 쓴다.** ⚠️ 여기서부터 30일 동안 고칠 수 없다. 🛑 쓰기 바로 앞에서 1의 이름 확인을 다시 하고, 맞을 때만 쓴다.

```bash
bucket="$CHAENPICS_PROD_BUCKET"
label=$(mktemp)
printf 'prod\n' > "$label"
[[ -n "$bucket" && "$bucket" == *prod* && "$bucket" != *staging* && "$bucket" != *"<"* ]] && grep -qF "\"bucket_name\": \"$bucket\"" wrangler.prod.local.jsonc && npx wrangler r2 object put "$bucket/meta/environment" --file "$label" --content-type text/plain --remote || echo "멈췄거나 쓰지 못했다. 위 출력을 본다"
rm -f "$label"
```

**4. 두 쪽을 확인한다.**

```bash
npx wrangler d1 execute DB --remote --config wrangler.prod.local.jsonc --env prod --command "SELECT id, name FROM environment"
[[ -n "$CHAENPICS_PROD_BUCKET" ]] && npx wrangler r2 object get "$CHAENPICS_PROD_BUCKET/meta/environment" --remote --pipe || echo "멈춘다: CHAENPICS_PROD_BUCKET이 비었다"
```

| 확인 | 정상 |
| --- | --- |
| `SELECT` | `id` 1, `name` `prod` 한 줄 |
| `object get` | `prod` |

## 10. 배포 ✅

설정의 `secrets.required`에 다섯 개(`R2_S3_ENDPOINT`, `R2_ACCESS_KEY_ID`, `R2_SECRET_ACCESS_KEY`, `SESSION_SECRET`, `BACKUP_TOKEN`)가 있어서 첫 배포 때 다 같이 넣어야 한다. 세 R2 값은 6번에서 셸에 넣었다. `SESSION_SECRET`과 `BACKUP_TOKEN`은 여기서 staging과 다른 값으로 새로 만든다. 같으면 staging의 로그인 토큰이 prod에서 통한다.

**새 창이면 먼저 0번 블록을 다시 붙여 넣고 "이어서 하기" 블록, 6번의 `read -rs` 두 줄과 `export R2_S3_ENDPOINT` 줄을 친다.** 0번이 없으면 `command not found: prod_config`로 멈춘다.

```bash
secrets=$(mktemp)
BACKUP_TOKEN=$(openssl rand -base64 32)
prod_config && SESSION_SECRET=$(openssl rand -base64 32) BACKUP_TOKEN="$BACKUP_TOKEN" node -e 'const e = process.env; const s = { R2_S3_ENDPOINT: e.R2_S3_ENDPOINT, R2_ACCESS_KEY_ID: e.R2_ACCESS_KEY_ID, R2_SECRET_ACCESS_KEY: e.R2_SECRET_ACCESS_KEY, SESSION_SECRET: e.SESSION_SECRET, BACKUP_TOKEN: e.BACKUP_TOKEN }; const bad = Object.keys(s).filter((k) => !s[k] || s[k].includes("<")); if (bad.length) { console.error("비었거나 자리 표시자 그대로다: " + bad.join(" ")); process.exit(1) } console.log(JSON.stringify(s))' > "$secrets" && npx wrangler deploy --config wrangler.prod.local.jsonc --env prod --secrets-file "$secrets" && echo "배포했다" || echo "멈췄다: 위 출력을 본다"
rm -P "$secrets"
```

`SESSION_SECRET`은 이 명령 안에서만 만들어지고 셸에도 화면에도 남지 않는다. 다시 알 필요가 없는 값이다(바꾸면 모든 로그인이 풀릴 뿐이다). 임시 파일은 레포 밖 `/var/folders/` 아래에 생기고 마지막 줄이 지운다.

| 보이는 것 | 뜻 |
| --- | --- |
| 바인딩 표(`env.DB (chaenpics-prod)`, `env.BUCKET (<버킷>)`, vars), `Deployed chaenpics-api-prod triggers`, 주소 `https://chaenpics-api-prod.<서브도메인>.workers.dev`, `배포했다` | 정상. 트리거 줄에 `schedule:`이 **없어야** 한다 |
| `멈춘다: CHAENPICS_PROD_D1_ID가 ...` | 7번 표와 같다. 설정도 secret 파일도 만들지 않고 멈춘다 |
| `비었거나 자리 표시자 그대로다: R2_ACCESS_KEY_ID` 등 | 6번의 `read -rs`나 `R2_S3_ENDPOINT`의 `<Account ID>`를 다시 한다 |
| `required secrets have not been set` | 위 파일에 빠진 값이 있다. `멈췄다:`를 보고 블록을 처음부터 다시 친다 |
| 트리거 줄에 `schedule: ...`이 보임 | **멈추고 바로 `npx wrangler delete --config wrangler.prod.local.jsonc --env prod`로 내린다.** prod에 cron이 들어간 것이다. 레포의 설정이 바뀐 것이니 이슈에 남긴다 |
| `vars exist at the top level, but not on env.prod.vars` 경고 | 맨 위의 `LOCAL_DEV`가 prod에 없어서 나는 경고다. 그대로 둔다. `LOCAL_DEV`를 prod에 넣으면 안 된다 |

계정에 `workers.dev` 서브도메인이 없으면 처음 배포할 때 정하라고 묻는다. staging을 만들 때 이미 정했으면 묻지 않는다.

**`배포했다`가 나왔을 때만** `BACKUP_TOKEN`을 비밀번호 관리자에 옮긴다. 배포가 실패했으면 옮기지 않는다. 블록을 다시 치면 새 값이 만들어진다.

클립보드 기록 앱(Raycast, Paste 등)을 쓰면 끄고 한다. 켜 두면 토큰이 기록에 남는다.

```bash
printf '%s' "$BACKUP_TOKEN" | pbcopy
```

비밀번호 관리자의 "chaenpics prod" 항목에 `BACKUP_TOKEN`으로 붙여 넣은 뒤 클립보드와 변수를 비운다.

```bash
pbcopy < /dev/null; unset BACKUP_TOKEN
```

**로그인 없이 거절하는지 본다.** 주소는 배포 출력이나 대시보드 → Workers & Pages → `chaenpics-api-prod`에서 복사한다. 이 주소는 레포에 적지 않는다.

```bash
curl -s -w ' %{http_code}\n' https://chaenpics-api-prod.<내 workers.dev 서브도메인>.workers.dev/folders
```

`{"error":"unauthorized"} 401`이 와야 한다. 다른 답(특히 폴더 목록)이 오면 멈추고 `npx wrangler delete --config wrangler.prod.local.jsonc --env prod`로 내린다.

**APNs 키를 넣는다.** staging과 같은 `.p8`이다. 비밀번호 관리자에서 파일을 다운로드 폴더로 받은 뒤 넣고 바로 지운다.

```bash
npx wrangler secret put APNS_PRIVATE_KEY --config wrangler.prod.local.jsonc --env prod < ~/Downloads/AuthKey_2W2HAJ3XJR.p8
rm -P ~/Downloads/AuthKey_2W2HAJ3XJR.p8
npx wrangler secret list --config wrangler.prod.local.jsonc --env prod
```

`secret list`에 이름만 여섯 개(`APNS_PRIVATE_KEY`, `BACKUP_TOKEN`, `R2_ACCESS_KEY_ID`, `R2_S3_ENDPOINT`, `R2_SECRET_ACCESS_KEY`, `SESSION_SECRET`)가 보이면 정상이다. `OWNER_APPLE_SUB`는 14번에서 넣는다.

> **왜 `SESSION_SECRET`과 `BACKUP_TOKEN`을 `--secrets-file`로 넣나.** staging은 두 값을 `wrangler secret put`으로만 넣었다([APPLE.md](APPLE.md) 7번). 그때는 Worker가 이미 있었고 두 값이 `secrets.required`에 뒤늦게 들어갔다. prod는 첫 배포부터 다섯 개가 다 필요해서, Worker가 없는 채로 `secret put`을 먼저 하는 길(아직 해 보지 않음)보다 한 번에 넣는 쪽을 골랐다. 두 값은 사람이 보거나 붙여 넣지 않고 `openssl`에서 바로 레포 밖 임시 파일로 가고, 배포 직후 지운다.

무르려면 `npx wrangler delete --config wrangler.prod.local.jsonc --env prod`다. Worker와 secret만 내리고 D1과 R2는 그대로 둔다.

## 11. 웹 올리기 (Pages) ✅

같은 창에서 `web/`으로 간다. wrangler와 로그인은 api의 것을 그대로 쓴다. 자세한 까닭은 [web/README.md](../web/README.md) "prod에 올리기"에 있다.

```bash
cd ../web
npm ci --registry https://registry.npmjs.org
npm test
../api/node_modules/.bin/wrangler pages project create chaenpics-web-prod --production-branch main
npm run deploy:prod
```

| 명령 | 정상 | 이런 글이 나오면 |
| --- | --- | --- |
| `pages project create` | 주소 `https://chaenpics-web-prod.pages.dev`가 나온다 | 이름이 겹친다고 하면 **멈춘다.** 주소가 바뀌면 `WEB_ORIGIN`, CORS, Apple 설정, `web/wrangler.prod.jsonc`를 같이 고치는 PR이 필요하다 |
| `npm run deploy:prod` | `chaenpics-web-prod → chaenpics-api-prod` 다음 올리기 출력 | `Pages 설정이 환경과 맞지 않아요`면 올라가지 않은 것이다. 레포를 `git pull`했는지 본다 |

`--project-name`을 손으로 붙여 `wrangler pages deploy`를 치지 않는다. prod 화면이 staging Worker에 붙을 수 있다(web/README).

```bash
curl -s -w ' %{http_code}\n' https://chaenpics-web-prod.pages.dev/api/folders
```

| 답 | 뜻 |
| --- | --- |
| `{"error":"unauthorized"} 401` | Worker에 닿았다 |
| `{"error":"api_unavailable"} 502` | 바인딩이 Worker를 찾지 못했다. 10번의 Worker 이름을 본다 |

401은 staging Worker도 똑같이 준다. 그래서 대시보드 → Workers & Pages → `chaenpics-web-prod` → 설정(Settings) → 바인딩(Bindings)에서 `API`가 `chaenpics-api-prod`인지 눈으로 본다. `chaenpics-api-staging`이면 멈추고 `pages project delete`로 내린다.

무르려면 `../api/node_modules/.bin/wrangler pages project delete chaenpics-web-prod`다. 화면 파일만 있어서 D1과 R2는 그대로다. 다시 `api/`로 돌아간다.

```bash
cd ../api
```

## 12. 버킷 CORS 걸기 ✅

웹이 올리기와 ZIP 내보내기 때 R2에 직접 보내는 요청을 허락한다. 규칙은 7번이 만든 `r2-cors.prod.local.json`이다. `staging/r2-cors.json`에서 출처만 prod 웹 주소로 바꾼 것이라 따로 고칠 것이 없다.

```bash
[[ -n "$CHAENPICS_PROD_BUCKET" && "$CHAENPICS_PROD_BUCKET" == *prod* && "$CHAENPICS_PROD_BUCKET" != *staging* ]] && test -f r2-cors.prod.local.json && npx wrangler r2 bucket cors set "$CHAENPICS_PROD_BUCKET" --file r2-cors.prod.local.json || echo "멈췄거나 걸지 못했다. 위 출력을 본다"
npx wrangler r2 bucket cors list "$CHAENPICS_PROD_BUCKET"
```

`set`은 덮어쓸지 묻는다. `list`에 출처 `https://chaenpics-web-prod.pages.dev` 하나, 메서드 `GET`, `PUT`, 헤더 `content-type`, `if-none-match`, `x-amz-checksum-sha256`만 보여야 한다. `DELETE`나 `*`가 보이면 멈춘다. 브라우저 확인은 로그인 뒤 16번에서 한다.

무르려면 `npx wrangler r2 bucket cors delete "$CHAENPICS_PROD_BUCKET"`이다. 웹의 올리기와 내보내기만 막히고 파일은 그대로다.

## 13. Apple Services ID에 prod 주소 더하기 ✅

[developer.apple.com](https://developer.apple.com/account) → Certificates, Identifiers & Profiles → Identifiers → 오른쪽 위 목록에서 **Services IDs** → `com.pcwadarong.chaenpics.web` → Sign in with Apple 옆 **Configure**.

| 칸 | 더할 값 | 지우지 않는 값 |
| --- | --- | --- |
| Domains and Subdomains | `chaenpics-web-prod.pages.dev`(`https://` 없이) | `chaenpics-web-staging.pages.dev` |
| Return URLs | `https://chaenpics-web-prod.pages.dev/login`(끝에 `/` 없이) | staging 줄 |

Primary App ID는 `com.pcwadarong.chaenpics` 그대로 둔다. 다르면 앱과 웹이 다른 `sub`를 받아 웹 로그인이 조용히 거절된다([APPLE.md](APPLE.md) 4번). 마지막 화면의 Save까지 눌러야 저장된다(버튼 순서는 열어 보지 못했다).

## 14. 폰의 앱을 prod로 바꾸고 내 `sub` 넣기 ✅

**1. staging 앱을 정리한다.** [APPLE.md](APPLE.md) 3번 "prod 앱으로 바꾸기"의 표대로 업로드 큐를 비우고 설정 탭에서 로그아웃한다.

**2. prod 앱을 깐다.** 주소의 서브도메인은 10번에서 본 것이다. `ios/`에서 친다.

```bash
cd ../ios
sub="<내 workers.dev 서브도메인>"
[[ -n "$sub" && "$sub" != *"<"* && "$sub" != *staging* ]] && printf 'CHAENPICS_API_BASE_URL = https:/$()/chaenpics-api-prod.%s.workers.dev\n' "$sub" > Config/Prod.local.xcconfig || echo "멈춘다: 서브도메인을 바꾸지 않았다"
git status --short Config/
xcodegen generate
cd ../api
```

`git status`에 아무것도 나오지 않아야 한다. Xcode에서 `ChaenpicsProd` 스킴과 폰을 고르고 Run. 첫 줄의 `<...>`를 서브도메인으로 바꾼다. 레포의 `SUBDOMAIN` 자리 표시자 그대로거나 주소에 `staging`이 들어 있으면 빌드도 멈춘다(`ios/scripts/check-local-only.sh`). 설치한 날을 달력에 적는다. 1년 뒤 앱이 열리지 않으면 같은 방법으로 다시 깐다.

**3. 로그를 띄우고 로그인한다.** [APPLE.md](APPLE.md) 8번을 prod에 한다. `OWNER_APPLE_SUB`가 비어 있어서 첫 로그인은 거절되고, 로그에 내 `sub`가 한 줄 찍힌다. staging과 같은 값일 것으로 짐작하지만 옮겨 넣지 않고 prod 로그로 다시 본다.

```bash
npx wrangler tail --config wrangler.prod.local.jsonc --env prod
```

이 창을 띄운 채 폰의 prod 앱에서 Apple로 로그인을 누른다. 로그에 `sub` 줄과 `로그인 거절: subject`가 보인다. `sub`가 하나뿐인지 보고 Ctrl+C로 tail을 끈다. 여러 개면 넣지 않고 다시 한다. prod Worker도 로그를 대시보드(Workers & Pages → `chaenpics-api-prod` → Observability)에 7일 남겨서, tail을 놓친 줄은 거기서 찾는다.

```bash
read -rs OWNER_APPLE_SUB && printf '%s' "$OWNER_APPLE_SUB" | npx wrangler secret put OWNER_APPLE_SUB --config wrangler.prod.local.jsonc --env prod
unset OWNER_APPLE_SUB
```

`read -rs` 뒤에 로그의 `sub` 값을 붙여 넣고 엔터. `Success! Uploaded secret OWNER_APPLE_SUB`가 나오면 앱에서 로그인을 다시 누른다. 들어가면 빈 받은 편지함이 보인다.

| 로그인 화면에서 | 볼 곳 |
| --- | --- |
| "서버에 닿지 못했어요" | `Prod.local.xcconfig`의 주소, 10번의 `curl` |
| "이 Apple 계정은 들어올 수 없어요"가 계속 | tail을 다시 띄우고 `로그인 거절:` 뒤의 이유를 APPLE.md 8번 표에서 찾는다 |

## 15. 로그아웃 ✅

```bash
npx wrangler logout
unset R2_ACCESS_KEY_ID R2_SECRET_ACCESS_KEY R2_S3_ENDPOINT CLOUDFLARE_ACCOUNT_ID \
  RCLONE_CONFIG_PROD_TYPE RCLONE_CONFIG_PROD_PROVIDER RCLONE_CONFIG_PROD_ACCESS_KEY_ID \
  RCLONE_CONFIG_PROD_SECRET_ACCESS_KEY RCLONE_CONFIG_PROD_ENDPOINT
```

`wrangler login`의 권한은 계정 전체라 파일과 버킷을 지울 수 있다. 맥에 지우기 권한이 남지 않게 만들기가 끝나면 바로 로그아웃한다(AGENTS.md 0-3). 뒤에서 다시 로그인이 필요한 절은 그 절 안에서 로그인하고 끝에 다시 이 15번을 친다. `CHAENPICS_PROD_D1_ID`와 `CHAENPICS_PROD_BUCKET`은 비밀번호 관리자에 있으니 창을 닫아도 된다.

## 16. 만든 뒤 확인

**1~3은 사진 없이 한다.** 4부터 진짜 사진이 들어간다.

**1. 다른 Apple 계정이 거절되는지.** 맥의 Safari 개인 정보 보호 창에서 `https://chaenpics-web-prod.pages.dev`를 열고 다른 Apple 계정으로 로그인한다. "이 Apple 계정은 들어올 수 없어요"가 나와야 한다. 다른 Apple 계정이 없으면 하지 못했다고 "다 했는지 보기"에 적는다.

**2. 웹에 내 계정으로 로그인되는지.** 보통 창에서 같은 주소로 내 Apple 계정 로그인. 빈 받은 편지함이 보여야 한다. 개발자 도구(⌥⌘I) → 저장 공간 → 쿠키에 `__Host-session`이 있어야 한다.

**3. 잠금과 토큰을 대시보드에서 직접 본다(이슈 #18 "prod 첫 업로드 전에 버킷 잠금과 토큰 권한을 사람이 직접 확인").**

| 볼 곳 | 정상 |
| --- | --- |
| 대시보드 → R2 → prod 버킷 → Settings → Bucket lock rules(버킷 잠금 규칙) | `keep-30-days`, 모든 경로, 30일 하나 |
| 대시보드 → R2 → API 토큰 관리 | prod 서명 토큰의 권한이 Object Read & Write, 적용 대상이 prod 버킷 하나 |
| 6번 | 서명 토큰으로 `rclone deletefile`이 거절됐다 |

**4. 진짜 사진 몇 장.** ⚠️ 올린 사진은 30일 동안 지울 수 없다.

🛑 하나라도 아니면 올리지 않는다.

| 확인 | 아니면 |
| --- | --- |
| 폰 앱에 staging의 가짜 사진이 하나도 보이지 않는다(prod는 비어 있다) | staging에 붙은 앱이다. 14번 2를 다시 본다 |
| 1~3이 모두 맞았다 | 그 줄로 돌아간다 |
| 가져오기 확인 시트의 **"올린 뒤 사진 앱에서 지우기"**, 필름 가져오기 시트의 **"가져온 뒤 사진 앱에서 지우기"**를 껐다 | 끈다. 가져오기 시트의 토글은 매번 켜진 채로 열린다 |

사진 3~5장을 가져온다. 라이브 포토 한 장을 섞으면 영상까지 본다. 맥의 prod 웹에서도 같은 사진이 보여야 한다. 웹에서 한 장을 원본으로 받아 열어 본다(CORS GET). 웹에서 가짜가 아닌 JPEG 한 장을 끌어다 올려 본다(CORS PUT). 막히면 개발자 도구 콘솔에 `blocked by CORS policy`가 찍힌다. 12번을 다시 본다.

이어서 한 장을 휴지통에 넣고 복구한다. 원래 폴더로 돌아와야 한다. "비우기"는 하지 않는다. 올린 지 30일 안이라 잠금이 막아 `original_remains`로 실패할 뿐이다.

**5. 앱이 받은 주소로 지우기가 거절되는지.** 웹에서 사진을 열고 개발자 도구 → 네트워크에서 `r2.cloudflarestorage.com`으로 간 GET 요청의 주소를 복사한다. 5분 안에 친다. 이 주소는 채팅에 붙여 넣지 않는다.

```bash
curl -s -o /dev/null -w '%{http_code}\n' -X DELETE '<복사한 주소>'
curl -s -o /dev/null -w '%{http_code}\n' '<복사한 주소>'
```

첫 줄은 4로 시작하는 거절(보통 403), 둘째 줄은 200이어야 한다. 서명에 GET이 들어 있어 DELETE로는 쓸 수 없다. 첫 줄이 2로 시작하면 멈추고 이슈에 남긴다. 둘째 줄이 403이면 5분이 지난 것이니 주소를 새로 복사한다.

**6. 첫 백업과 되살려 보기(윈도우).** 4~5 뒤에 하고, **폰 사진을 사진 앱에서 지우기 전**에 끝낸다. 윈도우 백업을 먼저 연습하는 것은 prod를 여는 조건이 아니다. 컴퓨터 사진을 올리는 18번보다 앞서야 하는 것도 아니다. 지켜야 하는 것은 폰 사진을 지우기 전이라는 것 하나다. [BACKUP-WINDOWS.md](BACKUP-WINDOWS.md)를 `$BackupEnv = "prod"`로 처음부터 한다. 1번에서 prod 폴더와 이름표를 만들고, 4번에서 prod용 D1 읽기 토큰과 R2 읽기 토큰을 새로 만들고(staging 것을 다시 쓰지 않는다), 5번에서 `prod-*` 값 여덟 개를 저장한다. 서버 주소는 10번의 api 주소, `backup-token`은 10번에서 비밀번호 관리자에 넣은 prod `BACKUP_TOKEN`이다.

| 단계 | 정상 |
| --- | --- |
| BACKUP-WINDOWS 7번 읽기 전용 확인 | D1 토큰이 코드 7500으로 거절 |
| 8번 dry-run | `photos` 줄 수가 4에서 올린 장 수와 맞는다. 몇 배 다르면 staging의 D1 id를 저장한 것이다 |
| 9번 백업 | `백업을 마치고 서버에 기록했어요.` |
| 10번 확인 | `백업이 서버 목록과 맞아요.` |
| 11번 사진 열어 보기 | 되살린 폴더의 사진이 열린다 |

D1 백업 파일(`E:/chaenpics-prod/d1/chaenpics-d1-<시각>.sql`)은 맥으로 옮겨 [api/README.md](../api/README.md) "D1 되살리기"대로 로컬 wrangler에 넣고 폴더와 사진 수가 보이는지 본다. 윈도우에서 바로 해 보는 길은 확인하지 못했다.

> **"사진 앱에서 지우기"는 6을 끝내기 전에는 누르지 않는다.** 이것이 윈도우 백업의 시작 시점이다. 앱이 막지 않는다. 첫 백업 전에 지우면 30일 뒤에는 사진이 R2 한 곳에만 남고, iCloud 사진을 켜 두었으면 iCloud에서도 같이 지워진다.

## 17. Workers Paid 한 달

Cloudflare 유료 플랜(Workers Paid, 계정당 월 $5)은 컴퓨터에서 사진을 한꺼번에 올리는 한 달만 쓴다(소유자 결정). 무료 플랜으로는 한꺼번에 올리기가 하루 한도에 걸린다.

| 무료 한도 | 무료 | 유료 | 한꺼번에 올릴 때 |
| --- | --- | --- | --- |
| D1 쓴 행 | 하루 10만 | 월 5,000만 포함 | 사진 행, 태그, 변경 기록을 합치면 하루 2만 장에서 넘을 수 있다(추정). 넘으면 그날 남은 쓰기가 실패한다 |
| Worker 요청 | 하루 10만(Pages Functions와 합산) | 월 1,000만 포함 | 사진마다 3번 안팎(추정) |
| Worker CPU | 요청당 10ms | 기본 30초 | 배포한 Worker에서 잰 적이 없다 |
| D1 DB 하나 크기 | 500MB | 10GB | 2만 장에 100MB~200MB로 어림한다(추정) |
| D1 Time Travel | 7일 | 30일 | |

출처: [Workers pricing](https://developers.cloudflare.com/workers/platform/pricing/), [Workers limits](https://developers.cloudflare.com/workers/platform/limits/), [D1 pricing](https://developers.cloudflare.com/d1/platform/pricing/), [D1 limits](https://developers.cloudflare.com/d1/platform/limits/)(2026-12-26 확인). R2 저장비는 Workers 플랜과 따로 내고, 단가는 [PLAN.md](PLAN.md) "비용 비교"에 있다.

### 켜는 때

컴퓨터 사진을 올리기(18번) 바로 전이다. 폰 사진을 올리는 16번 4는 무료 플랜으로 하고, 16번 1~5가 끝난 뒤에 켠다. 16번 6(윈도우 백업)은 켜는 조건이 아니다. 일찍 켜면 올리는 데 쓸 날이 줄어든다.

1. 대시보드 → Workers & Pages → 플랜(Plans) → Workers Paid를 고른다. 메뉴 이름은 열어 보지 못했다. 찾기 어려우면 대시보드 → Manage account → Billing에서 찾는다. **누르면 등록한 카드에서 월 $5(세금 별도)가 나간다.** 포함량을 넘으면 Worker 요청 100만 건당 $0.30, D1 쓴 행 100만 줄당 $1가 더 붙는다([Workers pricing](https://developers.cloudflare.com/workers/platform/pricing/), [D1 pricing](https://developers.cloudflare.com/d1/platform/pricing/)).
2. **Worker를 다시 배포한다.** 유료로 바꾸기 전에 배포한 Worker는 유료의 CPU 한도를 저절로 받지 않는다([Workers limits](https://developers.cloudflare.com/workers/platform/limits/)). 새 창에서 0번 블록을 다시 붙여 넣고 "이어서 하기"를 친 뒤 다시 배포한다. 0번이 없으면 `prod_config`가 `command not found`로 멈춘다.

```bash
prod_config && npx wrangler deploy --config wrangler.prod.local.jsonc --env prod || echo "멈췄다: 위 출력을 본다"
npx wrangler logout
```

secret은 배포해도 지워지지 않아서 `--secrets-file` 없이 된다. Cloudflare 문서가 `--secrets-file`에 없는 secret은 이전 버전에서 이어진다고 적는다([Secrets](https://developers.cloudflare.com/workers/configuration/secrets/), 2026-12-26 확인). prod에서 돌려 본 적은 아직 없다. `required secrets have not been set`이 나오면 6번의 `read -rs` 세 줄로 R2 값을 넣고 10번의 블록에서 `SESSION_SECRET`, `BACKUP_TOKEN`을 빼고 친다. 트리거 줄에 `schedule:`이 없어야 하는 것은 10번과 같다.

3. 켠 날을 달력에 적는다. 끄는 날은 그로부터 한 달 안에 잡는다.

### 쓰는 동안

- 18번으로 올린다.
- 분석(얼굴, 흐림 점수, 비슷한 사진)은 끄는 기준이 아니다. 앱은 폰에 받아 둔 썸네일만 읽어 분석해서(`ios/Chaenpics/Analysis/AnalysisImageSource.swift`의 `SavedThumbnailSource`), 컴퓨터에서 올린 사진은 앱에서 그 사진을 볼 때 썸네일을 받고 그 뒤에 분석된다. 무료로 돌아간 뒤에도 보는 만큼 조금씩 이어진다. 분석하려고 그리드를 끝까지 넘길 필요는 없다.

> **하루에 사진을 아주 많이 넘겨 보면 무료 한도에 닿을 수 있다(추정).** 분석 결과를 서버에 적을 때 사진 한 장에 D1 쓴 행이 열 줄 안팎이다(흐림 점수 1줄, 얼굴마다 얼굴 줄과 색인 2개로 3줄, 묶인 사진은 묶음 줄과 색인, 요청마다 기록 1줄. 코드로 센 것이고 재 보지는 않았다). 무료는 하루 10만 줄이라 하루에 1만 장 안팎을 처음 보면 닿는다. 닿으면 그날 남은 시간(한국 시각 오전 9시까지) D1 요청이 거절되어 앱의 쓰기와 목록이 실패하고, 분석은 다음에 앱을 열 때 이어진다. 사진은 지워지지 않는다.

### 끄기 전에 확인할 것

모두 맞아야 끈다. 하나라도 아니면 그 달은 그대로 둔다. 로그인이 필요한 명령은 새 창에서 0번과 "이어서 하기"를 친 뒤 하고, 끝나면 15번처럼 로그아웃한다.

| 확인 | 하는 법 | 정상 | 아니면 |
| --- | --- | --- | --- |
| 다 올렸다 | [BULK_UPLOAD.md](BULK_UPLOAD.md) 11번의 `verify` | | 다 올린 뒤에 끈다 |
| D1 크기 | 아래 명령. staging도 `chaenpics-staging`으로 같이 본다 | 각각 500MB보다 넉넉히 작다(400MB 아래로 잡는다) | **끄지 않는다.** 무료로 돌아가면 어떻게 되는지 공식 문서에 없다 |
| 백업 한 번 | 다 올린 뒤 BACKUP-WINDOWS 9번, 10번(처음이면 16번 6부터) | `백업이 서버 목록과 맞아요.` | 무료로 돌아가면 Time Travel이 30일에서 7일로 준다. 그 전에 사본을 하나 만든다 |

```bash
npx wrangler d1 info chaenpics-prod
```

`d1 info`의 크기 줄(`database_size` 비슷한 이름)을 본다.

### 끄는 때와 끄기

위 확인이 모두 맞은 날, 켠 지 한 달이 되기 전에 끈다. 대시보드 → Workers & Pages → 플랜(Plans)에서 Free로 바꾼다(메뉴 이름은 열어 보지 못했다). Workers 문서는 유료에서 무료로 내릴 때 Durable Object(키-값 저장 방식) 이름 공간을 먼저 지우라고 한다. 이 프로젝트는 Durable Object를 쓰지 않는다(`api/wrangler.jsonc`에 없다).

끈 뒤에는 다시 무료 한도다. 평소처럼 하루 몇십 장을 올리는 데는 걸리지 않는다. 끈 것이 바로 적용되는지 결제 주기가 끝날 때 적용되는지는 확인하지 못했다.

## 18. 컴퓨터에서 한꺼번에 올리기

소유자의 윈도우 PC에서 [BULK_UPLOAD.md](BULK_UPLOAD.md)의 순서를 따른다. `scripts/bulk-upload`가 사진 폴더를 읽기만 하며 올리고, 다 올린 뒤 `verify`로 파일마다 서버에 있는지 본다.

그 문서에도 있지만 여기서 다시 지킬 것은 이렇다.

- 폰 사진(16번 4)을 올린 뒤에 시작한다. 17번의 Workers Paid는 이 일을 시작하기 바로 전에만 켠다.
- R2 저장이 무료 10GB를 넘는 달부터 저장비가 카드로 나간다. 계정 단위라 staging 버킷과 합산될 수 있다(단가는 [PLAN.md](PLAN.md) "비용 비교").
- 처음에는 한 달치나 폴더 하나(수백 장)로 시작해서 웹과 앱에 보이는지 보고 늘린다.
- 다 올리면 `verify`와 윈도우 백업을 끝내기 전에는 컴퓨터 원본을 지우지 않는다.
- 다 올리면 17번 "끄기 전에 확인할 것"으로 간다.

## 정기 실행(cron)은 처음에 켜지 않는다

prod Worker에는 예약 실행이 없다(`api/wrangler.jsonc`의 `env.prod`에 `triggers`가 없고, `api/test/safety.test.ts`가 staging 밖의 cron을 막는다). 없으면 이렇다.

| 하지 않는 일 | 영향 |
| --- | --- |
| 버린 지 30일이 넘은 휴지통 사진 지우기 | 저장 용량만 는다. 사진은 남는 쪽이다 |
| 백업, 블로그 대기 알림 | 오지 않는다. 백업은 달력에 적어 손으로 한다 |
| 지운 하루 메모의 글 없애기 | 변경 기록에 남는다 |

"비우기"는 cron 없이 앱의 요청으로 돈다. 처음 요청은 남기고 알리기만 하고, 24시간이 지난 뒤 앱을 열면 앱이 다시 요청해서 그때 지운다(`api/README.md` "지우는 조건"). 같은 비우기 코드를 거쳐서 9번의 환경 이름이 맞을 때만 지운다.

**켜는 때.** 아래가 모두 끝난 뒤, 소유자가 따로 정한다.

| 앞 조건 | 어디서 |
| --- | --- |
| staging 예약 실행의 첫 실행 로그, 알림, **30일 뒤 실제로 지워진 것** | STAGING.md 11번의 4~6. staging에서 켠 날로부터 30일 뒤에야 끝난다 |
| staging에 환경 이름을 적은 뒤 비우기가 돈 로그 | STAGING.md 12번의 6 |
| prod 환경 이름(9번)과 첫 백업, 되살려 보기(16번 6) | 이 문서. 환경 이름은 2026-12-26에 적었고, 백업은 아직 |
| `env.prod.triggers`를 더하고 `safety.test.ts`가 prod를 받게 고치는 PR을 소유자가 확인하고 머지 | 그 PR |

머지한 뒤 17번 "켜는 때" 2처럼 새 창이면 0번을 다시 붙여 넣고 `prod_config`부터 다시 배포하고, 트리거 줄에 `schedule: 0 19 * * *`가 보이는지, 다음 새벽 4시(한국 시각) 첫 실행 로그를 STAGING.md 11번 4의 표처럼 본다. 지나간 실행은 같은 곳의 대시보드 안내대로 `chaenpics-api-prod`에서 7일 안에 본다.

## 다 했는지 보기

"했나" 칸의 **했다**는 2026-12-26에 소유자가 prod에서 직접 한 것이다. **아직**은 하지 않았다. 빈 칸은 그날 결과를 받지 못한 것이라 했다고 적지 않는다.

| 확인 | 어디서 | 했나 |
| --- | --- | --- |
| 새 창에서 staging 변수가 비었다 | 0번 | |
| `lock list`에 `keep-30-days`, 모든 경로, 30일 | 4번 | 했다 |
| 대시보드의 Bucket lock rules에서 잠금 규칙을 직접 본다 | 16번 3 | 아직 |
| 잠긴 파일의 덮어쓰기가 409로 거절되고, 지우기 뒤에도 `object get`이 파일을 돌려준다(`wrangler login`) | 5번 | 했다 |
| 서명 토큰이 잠긴 파일을 지우지 못한다 | 6번 | 했다 |
| 서명 토큰이 prod 버킷 하나에만 닿는다(대시보드에서 직접 본다) | 16번 3 | 아직 |
| D1을 만들었다 | 2번 | 했다 |
| 버킷을 만들고 잠갔다 | 3번, 4번 | 했다 |
| 마이그레이션을 적용했다 | 8번 | 했다 |
| DB와 버킷의 환경 이름이 `prod` | 9번 4 | 했다 |
| 배포 출력에 `schedule:`이 없다 | 10번 | |
| 로그인 없는 요청이 401 | 10번(api), 11번(웹) | |
| api와 웹을 배포했다 | 10번, 11번 | 했다 |
| 웹 `/api`가 `chaenpics-api-prod`에 붙었다 | 11번 대시보드 바인딩 | 했다(웹에서 사진이 보였다) |
| `secret list`에 여섯 개, 14번 뒤 `OWNER_APPLE_SUB`까지 일곱 개 | 10번, 14번 | |
| 버킷 CORS가 prod 출처 하나, GET과 PUT만 | 12번 | |
| 폰의 prod 앱에 내 계정으로 로그인된다 | 14번 | 했다 |
| 맥에서 로그아웃했다 | 15번 | 했다 |
| 다른 Apple 계정이 거절된다 | 16번 1 | 아직 |
| 웹에 내 계정으로 로그인된다 | 16번 2 | 했다 |
| 폰의 진짜 사진 몇 장이 앱과 웹에 보이고, 휴지통과 복구가 된다 | 16번 4 | 했다 |
| 웹의 올리기와 원본 받기가 CORS에 막히지 않는다 | 16번 4 | |
| 앱이 받은 주소로 DELETE가 거절된다(prod) | 16번 5 | 아직 |
| 첫 윈도우 백업이 서버와 맞고 되살린 사진이 열린다 | 16번 6 | 아직 |
| D1 백업을 로컬에 넣어 폴더와 사진 수가 보인다 | 16번 6 | 아직 |
| Workers Paid를 켜고 다시 배포했다(컴퓨터 사진을 올리기 바로 전) | 17번 | 아직 |
| 컴퓨터 사진 수백 장을 올려 웹과 앱에서 본다 | 18번 | 아직 |
| 끄기 전 확인(다 올림, D1 크기, 백업)이 끝나고 무료로 돌아갔다 | 17번 | 아직 |
| 정기 실행(cron)을 켠다 | "정기 실행" 절 | 아직. 처음에는 켜지 않는다 |

## 잘못 만들었을 때 다시 시작하기

**16번 4(진짜 사진) 전까지만** 이 방법을 쓴다. 사진을 올린 뒤에는 무엇도 지우지 않고 멈춘 뒤 이슈에 남긴다.

| 잘못된 것 | 다시 하는 법 |
| --- | --- |
| Worker 설정(vars, 이름) | `npx wrangler delete --config wrangler.prod.local.jsonc --env prod` 뒤 10번부터. secret도 같이 지워져서 10번 블록을 다시 친다 |
| D1(이름, 위치) | `npx wrangler d1 delete chaenpics-prod` 뒤 2번(`prod_d1_id`가 새 id를 셸에 둔다) → 비밀번호 관리자의 D1 id 기록 바꾸기 → 7번 → 8번 → 9번 2 → 10번. 3~6번은 다시 하지 않는다. 버킷과 그 안의 `prod` 파일은 그대로 쓴다 |
| 버킷, 4번 잠금 전 | 대시보드에서 버킷을 지우고 3번부터 |
| 버킷, 5번 시험 파일을 올린 뒤(이름이나 위치가 틀림) | 그 버킷은 30일 동안 지울 수 없다. 새 이름으로 3번부터 하고, `CHAENPICS_PROD_BUCKET`과 비밀번호 관리자를 바꾼다. 6번에서 새 버킷용 서명 토큰을 만들고 옛 버킷에만 닿는 토큰은 대시보드에서 지운다. 옛 버킷에는 시험 파일과 환경 이름 파일만 있는지 대시보드 → R2 → 그 버킷 → Objects에서 보고, 30일 뒤 지울지는 소유자가 정한다 |
| 서명 토큰(범위, 권한) | 대시보드에서 지우고 6번부터. 이미 배포했으면 새 값으로 `wrangler secret put R2_ACCESS_KEY_ID`, `R2_SECRET_ACCESS_KEY`를 다시 넣는다 |
| 버킷의 환경 이름이 `prod`가 아님 | 30일 동안 고칠 수 없다. 그동안 prod의 비우기만 멈춘다. 30일 뒤 STAGING.md 12번처럼 고치거나 새 버킷으로 다시 한다 |
| DB의 환경 이름 | `DELETE FROM environment` 뒤 9번 2부터(STAGING.md 12번) |
| Pages 이름 | `pages project delete chaenpics-web-prod` 뒤 11번부터 |
| `OWNER_APPLE_SUB`를 잘못 넣음 | 14번 3을 다시 한다. 넣으면 덮어쓴다 |

## 아직 해 보지 않은 것

2026-12-26에 소유자가 prod를 끝까지 만들어서 이 문서의 원격 명령 대부분을 실제로 거쳤다. 아래는 그때 해 보지 않았거나, 해 봤는데 문서와 달랐던 것이다. 해 보고 다르면 이 문서를 고친다. 이 PR은 원격에 명령을 치지 않았고, 아래 "확인한 것"의 prod 항목은 소유자의 보고에 따른다.

| 무엇 | 확인한 것 | 해 보지 않은 것 |
| --- | --- | --- |
| 0번 `prod_d1_id`, `prod_d1_ok`, `prod_config` | 소유자가 prod를 만들 때 `prod_d1_ok`, `prod_config`로 설정을 만들고 배포했다. 새 창에서 0번을 안 쳐서 `command not found`가 난 적이 있다. 이 PR이 더한 `prod_d1_id`는 가짜 `d1 list --json`으로 zsh에서 돌렸다(`chaenpics-prod` 하나면 id를 두고, 없거나 둘 이상이거나 빈 출력이면 아무 값도 두지 않고 멈춘다) | `prod_d1_id`를 실제 wrangler 출력으로 |
| 2번 `d1 create`의 설정 추가 질문 | Yes를 고르면 `wrangler.jsonc` 전체 줄 모양이 바뀌고 `remote: true`가 붙었다. `git checkout -- wrangler.jsonc`로 그 파일만 되돌린다 | 3번 `r2 bucket create`가 같은 질문을 하는지 |
| 3, 4, 5, 9, 12번의 이름 확인 줄, 14번 서브도메인 확인 | 소유자가 prod에서 이 줄들을 거쳐 버킷, 잠금, 환경 이름, 앱 로그인까지 끝냈다. 빈 값, `staging`이 든 이름 등에서 멈추는 것은 가짜 값으로 zsh에서 돌렸다 | 이름이 틀린 채 실제 wrangler로 멈추는 것 |
| 5번 잠긴 파일 지우기의 판정 | `object delete`가 거절됐는데도 `Delete complete.`를 찍었고, 직후 `object get`은 성공했다. 같은 키 덮어쓰기는 409로 거절됐다. 지우기는 `object get`과 `rclone deletefile`의 409 `ObjectLockedByBucketPolicy`로 판정한다 | |
| 10번 첫 배포에 다섯 secret을 `--secrets-file`로 | 소유자가 prod api를 배포했다. 값이 비면 멈추고 `SESSION_SECRET`이 셸에 남지 않는 것은 가짜 R2 값으로 돌렸다. `--secrets-file`이 있는 것은 `wrangler deploy --help`(4.176.0)로 봤다 | 이 문서의 블록 그대로 통과했는지는 소유자 보고에 따로 없다 |
| 17번 다시 배포를 `--secrets-file` 없이 | | 이미 있는 secret으로 `secrets.required`가 통과하는지(Workers Paid를 아직 켜지 않았다) |
| 17번 Workers Paid 켜기와 끄기 | 공식 문서의 가격과 한도 | 대시보드 메뉴 이름, 끈 것이 언제 적용되는지, 500MB를 넘은 DB가 무료로 내려가면 어떻게 되는지(문서에 없다) |
| Workers Paid를 켜고 끄는 것이 R2 단가에 닿는지 | R2 문서: 2027-01-01 이후 구독하거나 다시 구독하면 처음부터 $0.0185 | R2 구독이 Workers 플랜과 따로라 바뀌지 않는다고 보지만 확인하지 못했다 |
| 17번 분석 결과를 적는 D1 쓴 행 수 | 사진 한 장에 열 줄 안팎을 `api/src/routes/people.ts`(얼굴), `photos.ts`(흐림), `similar.ts`(묶음)와 마이그레이션의 색인으로 셌다 | 실제 쓴 행 수와, 하루에 몇 장을 보면 무료 한도에 닿는지 |
| 11번, 16번 3의 대시보드 메뉴 이름 | | 열어 보지 못했다(Bindings, Bucket lock rules) |
| 4번 잠금을 건 빈 버킷을 지울 수 있는지 | | 해 보지 않았다 |
| 16번 1 다른 Apple 계정이 거절되는지(prod) | | 하지 않았다 |
| 16번 5 앱이 받은 주소로 DELETE가 거절되는지(prod) | staging에서는 거절됐다(STAGING.md 11번 1) | prod에서는 하지 않았다 |
| 16번 6 윈도우 백업과 D1 되살리기 | 맥 로컬에서 staging 백업으로 D1 되살리기를 해 봤다(api/README) | 윈도우에서, 원격 D1에 넣는 것. 윈도우 백업 자체도 아직이다 |
| 18번 한꺼번에 올리기, 수백 장 | | 문서가 아직 없고 올려 본 적도 없다 |
| 정기 실행(cron) | prod에는 켜지 않았다 | 켠 적이 없다. 조건은 "정기 실행" 절에 있다 |
