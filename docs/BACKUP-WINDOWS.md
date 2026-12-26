# 윈도우에서 백업하기

윈도우 PC에서 R2의 사진과 D1의 사진 정보를 외장 디스크로 받고, 받은 것이 맞는지 확인하는 순서다. 처음에는 위에서 아래로 따라 하고, 두 번째부터는 [12. 다음부터 할 때](#12-다음부터-할-때)만 본다. 왜 이렇게 했는지는 맨 뒤 [이렇게 한 이유](#이렇게-한-이유)에 모았다.

> **더 간단한 길**: 윈도우 크롬에서 웹에 로그인해 왼쪽 위 **"전체 빼내기"**를 누르면 모든 원본과 사진 정보(사진마다 JSON, `chaenpics.json`)를 ZIP 하나로 받는다([web/README.md](../web/README.md#내보내기와-전체-빼내기)). 설치가 필요 없지만 매번 전부 새로 받고, 서버의 백업 기록에 남지 않아 30일 백업 알림이 계속 온다. 라이브 영상과 휴지통 사진은 담지 않는다.

> **윈도우에서 아직 실제로 해 보지 않았다.** 맥에서 staging으로 한 번 통과한 순서(`scripts/backup.sh`, `scripts/verify-backup.ts`)를 윈도우에 옮겨 쓴 것이다. 스크립트가 윈도우에서 깨질 자리는 코드로 읽어 확인했고, 바깥 도구의 동작은 링크한 공식 문서로 확인했다. staging으로 먼저 따라 해 보는 것이 안전하지만 prod를 여는 조건은 아니다. prod에서 필요한 것은 폰 사진을 사진 앱에서 지우기 **전에** `$BackupEnv = "prod"`로 첫 백업과 되살리기를 끝내는 것이다([PROD.md](PROD.md) 16번 6). 어느 환경이든 다른 말이 나오면 그 자리를 이 문서에 고쳐 적는다. 확인하지 못한 것은 [맨 뒤](#확인하지-못한-것)에 있다.

```
 R2 버킷 ──rclone copy(읽기만)──┐
                               ├─▶ 외장 디스크(NTFS)  E:/chaenpics-staging/  또는  E:/chaenpics-prod/
 D1 ──exportD1.ts(읽기만)──────┘        originals/ live/ thumbs/ d1/
                                             │
               서버의 사진 목록 ──verify-backup.ts로 견주기
```

명령은 모두 윈도우의 **터미널**(PowerShell)에서 친다. bash 스크립트는 Git Bash로 돌리지만 직접 열지 않고 PowerShell에서 부른다. 스크립트가 무엇을 하는지는 [api/README.md "백업"](../api/README.md#백업)과 [docs/BACKUP.md](BACKUP.md)에 있다.

이 문서는 두 값만 바꿔 가며 쓴다.

| 값 | 뜻 | 정하는 곳 |
| --- | --- | --- |
| `$Drive` | 외장 디스크의 문자(`E` 같은 것). `D`가 내장 디스크인 PC가 많다 | 1번, 6번 |
| `$BackupEnv` | `staging` 또는 `prod`. 폴더, 저장한 값의 이름, rclone 이름, 서버 주소, 버킷이 모두 이 값을 따라간다 | 1번, 5번, 6번 |

## 1. 외장 디스크 확인

외장 디스크를 꽂고 터미널을 연다(시작 메뉴 → **터미널**). USB로 붙은 디스크의 문자를 본다.

```powershell
Get-Disk | Where-Object BusType -eq USB | Get-Partition | Where-Object DriveLetter | Select-Object DriveLetter, Size
```

정상이면 외장 디스크 한 줄이 보인다(`DriveLetter`가 `E`, `Size`가 그 디스크의 용량 같은 것). 그 문자를 넣고, 정말 그 디스크인지 한 번 더 본다.

```powershell
$Drive = "E"   # 위에서 본 문자로 바꾼다
Get-Partition -DriveLetter $Drive | Get-Disk | Select-Object FriendlyName, BusType, Size
Get-Volume -DriveLetter $Drive | Select-Object DriveLetter, FileSystemLabel, FileSystemType, SizeRemaining
```

| 줄 | 정상 |
| --- | --- |
| `BusType` | `USB` |
| `FriendlyName`, `Size` | 그 외장 디스크의 제품 이름과 용량 |
| `FileSystemType` | `NTFS` |

> **첫 명령에 아무것도 안 보이면** 외장 SSD가 USB가 아니라 썬더볼트 등으로 붙어 `BusType`이 `NVMe`나 `SCSI`로 보이는 것일 수 있다. 그때는 `Get-Disk | Get-Partition | Where-Object DriveLetter | Select-Object DriveLetter, DiskNumber, Size`로 모든 디스크를 보고, 꽂기 전과 뒤에 새로 생긴 문자를 고른다. `C`와 `DiskNumber`가 같은 문자는 내장 디스크다.

`FileSystemType`이 `exFAT`이나 `FAT32`면 NTFS로 포맷해야 한다. D1 백업 파일을 만들 수 없어서다.

> ⚠️ **포맷은 그 디스크의 모든 파일을 지운다.** 그 디스크에 다른 파일이나 예전 사진 백업이 있으면 먼저 옮긴다. 포맷하기 직전에 위 표를 다시 보고, `BusType`이 `USB`(또는 위의 썬더볼트 경우)이고 이름과 용량이 그 외장 디스크일 때만 한다. 탐색기 → 내 PC → 그 디스크(`$Drive`의 문자)를 오른쪽 클릭 → 포맷 → 파일 시스템 `NTFS`, 빠른 포맷 → 시작.

### 백업 폴더와 이름표 만들기 (환경마다 처음 한 번)

백업 폴더는 여기서만 만든다. 폴더 안에 환경 이름을 적은 이름표 파일(`chaenpics-disk.txt`)을 두고, 6번이 매번 그 이름표가 있는지와 환경이 맞는지 확인한다. 위 세 줄을 고친 뒤 블록 전체를 한 번에 붙여 넣는다.

```powershell
$BackupEnv = "staging"   # prod 폴더를 만들 때는 "prod"
$Drive = "E"             # 위에서 확인한 외장 디스크의 문자. 쌍점 없이 글자 하나
$AllowNotUsb = $false    # 썬더볼트처럼 USB로 안 보이는 외장 디스크를 위에서 눈으로 확인했을 때만 $true
& {
  $ErrorActionPreference = "Stop"
  if ($BackupEnv -notin "staging", "prod") { throw "BackupEnv는 staging이나 prod여야 해요" }
  if ($Drive -notmatch '^[D-Z]$') { throw "Drive는 E 같은 글자 하나여야 해요(쌍점 없이)" }
  $disk = Get-Partition -DriveLetter $Drive -ErrorAction Stop | Get-Disk
  if ($disk.Number -eq (Get-Partition -DriveLetter C | Get-Disk).Number) { throw "${Drive}는 C와 같은 내장 디스크예요" }
  if ($disk.BusType -ne "USB" -and -not $AllowNotUsb) { throw "${Drive} 디스크가 USB가 아니에요($($disk.BusType)). 위 썬더볼트 안내를 보세요" }
  $dest = "${Drive}:/chaenpics-$BackupEnv"
  if (Test-Path $dest) { throw "이미 있어요: $dest" }
  New-Item -ItemType Directory $dest | Out-Null
  Set-Content "$dest/chaenpics-disk.txt" $BackupEnv
  "만들었어요: $dest ($($disk.FriendlyName))"
}
```

정상이면 `만들었어요: E:/chaenpics-staging (디스크 이름)`이 찍힌다. 빨간 글씨로 멈추면 그 문장대로 고친다. 이름표는 지우거나 고치지 않는다.

`이미 있어요`로 멈췄는데 그 폴더에 백업이 들어 있고 이름표만 없으면, 위 표로 그 외장 디스크인지 확인한 뒤 이름표만 만든다. 폴더와 백업은 건드리지 않는다. `New-Item`은 이름표가 이미 있으면 덮지 않고 멈춘다.

```powershell
New-Item -ItemType File "${Drive}:/chaenpics-$BackupEnv/chaenpics-disk.txt" -Value $BackupEnv
```

## 2. 설치

아래 세 줄을 한 줄씩 친다. "이 앱이 디바이스를 변경하도록 허용하시겠어요?" 창이 뜨면 **예**를 누르고, 설치 창은 기본값으로 넘긴다.

```powershell
winget install --id Git.Git -e
winget install --id OpenJS.NodeJS.LTS -e
winget install --id Rclone.Rclone -e
```

끝나면 **터미널 창을 닫고 새로 연다.** 새 창에서 확인한다.

```powershell
git --version      # git version 2.xx.x.windows.x
node --version     # v22.19.0 이상이면 어느 버전이든 된다(v24, v26도)
rclone version     # rclone v1.xx.x
Test-Path "$env:ProgramFiles\Git\bin\bash.exe"   # True
```

## 3. 레포 받기

```powershell
git clone https://github.com/pcwadarong/chaenpics.git "$HOME\chaenpics"
cd "$HOME\chaenpics"
git ls-files --eol scripts/backup.sh
```

정상이면 마지막 줄에 `w/lf`가 보인다. `w/crlf`면 `$HOME\chaenpics` 폴더를 지우고 다시 받는다. 이 폴더에는 코드만 있다.

## 4. 토큰 만들기

Cloudflare 대시보드에서 환경마다 따로 만든다. staging 것을 prod에 다시 쓰지 않는다.

**D1 읽기 토큰** ([api/README.md "D1 읽기 토큰"](../api/README.md#d1-읽기-토큰)의 1~5번)

| 칸 | 고를 것 |
| --- | --- |
| 어디서 | Manage account → Settings → **Account API tokens**(계정 API 토큰) → 토큰 만들기 |
| 권한 | **Account / D1 / Read** 하나만 |
| 대상 계정 | 이 계정 하나(계정 전체 범위) |
| 만료 | 1년 |

**R2 읽기 토큰**

| 칸 | 고를 것 |
| --- | --- |
| 어디서 | 대시보드 → R2 → **API 토큰 관리** → API 토큰 만들기 |
| 권한 | **Object Read only**(API 이름 `Workers R2 Storage Bucket Item Read`) |
| 적용 대상 | **특정 버킷만** → 그 환경의 버킷 하나 |

만들면 값이 한 번만 보인다. 창을 닫기 전에 5번으로 저장한다. 그 밖에 저장할 것은 계정 id(대시보드의 계정 홈), 그 환경 D1의 database id(대시보드 → D1 → 그 데이터베이스), 서버 주소(맥에서 `backup.sh`에 쓰는 것과 같은 주소), 버킷 이름, 비밀번호 관리자의 그 환경 `BACKUP_TOKEN`이다.

## 5. 값 저장 (환경마다 한 번)

먼저 함수 두 개를 붙여 넣는다. 창을 새로 열면 다시 붙여 넣는다.

```powershell
$SecretDir = "$env:USERPROFILE\chaenpics-secrets"
function Save-ChaenpicsSecret([string]$Name) {
  New-Item -ItemType Directory -Force $SecretDir | Out-Null
  Read-Host -AsSecureString "$Name 값을 붙여 넣고 엔터" | ConvertFrom-SecureString | Set-Content "$SecretDir\$Name.txt"
}
function Read-ChaenpicsSecret([string]$Name) {
  [System.Net.NetworkCredential]::new("", (Get-Content "$SecretDir\$Name.txt" -ErrorAction Stop | ConvertTo-SecureString)).Password
}
```

환경을 정하고 값마다 한 줄씩 친다. **prod 값을 저장할 때는 첫 줄을 `"prod"`로 바꿨는지, 둘째 줄이 찍은 환경을 보고 시작한다.** 그대로 두면 prod 값이 `staging-*` 파일을 덮는다. 물으면 값을 붙여 넣는다(Ctrl+V 또는 오른쪽 클릭). 화면에는 `*`만 보인다.

```powershell
$BackupEnv = "staging"   # prod 값을 저장할 때는 "prod"
if ($BackupEnv -notin "staging", "prod") { throw "BackupEnv는 staging이나 prod여야 해요" }
"저장할 환경: $BackupEnv"
Save-ChaenpicsSecret "$BackupEnv-api-url"            # https://로 시작하는 서버 주소
Save-ChaenpicsSecret "$BackupEnv-bucket"             # 버킷 이름
Save-ChaenpicsSecret "$BackupEnv-account-id"
Save-ChaenpicsSecret "$BackupEnv-d1-database-id"
Save-ChaenpicsSecret "$BackupEnv-d1-token"
Save-ChaenpicsSecret "$BackupEnv-r2-access-key-id"
Save-ChaenpicsSecret "$BackupEnv-r2-secret-access-key"
Save-ChaenpicsSecret "$BackupEnv-backup-token"
Get-ChildItem $SecretDir -Name
```

정상이면 `staging-api-url.txt`처럼 `$BackupEnv-`로 시작하는 파일 여덟 개가 보인다. 이름에 환경이 붙어서 staging과 prod 값은 서로 덮이지 않는다. 토큰을 새로 만들었을 때만 같은 이름으로 다시 저장한다.

다 넣었으면 클립보드 기록을 지운다. **Win+V → 모두 지우기**. 클립보드 기록을 켜 두었으면 복사한 토큰이 거기 남는다.

## 6. 환경 변수 채우기 (백업할 때마다)

새 창에서 5번의 함수를 붙여 넣은 뒤, 아래 블록의 위 두 줄만 고쳐서 붙여 넣는다.

```powershell
$BackupEnv = "staging"   # 또는 "prod"
$Drive = "E"             # 외장 디스크의 문자. 쌍점 없이 글자 하나

cd "$HOME\chaenpics"
$GitBash = "$env:ProgramFiles\Git\bin\bash.exe"
Get-ChildItem Env:CHAENPICS_*, Env:RCLONE_CONFIG_* | Remove-Item   # 앞 환경의 값이 남지 않게 먼저 비운다
& {
  $ErrorActionPreference = "Stop"   # 한 줄이라도 실패하면 뒤 줄을 돌리지 않는다
  if ($BackupEnv -notin "staging", "prod") { throw "BackupEnv는 staging이나 prod여야 해요" }
  if ($Drive -notmatch '^[D-Z]$') { throw "Drive는 E 같은 글자 하나여야 해요(쌍점 없이)" }
  $dest = "${Drive}:/chaenpics-$BackupEnv"
  if (-not (Test-Path "$dest/chaenpics-disk.txt")) {
    throw "$dest 에 이름표가 없어요. 외장 디스크를 꽂았는지, Drive 글자가 맞는지 보세요. 처음이면 1번에서 폴더를 만드세요"
  }
  if (@(Get-Content "$dest/chaenpics-disk.txt")[0] -ne $BackupEnv) { throw "이름표의 환경이 $BackupEnv 가 아니에요: $dest" }

  # 값을 모두 읽은 뒤에 한꺼번에 넣는다. 하나라도 못 읽으면 아무것도 넣지 않고 멈춘다
  $values = @{
    CHAENPICS_BACKUP_DEST = $dest
    CHAENPICS_API_URL = Read-ChaenpicsSecret "$BackupEnv-api-url"
    CHAENPICS_BACKUP_SOURCE = "${BackupEnv}:" + (Read-ChaenpicsSecret "$BackupEnv-bucket")
    CHAENPICS_D1_ACCOUNT_ID = Read-ChaenpicsSecret "$BackupEnv-account-id"
    CHAENPICS_D1_DATABASE_ID = Read-ChaenpicsSecret "$BackupEnv-d1-database-id"
    CHAENPICS_D1_TOKEN = Read-ChaenpicsSecret "$BackupEnv-d1-token"
    CHAENPICS_BACKUP_TOKEN = Read-ChaenpicsSecret "$BackupEnv-backup-token"
  }
  $Remote = $BackupEnv.ToUpper()
  $values["RCLONE_CONFIG_${Remote}_TYPE"] = "s3"
  $values["RCLONE_CONFIG_${Remote}_PROVIDER"] = "Cloudflare"
  $values["RCLONE_CONFIG_${Remote}_REGION"] = "auto"
  $values["RCLONE_CONFIG_${Remote}_ENDPOINT"] = "https://$($values.CHAENPICS_D1_ACCOUNT_ID).r2.cloudflarestorage.com"
  $values["RCLONE_CONFIG_${Remote}_ACCESS_KEY_ID"] = Read-ChaenpicsSecret "$BackupEnv-r2-access-key-id"
  $values["RCLONE_CONFIG_${Remote}_SECRET_ACCESS_KEY"] = Read-ChaenpicsSecret "$BackupEnv-r2-secret-access-key"
  foreach ($name in $values.Keys) { Set-Item "Env:$name" $values[$name] }
  "환경 $BackupEnv / 폴더 $dest / 서버 $env:CHAENPICS_API_URL"
}
```

정상이면 빨간 글씨 없이 마지막 줄만 찍힌다. 예: `환경 staging / 폴더 E:/chaenpics-staging / 서버 https://...`. **이 줄의 환경과 폴더가 하려던 것인지 본다.**

이 블록은 폴더를 만들지 않는다. 디스크가 빠졌거나 문자가 바뀌었거나 `$Drive`에 다른 디스크를 넣으면 이름표를 찾지 못해 멈추고, 환경 변수가 비어 있어 `backup.sh`도 돌지 않는다. 멈췄으면 1번의 첫 명령으로 외장 디스크의 문자를 다시 보고 `$Drive`를 고친다. **백업 폴더를 지우거나 새로 만들지 않는다.**

## 7. 읽기 전용 확인 (토큰을 만든 뒤 한 번)

6번 블록을 넣은 창에서 친다.

```powershell
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$d1Url = "https://api.cloudflare.com/client/v4/accounts/$env:CHAENPICS_D1_ACCOUNT_ID/d1/database/$env:CHAENPICS_D1_DATABASE_ID/raw"
try {
  Invoke-RestMethod -Method Post -Uri $d1Url -Headers @{ Authorization = "Bearer $env:CHAENPICS_D1_TOKEN" } `
    -ContentType "application/json" -Body '{"sql":"UPDATE d1_migrations SET name = name WHERE id = 1"}' | ConvertTo-Json -Depth 6
} catch { $_.ErrorDetails.Message }
```

| 보이는 것(띄어쓰기는 다를 수 있다) | 뜻 |
| --- | --- |
| `success`가 `false`, 코드 `7500`, "You do not have permission to perform this operation." | 읽기 전용이다. 다음으로 간다 |
| `success`가 `true`이고 `changes`가 1 | 쓰기 권한이 있다. 멈추고 대시보드에서 토큰을 지운 뒤 4번부터 다시 만든다 |

R2 토큰은 대시보드의 R2 → API 토큰 관리에서 권한이 **Object Read only**, 적용 대상이 그 환경의 버킷 하나인지만 본다.

## 8. dry-run

받을 것만 보여주고 파일도 서버 기록도 만들지 않는다.

```powershell
& $GitBash scripts/backup.sh --dry-run; "끝나는 값: $LASTEXITCODE"
```

정상이면 이렇게 끝난다(숫자는 예시).

```
D1을 읽을 수 있어요. 표마다 줄 수: {"folders":12,"photos":1204,"tags":18,...}
... NOTICE: <파일 이름>: Skipped copy as --dry-run is set ...
dry-run이라 복사도 기록도 하지 않았어요.
끝나는 값: 0
```

**`photos` 줄 수를 앱의 사진 수와 견준다.** 휴지통 사진과 RAW+JPEG 묶음의 두 장이 따로 세어져서 조금 클 수 있다. 몇 배로 다르거나 훨씬 작으면 다른 환경의 database id를 저장한 것이다. 5번에서 그 값을 다시 저장한다.

## 9. 백업

시작하기 전에 PC가 잠들지 않게 한다. **설정 → 시스템 → 전원(전원 및 배터리) → 화면 및 절전**에서 "전원이 연결된 경우 다음 시간 후 디바이스를 절전 모드로 전환"을 **안 함**으로 바꾼다. 백업이 끝나면 원래 값으로 돌린다. 백업하는 동안에는 앱과 웹에서 사진을 올리거나 고치지 않는다.

```powershell
& $GitBash scripts/backup.sh; "끝나는 값: $LASTEXITCODE"
```

사진을 받는 동안에는 아무것도 찍히지 않아 멈춘 것처럼 보인다. 탐색기에서 `originals` 폴더의 파일 수가 느는지 보면 된다. 정상이면 이렇게 끝난다.

```
D1을 E:\chaenpics-staging\d1\chaenpics-d1-2026-12-26T031500Z.sql에 남겼어요. 표마다 줄 수: {...}
{"...서버의 응답..."}
백업을 마치고 서버에 기록했어요.
끝나는 값: 0
```

중간에 끊겼으면 같은 명령을 다시 친다. 이미 받은 파일은 건너뛴다. 실패했을 때 나오는 말은 [13. 자주 나는 오류](#13-자주-나는-오류)와 [api/README.md "백업"](../api/README.md#백업)의 표에 있다.

## 10. 웹 쿠키로 확인

1. Chrome이나 Edge로 그 환경의 웹 주소에 로그인한다.
2. F12로 개발자 도구를 열고 **Application**(애플리케이션) → **Cookies** → 웹 주소 → `__Host-session` 줄의 **Value**를 복사한다.
3. 같은 창에서 친다. 쿠키를 물으면 붙여 넣는다.

```powershell
$env:CHAENPICS_WEB_SESSION = [System.Net.NetworkCredential]::new("", (Read-Host -AsSecureString "쿠키 값")).Password
node scripts/verify-backup.ts; "끝나는 값: $LASTEXITCODE"
```

해시를 재느라 디스크 속도만큼 걸린다. 정상이면 끝 줄이 이렇다.

```
서버 목록의 파일 1204개 중 1204개가 백업과 같아요.
빠진 것 0개, 다른 것 0개, 서버에 없는 여분 0개.

백업이 서버 목록과 맞아요.
끝나는 값: 0
```

다른 말이 나오면 [docs/BACKUP.md "결과 읽는 법"](BACKUP.md#2-결과-읽는-법)을 본다. 탐색기가 만든 `desktop.ini`, `Thumbs.db`는 `[여분] 이름이 해시 모양이 아니에요`로 나오고 문제로 세지 않는다.

**다 봤으면 창을 닫는다.** 토큰과 쿠키가 같이 사라진다. Win+V → 모두 지우기로 클립보드 기록의 쿠키도 지운다.

## 11. 사진 열어 보기 (새 창에서)

되살리기는 **새 창**에서 한다. 이 창에서는 백업 폴더 값을 되살린 폴더로 바꿔서, 여기서 `backup.sh`를 돌리지 않는다. 새 창에서 5번 함수와 6번 블록을 붙여 넣은 뒤 친다. 내장 디스크에 원본 크기만큼 빈 공간이 있어야 한다.

```powershell
$restore = "$HOME\Desktop\chaenpics-restore-$BackupEnv-$(Get-Date -Format yyyyMMdd)"
if (Test-Path $restore) { "이미 있어요: $restore. 예전 폴더에 섞지 않게 멈췄어요" } else {
  New-Item -ItemType Directory $restore | Out-Null
  foreach ($dir in "originals", "live") {
    if (Test-Path "$env:CHAENPICS_BACKUP_DEST/$dir") { Copy-Item -Recurse "$env:CHAENPICS_BACKUP_DEST/$dir" $restore }
  }
  "복사했어요: $restore"
}
```

라이브 포토가 없으면 `live` 폴더가 없어서 `originals`만 복사된다. 정상이다.

복사한 폴더도 같은 스크립트로 본다. 10번처럼 쿠키를 넣는다.

```powershell
$env:CHAENPICS_BACKUP_DEST = $restore
$env:CHAENPICS_WEB_SESSION = [System.Net.NetworkCredential]::new("", (Read-Host -AsSecureString "쿠키 값")).Password
node scripts/verify-backup.ts; "끝나는 값: $LASTEXITCODE"
explorer.exe "$restore\originals"
```

- 몇 장을 사진 앱으로 열어 끝까지 보이는지, 오른쪽 클릭 → 속성 → 자세히에서 찍은 날짜가 있는지 본다.
- 파일 이름은 원본의 SHA-256이다. 원래 파일 이름은 D1 백업의 `file_name`에 있다.
- `.heic`와 라이브 영상(`live/*.mov`)은 윈도우에 코덱이 없으면 열리지 않는다. Microsoft Store의 "HEIF 이미지 확장"과 "HEVC 비디오 확장"이 필요할 수 있다. 열리지 않아도 파일이 망가진 게 아니다. 위 확인이 해시로 내용을 봤다.

다 봤으면 **창을 닫는다.** 되살린 폴더는 경로가 `Desktop\chaenpics-restore-...`인지, 외장 디스크가 아닌지 보고 휴지통으로 옮겨도 된다.

## 12. 다음부터 할 때

서버는 마지막 백업 뒤 30일이 지나면 알림을 보낸다.

1. 외장 디스크를 꽂는다. 문자가 바뀌었으면 6번이 멈추므로, 그때 1번의 첫 명령으로 문자를 보고 `$Drive`를 바꾼다.
2. 새 터미널 창을 열고 `git -C "$HOME\chaenpics" pull`.
3. 5번의 함수 블록, 6번 블록(`$BackupEnv`, `$Drive`를 고쳐서)을 붙여 넣는다. 마지막 줄의 환경과 폴더를 본다.
4. 잠자기를 "안 함"으로 바꾼다.
5. `& $GitBash scripts/backup.sh --dry-run` → `photos` 수를 앱과 견준다.
6. `& $GitBash scripts/backup.sh` → "백업을 마치고 서버에 기록했어요."
7. 10번으로 확인 → "백업이 서버 목록과 맞아요."
8. 창을 닫고, Win+V 기록을 지우고, 잠자기를 되돌린다.

토큰은 1년마다 만료된다. 4번에서 새로 만들고 5번에서 같은 이름으로 다시 저장한다.

## 13. 자주 나는 오류

| 보이는 것 | 왜 | 할 일 |
| --- | --- | --- |
| `$'\r': command not found`, `set: pipefail\r: invalid option` | 스크립트의 줄 끝이 CRLF다 | 3번의 `git ls-files --eol`을 보고, `w/crlf`면 레포 폴더를 지우고 다시 받는다 |
| WSL 배포가 없다는 안내 | `bash`라고만 쳐서 WSL이 열렸다 | `& $GitBash ...`로 친다. `$GitBash`가 비었으면 6번 블록을 다시 넣는다 |
| `'winget'은(는) ... 인식되지 않습니다` | 윈도우가 오래돼 winget이 없다 | Microsoft Store에서 "앱 설치 관리자"를 업데이트한다 |
| `rclone이 없어요`, `node가 없어요`, `git`을 인식하지 못함 | 설치 전에 연 창이다 | 창을 닫고 새로 연다 |
| `BackupEnv는 staging이나 prod여야 해요` | `$BackupEnv`에 다른 글자를 넣었다 | `"staging"`이나 `"prod"`로 고친다 |
| `Get-Content : ... 경로를 찾을 수 없습니다` | 그 환경의 값을 5번에서 저장하지 않았다 | `Get-ChildItem $SecretDir -Name`으로 보고 빠진 것을 저장한다 |
| `ConvertTo-SecureString : Key not valid for use in specified state` | 다른 윈도우 사용자나 다른 PC에서 저장한 파일이다 | 이 PC, 이 사용자로 5번을 다시 한다. 토큰을 잃었으면 4번에서 새로 만든다 |
| 6번에서 `이름표가 없어요` | 디스크가 빠졌거나 문자가 바뀌었거나 `$Drive`가 다른 디스크다. 처음이면 1번에서 폴더를 만들지 않았다 | 멈추고 1번의 첫 명령으로 디스크 문자를 확인한다. **백업 폴더를 지우지 않는다.** 백업이 든 폴더에 이름표만 없으면 [1번](#1-외장-디스크-확인)의 한 줄로 이름표만 만든다 |
| 6번에서 `이름표의 환경이 ... 가 아니에요` | 폴더 이름과 이름표의 환경이 다르다. 손으로 폴더 이름을 바꿨을 수 있다 | 멈추고 그 폴더에 든 것이 어느 환경의 백업인지 본다. 이름표를 고쳐 맞추지 않는다 |
| `Drive는 E 같은 글자 하나여야 해요` | `$Drive`가 비었거나 `"E:"`처럼 쌍점을 넣었다 | `"E"`처럼 글자만 넣는다 |
| 1번에서 `USB가 아니에요` | 썬더볼트 등으로 붙은 외장 디스크다 | 1번의 썬더볼트 안내대로 눈으로 확인한 뒤 `$AllowNotUsb = $true`로 다시 넣는다 |
| `복사해 둘 폴더가 없어요` | 6번을 넣은 뒤 디스크가 빠졌다 | 디스크를 꽂고 6번을 다시 넣는다. 스크립트는 아무것도 하지 않고 멈췄다 |
| `환경 변수를 채워 주세요: ...` | 6번 블록을 넣지 않은 창이다 | 5번 함수와 6번 블록을 붙여 넣는다 |
| `백업 파일을 최종 이름으로 만들지 못했어요 ... exFAT` | 디스크가 NTFS가 아니다 | 1번을 본다. 사진 복사는 됐지만 서버에 기록하지 않았다 |
| `D1이 읽기를 거절했어요(HTTP 401 ...)`, `403` | 토큰이 틀렸거나 만료됐거나 D1 Read가 아니다 | 4번에서 새로 만들어 5번으로 다시 저장한다 |
| `Chaenpics의 D1이 아니거나 비어 있어요`, `사진이 한 장도 없어요` | database id가 다른 DB다 | `$BackupEnv-d1-database-id`를 다시 저장한다 |
| rclone의 `SignatureDoesNotMatch`, `AccessDenied`, `403` | R2 키가 틀렸거나 다른 버킷용이다 | 버킷 이름과 R2 토큰의 적용 대상을 본다 |
| rclone이 `prod:...`나 `staging:...`을 로컬 폴더로 읽으려는 오류 | Git Bash가 인자를 경로로 바꿨다([이유](#git-bash가-인자를-바꾸는-규칙)) | 멈추고 이 문서에 적는다. 파일은 지워지지 않는다 |
| `immutable file modified` | 디스크의 원본과 R2의 같은 이름 파일이 다르다 | **디스크의 파일을 지우지 않는다.** [api/README.md "백업"](../api/README.md#백업)의 표대로 어느 쪽이 맞는지 본다 |
| `복사는 끝났지만 서버에 기록하지 못했어요` (401) | `BACKUP_TOKEN`이 이 서버의 것이 아니다 | `$BackupEnv-backup-token`을 비밀번호 관리자의 그 환경 값으로 다시 저장한다 |
| 확인에서 401과 로그인 안내 | 쿠키가 틀렸거나 만료됐다 | 웹에 다시 로그인하고 쿠키를 새로 넣는다 |
| 확인에서 `[빠진 것]`이 쏟아짐 | 버킷이나 폴더가 다른 환경 것이다 | 6번 마지막 줄의 환경과 폴더를 보고, 5번의 버킷 값을 본다 |

---

## 이렇게 한 이유

### Git Bash를 고르고 WSL2를 고르지 않은 이유

| | Git Bash (고름) | WSL2 (안 고름) |
| --- | --- | --- |
| 설치 | 설치 파일 세 개. 다시 시작하지 않아도 된다 | 관리자 권한으로 `wsl --install`, 다시 시작, 리눅스 사용자와 비밀번호를 따로 만든다([Microsoft 문서](https://learn.microsoft.com/en-us/windows/wsl/install)) |
| 외장 디스크 | `E:/`로 바로 쓴다 | `/mnt/e`로 보인다. 켠 뒤에 꽂은 디스크는 직접 붙여야 할 수 있다(확인하지 못했다) |
| D1 파일 링크 | 윈도우 node가 NTFS에 바로 건다 | 리눅스 쪽에서 윈도우 디스크에 링크가 걸리는지 확인하지 못했다 |
| 비밀 값 보관 | PowerShell의 DPAPI를 그대로 쓴다 | 리눅스 쪽에 키체인 같은 것이 없다 |

WSL2는 스크립트가 맥과 거의 같게 돌지만, 터미널에 익숙하지 않으면 리눅스와 윈도우를 오가는 일이 더 어렵다. **PowerShell에서 `bash`라고만 치지 않는 것**은 WSL이 깔린 PC에서 그 명령이 WSL을 열어서다. 그래서 늘 `$GitBash` 전체 경로로 부른다.

### 줄 끝을 LF로 받는 이유

윈도우의 Git은 기본 설정에서 줄 끝을 CRLF로 바꿔 받고, bash는 줄 끝의 `\r`을 명령의 일부로 읽어 멈춘다. 레포의 `.gitattributes`가 `*.sh`를 LF로 받게 한다([gitattributes 문서](https://git-scm.com/docs/gitattributes)). `.gitattributes`가 들어오기 전에 받은 폴더도 `git pull`하면 `backup.sh`가 LF로 다시 쓰인다.

### NTFS여야 하는 이유

D1 파일은 다 쓴 뒤에 최종 이름으로 링크를 걸어 만든다. 같은 이름이 있으면 덮어쓰지 않으려고 이렇게 한다. NTFS는 하드 링크를 지원하고([Microsoft 문서](https://learn.microsoft.com/en-us/windows/win32/fileio/hard-links-and-junctions)), exFAT과 FAT32는 링크를 만들 수 없어 D1 백업이 실패한다. 새로 산 외장 디스크는 exFAT인 경우가 많다. `D:`를 고정으로 쓰지 않는 건 한국 PC에서 내장 디스크의 두 번째 파티션이 `D:`인 경우가 많아서다. 그대로 따라 하면 내장 디스크에 백업하고 `backup.sh`의 폴더 확인도 통과한다.

### 값을 DPAPI 파일에 두는 이유

키를 주지 않은 `ConvertFrom-SecureString`은 윈도우의 DPAPI로 암호화한다([Microsoft 문서](https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.security/convertfrom-securestring)). DPAPI는 이 PC의 이 윈도우 사용자로 로그인했을 때만 풀린다. 파일을 다른 PC로 가져가면 풀리지 않지만, 내 윈도우 계정으로 실행되는 프로그램은 풀 수 있다. 맥의 키체인과 비슷한 수준이다. 윈도우 자격 증명 관리자는 PowerShell에서 값을 꺼내려면 모듈을 따로 깔아야 해서 쓰지 않았다.

- **샜다고 의심되면** 대시보드에서 토큰을 지우고 새로 만들어 다시 저장한다.
- **윈도우를 다시 깔거나 PC를 바꿔 파일이 풀리지 않으면** 토큰만 새로 만들어 저장하면 된다. 백업 디스크의 사진과 D1 파일은 암호화돼 있지 않아 어느 PC에서나 열린다. 같은 이유로 **외장 디스크 자체는 잠기지 않은 사진 사본**이라, 잃어버리지 않게 보관한다.

rclone 설정도 `rclone config` 파일을 만들지 않고 `RCLONE_CONFIG_<이름>_*` 환경 변수로만 준다([rclone 문서](https://rclone.org/docs/#config-file), [R2 설정](https://rclone.org/s3/#cloudflare-r2)). 이름(`STAGING`, `PROD`)이 한 글자가 아닌 건 윈도우의 rclone이 한 글자 이름을 드라이브로 읽어서다([rclone 문서](https://rclone.org/docs/#valid-remote-names)).

### 폴더를 1번에서만 만들고 이름표를 두는 이유

`backup.sh`는 백업 폴더가 없으면 멈춘다. 디스크가 빠졌거나 문자가 바뀌었다는 뜻이라서다. 매번 도는 6번이 폴더를 만들면 이 확인이 소용없어지고, 문자가 바뀌어 `E:`가 다른 디스크(USB 메모리, 내장 디스크의 다른 파티션)가 되었을 때 오류 없이 거기에 백업한다. 그래서 폴더는 사람이 디스크를 확인하는 1번에서만 만든다.

이름표는 그 외장 디스크 안에만 있어서, 이름표가 있고 환경이 맞으면 그 디스크로 본다. 처음 한 번 사람이 1번에서 디스크를 확인했다는 표시다. 디스크 고유 번호(`Get-Disk`의 `UniqueId`)는 적지 않는다. 같은 디스크라도 PC나 USB 포트를 바꾸면 달라질 수 있어서, 정상 백업이 막히면 길을 찾다 백업 폴더를 지우게 될 수 있다. 버스 종류(`BusType`)로 매번 거르지 않는 건 썬더볼트 외장 SSD가 `USB`로 보이지 않아서다. 6번 블록은 앞 환경의 환경 변수를 먼저 지우고, 한 줄이라도 실패하면 뒤 줄을 돌리지 않아서 staging 값과 prod 값이 섞여 남지 않는다.

### staging과 prod가 섞이는 자리

`$BackupEnv` 하나에서 나머지를 만들어서 손으로 고칠 곳이 없다. 이름을 `$Env`로 하지 않은 건 PowerShell에서 `$env:`가 환경 변수를 가리켜 헷갈려서다. 남는 위험은 5번에서 다른 환경의 값을 그 이름으로 저장하는 것이다.

| 값 | 다른 환경 것이 들어가면 | 잡는 곳 |
| --- | --- | --- |
| D1 database id | **오류 없이** 다른 환경의 사진 정보가 백업으로 남고 서버에 기록된다. D1 토큰이 계정 전체를 읽어서다 | 8번의 `photos` 수 |
| 버킷 | 다른 환경의 사진을 받는다 | 10번에서 `[빠진 것]`이 쏟아진다 |
| BACKUP_TOKEN | 서버가 401로 거절하고 1로 끝난다 | 9번 끝의 오류 |
| 서버 주소 | 다른 서버에 기록하거나 견준다 | 6번 마지막 줄, 10번의 `[빠진 것]` |

### R2 쓰기를 시험하지 않는 이유

쓰기가 되는 토큰이었다면 시험 파일이 그 버킷에 들어가고, 버킷 잠금 때문에 30일 동안 지울 수 없다. 그래서 대시보드의 권한만 본다. D1은 내용을 바꾸지 않는 같은 값 `UPDATE`로 시험할 수 있다(api/README.md와 같은 문장).

### Git Bash가 인자를 바꾸는 규칙

Git Bash(MSYS2)는 윈도우 프로그램(node, rclone)을 부를 때 "Unix 경로처럼 보이는 인자"를 윈도우 경로로 바꾼다([MSYS2 문서](https://www.msys2.org/docs/filesystem-paths/)). 문서는 무엇이 경로처럼 보이는지 정의하지 않고, `c:/foo` 같은 인자가 경로 목록으로 잘못 읽힐 수 있다고 경고한다. 그래서 `staging:<버킷>/originals`, `E:/chaenpics-staging/originals`가 바뀌지 않는다는 건 추정이다.

- 원본 쪽이 바뀌면 rclone이 없는 로컬 폴더를 읽으려다 오류로 끝난다.
- 대상 쪽이 바뀌면 다른 곳에 쓸 수 있다. 10번 확인은 PowerShell에서 `CHAENPICS_BACKUP_DEST`를 직접 읽으므로 `[빠진 것]`으로 잡는다. **그래서 10번을 매번 한다.**

> **이 변환을 끄지 않는다.** `MSYS2_ARG_CONV_EXCL=*`나 `MSYS_NO_PATHCONV=1` 같은 우회를 쓰면 안 된다. `backup.sh`는 `exportD1.ts`의 위치를 `/c/Users/.../exportD1.ts` 꼴로 만들고, Git Bash가 이것을 `C:/Users/...`로 바꿔 줘야 윈도우 node가 파일을 찾는다.

경로를 `E:/...`로 적는 것도 같은 이유다. Git Bash 모양(`/e/...`)으로 적으면 bash 안에서는 되지만 PowerShell에서 바로 돌리는 10번 확인이 폴더를 찾지 못한다.

## 확인하지 못한 것

윈도우가 없어서 아래는 코드와 공식 문서로만 봤다. 처음 윈도우에서 해 볼 때 다르면 이 문서를 고친다. 2026-12-26에 소유자가 prod를 만들었지만 윈도우 백업은 아직 해 보지 않았다.

- 모든 명령을 실제 윈도우에서 돌려 보지 않았다. 출력 예시는 스크립트의 코드에서 옮겼다.
- Git Bash가 `staging:<버킷>/originals`, `E:/...` 인자를 바꾸지 않는지(위 규칙).
- Git의 `bin\bash.exe`가 종료 코드를 그대로 돌려주고 현재 폴더를 바꾸지 않는지. winget으로 깐 rclone을 Git Bash가 찾는지.
- 윈도우 사용자 이름이 한글일 때 `/c/Users/<한글>/...`가 node에 제대로 넘어가는지. 한국어 콘솔에서 bash의 한글 안내문이 깨지지 않는지.
- 윈도우 node가 NTFS 외장 디스크에 링크를 거는지.
- 썬더볼트로 붙은 외장 SSD, UASP를 쓰는 USB 디스크의 `BusType`이 무엇으로 보이는지.
- `Get-Disk`, `Get-Partition`이 관리자 권한 없이 도는지.
- 여러 줄 블록을 붙여 넣을 때 PowerShell이 한 번에 돌리는지. 1번과 6번 블록은 `& { }`로 묶어 줄마다 돌아도 실패하면 멈추게 했다.
- Cloudflare 대시보드와 윈도우 설정의 한글 화면 이름, 7번 실패 응답의 정확한 모양.
- `winget`의 Git(`Git.Git`)과 Node(`OpenJS.NodeJS.LTS`) 패키지 이름. rclone만 [공식 문서](https://rclone.org/install/)로 확인했다.
- HEIC와 HEVC 영상을 여는 데 필요한 Microsoft Store 확장.
