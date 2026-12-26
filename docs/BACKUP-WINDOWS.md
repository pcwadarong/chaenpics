# 윈도우에서 prod 백업하기

윈도우 PC에서 R2의 사진과 D1의 사진 정보를 외장 디스크로 받고, 받은 것이 맞는지 확인하는 순서다. 위에서 아래로 한 번 따라 하면 되고, 두 번째부터는 [12. 다음부터 할 때](#12-다음부터-할-때)만 본다.

> **윈도우에서 아직 실제로 해 보지 않았다.** 이 문서는 맥에서 staging으로 한 번 통과한 순서(`scripts/backup.sh`, `scripts/verify-backup.ts`)를 윈도우에 옮겨 쓴 것이다. 스크립트가 윈도우에서 깨질 자리는 코드로 읽어 확인했고, 바깥 도구의 동작은 아래에 링크한 공식 문서로 확인했다. 처음 한 번은 prod 대신 staging으로 따라 해 보고, 다른 말이 나오면 그 자리를 이 문서에 고쳐 적는다.

```
 R2 버킷 ──rclone copy(읽기만)──┐
                               ├─▶ 외장 디스크(NTFS)  D:/chaenpics-prod/
 D1 ──exportD1.ts(읽기만)──────┘        originals/ live/ thumbs/ d1/
                                             │
               서버의 사진 목록 ──verify-backup.ts로 견주기
```

맥 문서와 같은 스크립트를 쓴다. 스크립트가 무엇을 왜 하는지는 [api/README.md "백업"](../api/README.md#백업)과 [docs/BACKUP.md](BACKUP.md)에 있고, 이 문서는 윈도우에서 치는 명령만 다룬다.

## 0. 무엇으로 돌리나: Git Bash

명령은 윈도우의 **PowerShell**에서 친다. `scripts/backup.sh`는 bash 스크립트라서, Git for Windows에 들어 있는 bash(Git Bash)를 PowerShell에서 불러 돌린다. node와 rclone은 윈도우용을 그대로 쓴다.

| | Git Bash (고름) | WSL2 (안 고름) |
| --- | --- | --- |
| 설치 | 설치 파일 세 개. 다시 시작하지 않아도 된다 | 관리자 권한으로 `wsl --install`, 다시 시작, 리눅스 사용자와 비밀번호를 따로 만든다([Microsoft 문서](https://learn.microsoft.com/en-us/windows/wsl/install)) |
| 외장 디스크 | `D:/`로 바로 쓴다 | `/mnt/d`로 보인다. 윈도우 디스크를 리눅스 쪽에서 쓰는 길이 따로 있어서 느리고, 켠 뒤에 꽂은 디스크는 직접 붙여야 할 수 있다(확인하지 못했다) |
| D1 파일 링크(아래 함정) | 윈도우 node가 NTFS에 바로 건다 | 리눅스 쪽에서 윈도우 디스크에 링크가 걸리는지 확인하지 못했다 |
| 비밀 값 보관 | PowerShell의 DPAPI 암호화를 그대로 쓴다 | 리눅스 쪽에는 키체인 같은 것이 없어서 따로 마련해야 한다 |
| 함정 | 줄 끝(CRLF), 경로를 `D:/`로 적어야 함 | 위 표의 것 |

WSL2는 스크립트가 맥과 거의 같게 도는 장점이 있지만, 터미널에 익숙하지 않으면 리눅스와 윈도우 두 세계를 오가는 일이 더 어렵다. Git Bash의 함정 두 개는 레포와 이 문서가 막는다.

> **`bash`라고만 치지 않는다.** WSL이 깔린 PC에서는 PowerShell의 `bash`가 Git Bash가 아니라 WSL을 연다. 이 문서는 늘 전체 경로(`$GitBash`)로 부른다.

## 1. 준비물: 외장 디스크를 NTFS로

**백업 디스크는 NTFS여야 한다.** D1 파일은 다 쓴 뒤에 최종 이름으로 링크를 걸어 만든다. 같은 이름이 있으면 덮어쓰지 않으려고 이렇게 한다. exFAT, FAT32 디스크는 링크를 만들 수 없어 D1 백업이 실패한다. 새로 산 외장 디스크는 exFAT인 경우가 많다.

확인: 파일 탐색기 → 내 PC → 외장 디스크를 오른쪽 클릭 → 속성 → **파일 시스템** 칸. 또는 PowerShell에서(`D`는 그 디스크의 문자):

```powershell
Get-Volume -DriveLetter D | Select-Object DriveLetter, FileSystemType, SizeRemaining
```

정상이면 `FileSystemType`이 `NTFS`다.

> ⚠️ **포맷은 디스크의 모든 파일을 지운다.** exFAT이면 NTFS로 포맷해야 하는데, 그 디스크에 다른 파일이나 예전 사진 백업이 있으면 먼저 다른 곳에 옮긴다. 디스크 문자를 한 번 더 보고, 내장 디스크(`C:`)가 아닌지 확인한다. 포맷: 탐색기에서 디스크를 오른쪽 클릭 → 포맷 → 파일 시스템 `NTFS`, 빠른 포맷 → 시작.

받을 폴더를 만든다. 환경 이름을 폴더 이름에 넣어서 staging과 섞이지 않게 한다.

```powershell
New-Item -ItemType Directory D:/chaenpics-prod
```

## 2. 설치

시작 메뉴에서 **터미널**(또는 Windows PowerShell)을 연다. 관리자 권한은 필요 없다. 아래 세 줄을 한 줄씩 친다. 설치 창이 뜨면 기본값으로 넘긴다.

```powershell
winget install --id Git.Git -e
winget install --id OpenJS.NodeJS.LTS -e
winget install --id Rclone.Rclone -e
```

설치가 끝나면 **터미널 창을 닫고 새로 연다.** 열려 있던 창은 새 프로그램의 위치를 모른다. 새 창에서 확인한다.

```powershell
git --version      # git version 2.xx.x.windows.x
node --version     # v22.19.0 이상. v24.x.x도 된다
rclone version     # rclone v1.xx.x
Test-Path "$env:ProgramFiles\Git\bin\bash.exe"   # True
```

Node는 22.19 이상이어야 한다(`api/package.json`의 `engines`). 스크립트를 `.ts` 그대로 돌리는 기능과 `import.meta.main`이 22.18부터 있다([Node 문서](https://nodejs.org/api/typescript.html), [import.meta.main](https://nodejs.org/api/esm.html#importmetamain)). rclone의 winget 설치는 [rclone 문서](https://rclone.org/install/)에 있다.

## 3. 레포 받기

```powershell
git clone https://github.com/pcwadarong/chaenpics.git "$HOME\chaenpics"
cd "$HOME\chaenpics"
git ls-files --eol scripts/backup.sh
```

정상이면 마지막 줄에 `w/lf`가 보인다.

> **`w/crlf`가 보이면 bash가 스크립트를 읽지 못한다.** 윈도우의 Git은 기본 설정에서 줄 끝을 CRLF로 바꿔 받고, bash는 줄 끝의 `\r`을 명령의 일부로 읽어 `$'\r': command not found`로 멈춘다. 레포의 `.gitattributes`가 `*.sh`를 LF로 받게 해서([gitattributes 문서](https://git-scm.com/docs/gitattributes)) 지금 받으면 `w/lf`다. 그래도 `w/crlf`면 `$HOME\chaenpics` 폴더를 지우고 다시 받는다. 이 폴더에는 코드만 있다.

npm 설치(`npm ci`)는 하지 않아도 된다. 백업과 확인 스크립트는 의존성이 없다.

## 4. 토큰 만들기

Cloudflare 대시보드에서 prod용으로 두 개를 만든다. staging 것을 다시 쓰지 않는다. 화면 이름은 이 레포의 다른 문서에 적힌 것을 따랐고, 한글 화면에서 직접 확인하지는 못했다.

### D1 읽기 토큰

[api/README.md "D1 읽기 토큰"](../api/README.md#d1-읽기-토큰)의 1~5번과 같다.

| 칸 | 고를 것 |
| --- | --- |
| 어디서 | Manage account → Settings → **Account API tokens**(계정 API 토큰) → 토큰 만들기 |
| 권한 | **Account / D1 / Read** 하나만. D1 Edit, R2, Workers는 넣지 않는다 |
| 대상 계정 | 이 계정 하나. D1 데이터베이스 하나로 좁히는 칸은 없어서 계정 전체 범위다 |
| 만료 | 1년 |

만들면 토큰 값이 한 번만 보인다. 창을 닫기 전에 5번으로 보관한다. 계정 id와 prod D1의 database id도 같이 보관한다. 계정 id는 대시보드 주소나 계정 홈에, database id는 대시보드 → D1 → prod 데이터베이스 화면에 있다.

### R2 읽기 토큰

[docs/STAGING.md 5번](STAGING.md#5-서명-토큰-만들기-)과 같은 화면이지만 권한이 다르다.

| 칸 | 고를 것 |
| --- | --- |
| 어디서 | 대시보드 → R2 → **API 토큰 관리** → API 토큰 만들기 |
| 권한 | **Object Read only**. API 이름으로는 `Workers R2 Storage Bucket Item Read`(객체를 읽고 목록을 본다)다. Object Read & Write를 고르지 않는다 |
| 적용 대상 | **특정 버킷만** → prod 버킷 하나 |

만들면 **Access Key ID**와 **Secret Access Key**가 한 번만 보인다([Cloudflare 문서](https://developers.cloudflare.com/r2/api/tokens/)). 둘 다 5번으로 보관한다.

### BACKUP_TOKEN

prod Worker에 넣은 `BACKUP_TOKEN`이다([docs/APPLE.md 7번](APPLE.md#7-비밀-값을-worker에-넣기)). 비밀번호 관리자의 "chaenpics prod BACKUP_TOKEN" 항목에서 복사해 5번으로 보관한다. staging 값과 다르다.

## 5. 값 보관: DPAPI로 암호화한 파일

토큰과 id는 레포, 메모장, 평문 파일에 두지 않는다. PowerShell의 `ConvertFrom-SecureString`으로 암호화해 내 사용자 폴더에 둔다. 키를 따로 주지 않으면 윈도우의 DPAPI로 암호화한다([Microsoft 문서](https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.security/convertfrom-securestring)). DPAPI는 이 PC의 이 윈도우 사용자로 로그인했을 때만 풀린다. 파일이 다른 PC로 복사돼도 거기서는 풀리지 않는다.

먼저 두 함수를 만든다. 이 터미널 창에서만 살아 있어서 창을 새로 열면 다시 붙여 넣는다.

```powershell
$SecretDir = "$env:USERPROFILE\chaenpics-secrets"
function Save-ChaenpicsSecret([string]$Name) {
  New-Item -ItemType Directory -Force $SecretDir | Out-Null
  Read-Host -AsSecureString "$Name 값을 붙여 넣고 엔터" | ConvertFrom-SecureString | Set-Content "$SecretDir\$Name.txt"
}
function Read-ChaenpicsSecret([string]$Name) {
  [System.Net.NetworkCredential]::new("", (Get-Content "$SecretDir\$Name.txt" | ConvertTo-SecureString)).Password
}
```

값마다 한 줄씩 치고, 물으면 복사해 둔 값을 붙여 넣는다(Ctrl+V 또는 오른쪽 클릭). 붙여 넣은 값은 `*`로만 보이고 명령 기록에도 남지 않는다.

```powershell
Save-ChaenpicsSecret prod-d1-token
Save-ChaenpicsSecret prod-account-id
Save-ChaenpicsSecret prod-d1-database-id
Save-ChaenpicsSecret prod-r2-access-key-id
Save-ChaenpicsSecret prod-r2-secret-access-key
Save-ChaenpicsSecret prod-backup-token
Get-ChildItem $SecretDir   # 파일 여섯 개. 열어 보면 긴 숫자와 글자만 있다
```

이름 앞의 `prod-`가 staging 값과 섞이지 않게 막는다. staging도 윈도우에서 하려면 `staging-`으로 따로 저장한다.

> **이 방법이 막는 것과 못 막는 것.** 파일을 훔쳐 다른 PC로 가져가면 풀 수 없다. 하지만 내 윈도우 계정으로 실행되는 프로그램은 풀 수 있다. 맥의 키체인과 비슷한 수준이다. 값이 샜다고 의심되면 대시보드에서 토큰을 지우고 새로 만든 뒤 다시 저장한다.

윈도우 자격 증명 관리자를 쓰지 않은 것은 PowerShell에서 값을 꺼내려면 모듈을 따로 설치해야 해서다.

## 6. 환경 변수 채우기

스크립트는 설정을 환경 변수로만 받는다. rclone 설정도 `rclone config` 파일을 만들지 않고 `RCLONE_CONFIG_<이름>_*` 환경 변수로 준다([rclone 문서](https://rclone.org/docs/#config-file), [R2 설정](https://rclone.org/s3/#cloudflare-r2)). 아래 블록은 터미널 창을 닫으면 사라진다. 백업할 때마다 새 창을 열고 5번의 함수와 이 블록을 붙여 넣는다.

`<...>`는 prod 서버를 만든 뒤 채운다. prod는 아직 없다.

```powershell
cd "$HOME\chaenpics"
$GitBash = "$env:ProgramFiles\Git\bin\bash.exe"

$env:CHAENPICS_BACKUP_DEST = "D:/chaenpics-prod"                 # 1번에서 만든 폴더. / 로 적는다
$env:CHAENPICS_API_URL = "https://<prod 서버 주소>"               # 맥에서 backup.sh에 쓰는 것과 같은 주소
$env:CHAENPICS_BACKUP_SOURCE = "prod:<prod 버킷 이름>"

$env:CHAENPICS_D1_ACCOUNT_ID = Read-ChaenpicsSecret prod-account-id
$env:CHAENPICS_D1_DATABASE_ID = Read-ChaenpicsSecret prod-d1-database-id
$env:CHAENPICS_D1_TOKEN = Read-ChaenpicsSecret prod-d1-token
$env:CHAENPICS_BACKUP_TOKEN = Read-ChaenpicsSecret prod-backup-token

$env:RCLONE_CONFIG_PROD_TYPE = "s3"
$env:RCLONE_CONFIG_PROD_PROVIDER = "Cloudflare"
$env:RCLONE_CONFIG_PROD_REGION = "auto"
$env:RCLONE_CONFIG_PROD_ENDPOINT = "https://$env:CHAENPICS_D1_ACCOUNT_ID.r2.cloudflarestorage.com"
$env:RCLONE_CONFIG_PROD_ACCESS_KEY_ID = Read-ChaenpicsSecret prod-r2-access-key-id
$env:RCLONE_CONFIG_PROD_SECRET_ACCESS_KEY = Read-ChaenpicsSecret prod-r2-secret-access-key
```

오류 없이 끝나면 아무것도 찍히지 않는다. 빨간 글씨가 나오면 [13. 자주 나는 오류](#13-자주-나는-오류)를 본다.

> **경로는 `D:/...`로 적는다.** Git Bash 모양(`/d/chaenpics-prod`)으로 적으면 bash 안에서는 되지만, PowerShell에서 바로 돌리는 확인 스크립트(10번)가 폴더를 찾지 못한다. `D:\...`도 될 것 같지만 확인하지 못했다.

> **rclone 이름(`prod`)을 한 글자로 짓지 않는다.** 윈도우의 rclone은 `d:`처럼 한 글자 이름을 드라이브로 읽는다([rclone 문서](https://rclone.org/docs/#valid-remote-names)).

### staging과 prod가 섞이지 않았는지

환경마다 다른 값이 넷이다. 하나라도 다른 환경 것이 들어가면 어떻게 되는지와 어디서 잡히는지다.

| 값 | 다른 환경 것이 들어가면 | 잡는 곳 |
| --- | --- | --- |
| 백업 폴더 | prod 사진이 staging 폴더에 섞인다 | 폴더 이름에 환경 이름을 넣는다(`chaenpics-prod`). 6번 블록의 첫 줄을 눈으로 본다 |
| D1 database id | **오류 없이** staging의 사진 정보가 prod 백업으로 남고, prod 서버에 기록돼 30일 동안 알림이 오지 않는다. D1 토큰이 계정 전체를 읽어서다 | 8번 dry-run의 `photos` 줄 수가 앱에 보이는 사진 수와 같은지 본다 |
| R2 버킷 | 다른 환경의 사진을 받는다 | 10번 확인에서 `[빠진 것]`이 쏟아진다 |
| BACKUP_TOKEN | 백업 끝에 서버가 401로 거절하고 1로 끝난다 | 9번 끝의 오류. 기록이 안 남을 뿐 파일은 그대로다 |

## 7. 읽기 전용인지 확인 (토큰을 만든 뒤 한 번)

D1 토큰에 쓰기 권한이 없는지 본다. 마이그레이션 기록의 한 줄에 같은 값을 다시 쓰는 문장을 보내 본다. 내용은 그대로다([api/README.md "D1 읽기 토큰"](../api/README.md#d1-읽기-토큰)과 같은 문장). 6번 블록을 넣은 창에서 친다.

```powershell
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12   # 오래된 PowerShell이 TLS 1.0으로 붙지 않게
$d1Url = "https://api.cloudflare.com/client/v4/accounts/$env:CHAENPICS_D1_ACCOUNT_ID/d1/database/$env:CHAENPICS_D1_DATABASE_ID/raw"
try {
  Invoke-RestMethod -Method Post -Uri $d1Url -Headers @{ Authorization = "Bearer $env:CHAENPICS_D1_TOKEN" } `
    -ContentType "application/json" -Body '{"sql":"UPDATE d1_migrations SET name = name WHERE id = 1"}' | ConvertTo-Json -Depth 6
} catch { $_.ErrorDetails.Message }
```

| 보이는 것 | 뜻 |
| --- | --- |
| `"success": false`, 코드 `7500`, "You do not have permission to perform this operation." | 읽기 전용이다. 다음으로 간다 |
| `"success": true`이고 `changes`가 1 | 쓰기 권한이 있다. 멈추고 대시보드에서 토큰을 지운 뒤 4번부터 다시 만든다 |

토큰은 인자가 아니라 PowerShell 안의 헤더로 넘어가서 다른 프로그램의 명령 줄에 보이지 않는다.

**R2 토큰은 대시보드에서만 본다.** R2 → API 토큰 관리에서 만든 토큰의 권한이 Object Read only이고, 적용 대상이 prod 버킷 하나인지 본다. 쓰기를 시험해 보지 않는 건, 쓰기가 되는 토큰이었다면 시험 파일이 prod 버킷에 들어가 잠금 때문에 30일 동안 지울 수 없어서다.

## 8. dry-run

받을 것만 보여주고 파일도 서버 기록도 만들지 않는다.

```powershell
& $GitBash scripts/backup.sh --dry-run; "끝나는 값: $LASTEXITCODE"
```

정상이면 이렇게 끝난다. 줄 수는 예시다.

```
D1을 읽을 수 있어요. 표마다 줄 수: {"folders":12,"photos":1204,"tags":18,...}
... NOTICE: <파일 이름>: Skipped copy as --dry-run is set ...
dry-run이라 복사도 기록도 하지 않았어요.
끝나는 값: 0
```

- **`photos` 줄 수가 앱의 사진 수와 같은지 본다.** 다르면 `prod-d1-database-id`에 다른 DB의 id가 들어간 것이다(6번 표).
- `NOTICE` 줄은 받아 올 파일마다 하나씩 나온다. 처음에는 사진 수만큼 많다.

## 9. 백업

백업하는 동안 앱과 웹에서 사진을 올리거나 고치지 않는다. D1을 표마다 따로 읽어서, 그 사이 바뀌면 실패로 끝난다. PC가 잠들지 않게 전원을 꽂아 둔다.

```powershell
& $GitBash scripts/backup.sh; "끝나는 값: $LASTEXITCODE"
```

정상이면 이렇게 보인다. 사진을 받는 동안에는 아무것도 찍히지 않아서 처음에는 한참 멈춘 것처럼 보인다. 탐색기에서 `D:/chaenpics-prod/originals`의 파일 수가 느는지 보면 된다.

```
D1을 D:\chaenpics-prod\d1\chaenpics-d1-2026-12-26T031500Z.sql에 남겼어요. 표마다 줄 수: {...}
{"...서버의 응답..."}
백업을 마치고 서버에 기록했어요.
끝나는 값: 0
```

중간에 끊겼으면 같은 명령을 다시 친다. 이미 받은 파일은 건너뛴다. 스크립트는 R2와 디스크의 파일을 지우거나 원본을 고쳐 쓰지 않는다(`rclone copy`와 `--immutable`). 실패했을 때 나오는 말은 [api/README.md "백업"](../api/README.md#백업)의 표에 있다.

## 10. 웹 쿠키로 확인

디스크의 원본과 라이브 영상이 서버 목록과 같은지 크기와 SHA-256으로 견준다. 디스크와 서버 어느 쪽에도 쓰지 않는다. 결과 읽는 법은 [docs/BACKUP.md "결과 읽는 법"](BACKUP.md#2-결과-읽는-법)이다.

1. Chrome이나 Edge로 prod 웹 주소에 로그인한다.
2. F12로 개발자 도구를 열고 **Application**(애플리케이션) → **Cookies** → 웹 주소 → `__Host-session` 줄의 **Value**를 복사한다.
3. 6번 블록을 넣은 창에서 친다. 쿠키를 물으면 붙여 넣는다.

```powershell
$env:CHAENPICS_WEB_SESSION = [System.Net.NetworkCredential]::new("", (Read-Host -AsSecureString "쿠키 값")).Password
node scripts/verify-backup.ts; "끝나는 값: $LASTEXITCODE"
```

정상이면 끝 줄이 이렇다. 해시를 재느라 디스크 속도만큼 걸린다.

```
서버 목록의 파일 1204개 중 1204개가 백업과 같아요.
빠진 것 0개, 다른 것 0개, 서버에 없는 여분 0개.

백업이 서버 목록과 맞아요.
끝나는 값: 0
```

`CHAENPICS_API_URL`이 웹 주소면 끝에 `/api`를 붙인다. 6번처럼 Worker 주소를 썼으면 그대로 된다.

> **쿠키는 로그인 그 자체다.** 파일이나 메모에 적지 않고, 다 보면 창을 닫는다(11번까지 할 거면 11번 뒤에). 복사한 쿠키는 웹에서 로그아웃해도 최대 30일 살아 있다([docs/BACKUP.md](BACKUP.md#1-확인-스크립트로-백업-보기)).

탐색기가 폴더에 `desktop.ini`, `Thumbs.db`를 만들면 `[여분] 이름이 해시 모양이 아니에요`로 나온다. 문제로 세지 않는다.

## 11. 사진 열어 보기

백업 디스크의 파일은 옮기거나 고치지 않는다. 바탕 화면의 새 폴더로 **복사**해서 연다. 내장 디스크에 원본 크기만큼 빈 공간이 있어야 한다.

```powershell
$restore = "$HOME\Desktop\chaenpics-restore-$(Get-Date -Format yyyyMMdd)"
if (Test-Path $restore) { "이미 있어요: $restore. 예전 폴더에 섞지 않게 멈췄어요" } else {
  New-Item -ItemType Directory $restore | Out-Null
  Copy-Item -Recurse "$env:CHAENPICS_BACKUP_DEST/originals", "$env:CHAENPICS_BACKUP_DEST/live" $restore
  "복사했어요: $restore"
}
```

복사한 폴더도 같은 스크립트로 본다. 10번의 쿠키가 들어 있는 창에서 친다. 백업 폴더 값은 이 한 번만 바꾸고 바로 되돌린다.

```powershell
$backupDest = $env:CHAENPICS_BACKUP_DEST
$env:CHAENPICS_BACKUP_DEST = $restore; node scripts/verify-backup.ts; $env:CHAENPICS_BACKUP_DEST = $backupDest
explorer.exe "$restore\originals"
```

- 파일 이름은 원본의 SHA-256이고 확장자는 올릴 때의 것이다. 원래 파일 이름은 D1 백업의 `file_name`에 있다.
- 몇 장을 사진 앱으로 열어 끝까지 보이는지, 오른쪽 클릭 → 속성 → 자세히에서 찍은 날짜가 있는지 본다.
- 아이폰의 `.heic`와 라이브 영상(`live/*.mov`)은 윈도우에 코덱이 없으면 열리지 않는다. Microsoft Store의 "HEIF 이미지 확장"과 "HEVC 비디오 확장"이 필요할 수 있다(확인하지 못했다). 열리지 않는 것은 파일이 망가진 게 아니다. 10번 확인이 해시로 내용을 이미 봤다.

다 봤으면 `$restore` 폴더를 휴지통으로 옮겨도 된다. 경로가 `Desktop\chaenpics-restore-...`인지, 백업 디스크(`D:`)가 아닌지 한 번 더 보고 옮긴다. 그리고 터미널 창을 닫는다. 창을 닫으면 환경 변수의 토큰과 쿠키가 같이 사라진다.

## 12. 다음부터 할 때

한 달에 한 번쯤이다. 서버는 마지막 백업 뒤 30일이 지나면 알림을 보낸다.

1. 외장 디스크를 꽂고 탐색기에서 `D:/chaenpics-prod`가 보이는지 본다. 문자가 `E:`로 바뀌었으면 6번 블록의 첫 줄을 바꾼다.
2. 새 터미널 창을 연다.
3. `git -C "$HOME\chaenpics" pull`로 레포를 최신으로 받는다.
4. 5번의 함수 블록, 6번 블록을 붙여 넣는다.
5. `& $GitBash scripts/backup.sh --dry-run` → `photos` 줄 수가 앱과 같은지 본다.
6. `& $GitBash scripts/backup.sh` → "백업을 마치고 서버에 기록했어요."
7. 10번으로 확인 → "백업이 서버 목록과 맞아요."
8. 창을 닫는다.

토큰은 1년마다 만료된다. 만료되면 4번에서 새로 만들고 5번의 `Save-ChaenpicsSecret`으로 같은 이름에 다시 저장한다. 덮어써진다.

## 13. 자주 나는 오류

| 보이는 것 | 왜 | 할 일 |
| --- | --- | --- |
| `$'\r': command not found`, `set: pipefail\r: invalid option` | 스크립트의 줄 끝이 CRLF다 | 3번의 `git ls-files --eol`을 보고, `w/crlf`면 레포 폴더를 지우고 다시 받는다 |
| "Linux용 Windows 하위 시스템에 설치된 배포가 없습니다" 같은 WSL 안내 | `bash`라고만 쳐서 WSL이 열렸다 | `& $GitBash ...`로 친다. `$GitBash`가 비었으면 6번 블록의 둘째 줄을 다시 친다 |
| `'winget'은(는) ... 인식되지 않습니다` | 윈도우가 오래돼 winget이 없다 | Microsoft Store에서 "앱 설치 관리자"를 업데이트한다 |
| `rclone이 없어요`, `node가 없어요`, `git`을 인식하지 못함 | 설치 전에 연 창이다 | 창을 닫고 새로 연다 |
| `복사해 둘 폴더가 없어요` | 디스크가 빠졌거나 문자가 바뀌었다(`D:` → `E:`) | 디스크를 꽂고 탐색기에서 문자를 본 뒤 `CHAENPICS_BACKUP_DEST`를 고친다. 스크립트는 아무것도 하지 않고 멈췄다 |
| `환경 변수를 채워 주세요: ...` | 6번 블록을 넣지 않은 창이다 | 5번 함수와 6번 블록을 붙여 넣는다 |
| `Get-Content : ... 경로를 찾을 수 없습니다` | 5번에서 그 이름으로 저장하지 않았다 | `Get-ChildItem $SecretDir`로 파일 이름을 보고 빠진 것을 저장한다 |
| `ConvertTo-SecureString : Key not valid for use in specified state` | 다른 윈도우 사용자나 다른 PC에서 저장한 파일이다 | 이 PC, 이 사용자로 5번을 다시 한다 |
| `백업 파일을 최종 이름으로 만들지 못했어요 ... exFAT` | 디스크가 NTFS가 아니다 | 1번을 본다. 사진 복사는 됐지만 서버에 기록하지 않았다 |
| `D1이 읽기를 거절했어요(HTTP 401 ...)` 또는 `403` | 토큰이 틀렸거나 만료됐거나 권한이 D1 Read가 아니다 | 4번에서 새로 만들어 5번으로 다시 저장한다 |
| `Chaenpics의 D1이 아니거나 비어 있어요`, `사진이 한 장도 없어요` | database id가 다른 DB다 | `prod-d1-database-id`를 다시 저장한다 |
| rclone의 `SignatureDoesNotMatch`, `AccessDenied`, `403` | R2 키가 틀렸거나 다른 버킷용이다 | `CHAENPICS_BACKUP_SOURCE`의 버킷 이름과 R2 토큰의 적용 대상을 본다 |
| `immutable file modified` | 디스크의 원본과 R2의 같은 이름 파일이 다르다 | **디스크의 파일을 지우지 않는다.** [api/README.md "백업"](../api/README.md#백업)의 표대로 어느 쪽이 맞는지 본다 |
| `복사는 끝났지만 서버에 기록하지 못했어요` (curl 401) | `BACKUP_TOKEN`이 이 서버의 것이 아니다 | `prod-backup-token`을 비밀번호 관리자의 prod 값으로 다시 저장한다 |
| 확인에서 401과 로그인 안내 | 쿠키가 틀렸거나 만료됐다 | 웹에 다시 로그인하고 10번의 쿠키를 새로 넣는다 |
| 확인에서 `백업 폴더가 없어요` | `CHAENPICS_BACKUP_DEST`를 `/d/...` 모양으로 적었거나 디스크가 빠졌다 | `D:/...`로 적는다 |

## 확인하지 못한 것

윈도우가 없어서 아래는 코드와 공식 문서로만 봤다. 처음 할 때 다르면 이 문서를 고친다.

- 모든 명령을 실제 윈도우에서 돌려 보지 않았다. 출력 예시는 스크립트의 코드에서 옮겼다.
- Cloudflare 대시보드의 한글 화면 이름.
- `winget`의 Git(`Git.Git`)과 Node(`OpenJS.NodeJS.LTS`) 패키지 이름. rclone만 공식 문서로 확인했다.
- Git Bash가 윈도우 프로그램(node, rclone)에 넘기는 인자를 바꾸는 규칙에서 `prod:<버킷>/originals` 같은 인자가 바뀌지 않는지. [MSYS2 문서](https://www.msys2.org/docs/filesystem-paths/)의 규칙은 `/`로 시작하는 인자만 바꾼다고 읽혀서 괜찮다고 봤다.
- 윈도우의 node가 NTFS 외장 디스크에 링크를 거는지. NTFS는 하드 링크를 지원한다([Microsoft 문서](https://learn.microsoft.com/en-us/windows/win32/fileio/hard-links-and-junctions)).
- HEIC와 HEVC 영상을 여는 데 필요한 Microsoft Store 확장.
