# Apple Developer 설정

Sign in with Apple(#18), 서버 푸시(#20), 맥 웹 뷰어 로그인(#21)에 쓸 값을 Apple Developer 사이트에서 만드는 순서다. 소유자가 [developer.apple.com/account](https://developer.apple.com/account)에 로그인해 위에서부터 차례로 한다.
Cloudflare 쪽(staging Worker, D1, R2)은 [STAGING.md](STAGING.md)에 있다. 이 문서는 Apple 쪽과, 그 값을 쓰는 로그인과 푸시의 정해진 방식을 다룬다.

## 정한 것 (2026-12-26)

| 무엇 | 정한 것 | 정한 사람 |
| --- | --- | --- |
| 누가 들어오나 | Apple 계정의 `sub` 하나만. 메일 주소로 거르지 않는다 | 소유자 |
| 내 `sub`를 처음 아는 법 | `OWNER_APPLE_SUB`가 비어 있을 때만, `sub` 밖의 검증을 모두 통과하고 거절된 로그인의 `sub` 한 줄을 Worker 로그에 남긴다. 소유자가 `wrangler tail`로 보고 secret으로 넣는다(8번). 응답과 DB에는 남기지 않는다 | 소유자 |
| 앱 설치 | Xcode로 소유자 폰에 바로 설치. `aps-environment`는 `development`, 푸시는 sandbox APNs | 소유자 |
| 기기 등록 | `devices` 테이블을 더한다(추가만). 기기 토큰과 함께 어느 APNs(sandbox, production)인지 보낸다 | 소유자 |
| 로그인 화면 | 시안 [Login.dc.html](mockups/Login.dc.html)(앱), [WebLogin.dc.html](mockups/WebLogin.dc.html)(웹) | 소유자 |
| 세션 | 서버가 HMAC으로 서명한 토큰을 준다. DB를 바꾸지 않는다. 모든 기기를 한꺼번에 끊으려면 `SESSION_SECRET`을 바꾼다 | 데스크 |
| 세션 토큰을 두는 곳 | 앱은 Keychain. 웹은 `HttpOnly`, `Secure`, `SameSite=Strict` 쿠키이고, JS가 읽는 저장소(localStorage 등)에는 두지 않는다 | 데스크 |
| 세션 기간 | 쓸 때마다 만료를 늘린다(sliding). 앱은 마지막으로 쓴 뒤 1년, 웹은 30일. 그 안에 한 번이라도 쓰면 계속 유지된다 | 소유자 |
| 로그아웃과 탈퇴 | 로그아웃은 기기에서 토큰을 지운다. 웹은 쿠키를 JS가 지울 수 없어 서버(`POST /auth/logout`)가 이 브라우저의 쿠키만 비운다. 탈퇴는 만들지 않는다. 그래서 Sign in with Apple 키도 지금 만들지 않는다 | 데스크 |
| 백업 스크립트 | `BACKUP_TOKEN`을 따로 둔다. `POST /backups`만 통과하고, 환경마다 다른 값을 쓴다 | 데스크 |
| Team ID | `ios/project.yml`에 커밋한다. 서명된 앱 안에 보이는 공개 값이다 | 데스크 |
| 웹과 API | Pages Functions가 `/api`를 Worker로 넘긴다. 같은 출처라 Worker에 CORS를 더하지 않고, 세션 쿠키를 쓸 수 있다 | 데스크 |
| 웹 로그인 값 | Services ID `com.pcwadarong.chaenpics.web`, 돌아올 주소 `https://chaenpics-web-staging.pages.dev/login`. Apple JS를 창(popup)으로 써서 `/login`이 실제로 요청을 받지 않아도 되고, 정적 Pages와 맞는다 | 데스크 |
| Apple 버튼 | 시안은 모양만 보인다. 앱은 SwiftUI의 `SignInWithAppleButton`(검정), 웹은 Apple JS의 공식 버튼(검정)을 그대로 쓰고 모서리만 0으로 줄인다 | 데스크 |

> **세션은 하나씩 끊을 수 없다.** 서명 토큰은 서버에 남지 않아서, 폰을 잃어버리면 `SESSION_SECRET`을 바꿔 모든 기기의 로그인을 푼다. 혼자 쓰는 앱이라 기기가 둘(폰, 맥)뿐이어서 이렇게 정했다. 하나씩 끊어야 하면 그때 세션 테이블을 더한다.

> **sliding이라 쓰는 동안은 만료되지 않는다.** 앱을 1년(웹은 30일) 동안 한 번도 열지 않았을 때만 다시 로그인한다. 처음 로그인한 때부터 세는 최대 기간은 두지 않는다. 폰을 잃어버렸을 때는 기간을 기다리지 않고 `SESSION_SECRET`을 바꾼다.
> 같은 이유로 몰래 빼 간 토큰도 그 사람이 쓰는 동안은 계속 살아 있다. 모르는 로그인이 의심되면 `SESSION_SECRET`을 바꾼다. 내 기기들도 다시 로그인하게 된다.

## 먼저 알아 둘 것

> **비밀 값은 소유자의 맥과 비밀번호 관리자에만 둔다.** `.p8` 키 파일의 내용, 세션 서명 키는 레포, `.env`, 이슈, PR, 채팅, 에이전트에게 주는 글 어디에도 붙이지 않는다. Worker에는 소유자가 직접 `wrangler secret put`으로 넣는다(아래 7번). 에이전트가 붙여 달라고 해도 붙이지 않는다.

> **`.p8` 키는 한 번만 내려받을 수 있다.** 받자마자 비밀번호 관리자에 파일째 넣는다. 잃어버리면 그 키를 지우고(revoke) 새로 만들어 Worker secret을 바꾼다. 무를 수는 없지만 다시 만들 수 있다.

> **웹 로그인의 돌아올 주소는 웹을 올린 뒤에 만든다.** Apple은 `https` 주소만 받고 `localhost`는 받지 않는다. 맥 웹 뷰어를 [STAGING.md](STAGING.md) 9번으로 Pages에 올리면 주소가 생긴다. 4번은 그 뒤에 한다.

> **번들 id는 이미 레포에 있다.** 앱 `com.pcwadarong.chaenpics`, 위젯 `com.pcwadarong.chaenpics.widget`, App Group `group.com.pcwadarong.chaenpics`(`ios/project.yml`). 2번에서 이 이름으로 등록이 안 되면(다른 계정이 쓰고 있으면) 멈추고 이름을 정한다. 바꾸면 `project.yml`과 `ios/Shared/WidgetFeed.swift`를 같이 고쳐야 한다.

| 표시 | 뜻 |
| --- | --- |
| 공개 | 서명된 앱이나 웹 페이지에 그대로 보이는 값. 레포에 넣어도 된다 |
| 비밀 | 가진 사람이 내 이름으로 푸시를 보내거나 로그인을 만들 수 있는 값. 레포에 넣지 않는다 |
| 개인 | 자격 증명은 아니지만 나를 가리키는 값. 레포에 넣지 않고 secret으로 둔다 |

## 값이 어디로 가나

값이 정해진 공개 값(Team ID, APNs Key ID, Services ID, staging 웹 주소)은 실제 값을 적었고, 나머지는 자리 표시자다. Worker 쪽 이름은 제안이고, 구현 PR이 정한 이름이 이긴다.

| 값 | 만드는 곳 | 구분 | 넣는 곳 |
| --- | --- | --- | --- |
| Team ID `R829AGX289` (10자) | 1번 | 공개 | `ios/project.yml`의 `DEVELOPMENT_TEAM`(넣었다), `api/wrangler.jsonc`의 `env.staging.vars`(`APPLE_TEAM_ID`, 넣었다) |
| 앱 번들 id `com.pcwadarong.chaenpics` | 2번 | 공개 | 이미 `project.yml`. Worker vars(`APPLE_BUNDLE_ID`, 로그인 토큰의 `aud`. 푸시의 topic) |
| 위젯 번들 id, App Group | 2번 | 공개 | 이미 `project.yml` |
| Services ID `com.pcwadarong.chaenpics.web` | 4번 | 공개 | `web/src/auth/appleId.ts`의 `APPLE_SERVICES_ID`(넣었다), `api/wrangler.jsonc`의 `env.staging.vars`(`APPLE_SERVICES_ID`, 웹 로그인 토큰의 `aud`, 넣었다). 비어 있으면 웹 로그인을 모두 거절한다 |
| 웹 돌아올 주소 `https://chaenpics-web-staging.pages.dev/login` | 4번 | 공개 | Apple의 Services ID 설정. 웹은 지금 페이지의 출처에 `/login`(`web/src/auth/appleId.ts`의 `RETURN_PATH`)을 붙여 쓴다. 그 출처(`https://chaenpics-web-staging.pages.dev`)는 `api/wrangler.jsonc`의 `env.staging.vars`(`WEB_ORIGIN`, 넣었다)에도 있다. 비어 있으면 웹의 쓰기 요청과 웹 로그인을 모두 거절한다 |
| 내 Apple 계정의 `sub` | 첫 로그인 때 `wrangler tail`로 본다(8번) | 개인 | Worker secret(`OWNER_APPLE_SUB`) |
| APNs Key ID `2W2HAJ3XJR` (10자) | 6번 | 공개 | `api/wrangler.jsonc`의 `env.staging.vars`(`APNS_KEY_ID`, 넣었다) |
| APNs 키 `AuthKey_2W2HAJ3XJR.p8` | 6번 | 비밀 | Worker secret(`APNS_PRIVATE_KEY`). 비밀번호 관리자 |
| 세션 서명 키 | 소유자 맥에서 만든다(7번) | 비밀 | Worker secret(`SESSION_SECRET`) |
| 백업 스크립트 토큰 | 소유자 맥에서 만든다(7번) | 비밀 | Worker secret(`BACKUP_TOKEN`), 맥의 비밀번호 관리자. `scripts/backup.sh`는 환경 변수 `CHAENPICS_BACKUP_TOKEN`으로 받는다 |
| D1 읽기 토큰, 계정 id, DB id | Cloudflare 대시보드(`api/README.md` "D1 읽기 토큰") | 비밀 | 맥의 키체인. D1 Read 권한만. `scripts/backup.sh`는 `CHAENPICS_D1_TOKEN`, `CHAENPICS_D1_ACCOUNT_ID`, `CHAENPICS_D1_DATABASE_ID`로 받는다 |
| Sign in with Apple 키 `.p8`, Key ID | 만들지 않는다(5번) | 비밀 / 공개 | 쓰게 되면 Worker secret |

`sub`는 Apple이 이 팀의 앱에서 내 계정에 주는 고정된 id다. 메일 주소는 "나의 이메일 가리기"를 고르면 바뀔 수 있어서, 한 사람만 통과시키는 기준은 `sub`로 둔다.

## 1. Team ID 확인

[Membership details](https://developer.apple.com/account#MembershipDetailsCard)에 보이는 10자리 영문과 숫자다. 비밀번호 관리자에 같이 적는다. 앱 서명과 APNs 토큰 양쪽에 쓴다.

이 레포의 Team ID는 `R829AGX289`다.

## 2. App ID와 기능 켜기

Certificates, Identifiers & Profiles → Identifiers → `+` → App IDs → App.

| 항목 | 값 |
| --- | --- |
| Description | `Chaenpics` |
| Bundle ID | Explicit, `com.pcwadarong.chaenpics` |
| Capabilities | **Sign in with Apple**(Enable as a primary App ID), **Push Notifications**, **App Groups** |

Push Notifications 옆의 인증서 설정은 하지 않는다. 6번의 키 방식이 인증서를 대신하고, 인증서는 1년마다 바꿔야 한다.

위젯도 같은 방법으로 하나 더 만든다. Bundle ID `com.pcwadarong.chaenpics.widget`, Capabilities는 **App Groups**만 켠다.

App Group은 Identifiers → `+` → App Groups → `group.com.pcwadarong.chaenpics`로 만들고, 위 두 App ID의 App Groups 설정에서 이 그룹을 고른다. 시뮬레이터는 팀 없이도 그룹 폴더를 주지만 실제 폰은 이 등록이 없으면 위젯이 사진을 못 읽는다(`project.yml`의 주석).

되돌리려면 App ID를 지우면 된다. 아직 앱을 올린 적이 없어 잃는 것이 없다.

## 3. 내 폰에 설치할 준비

Xcode → Settings → Accounts에 이 Apple 계정을 넣는다. 앱의 서명은 Xcode의 자동 서명이 2번의 App ID로 프로필을 만든다. 폰을 맥에 연결하고 처음 빌드할 때 폰이 계정에 등록된다.

> **Xcode로 바로 설치한 앱은 1년 뒤 열리지 않는다.** 유료 계정의 개발용 프로필은 1년마다 만료된다. 만료되면 폰을 맥에 연결해 Xcode로 한 번 더 설치한다. 앱의 데이터와 Keychain의 로그인은 그대로 남는다.

entitlements(`com.apple.developer.applesignin`, `aps-environment: development`)는 `ios/project.yml`에 있다. 사이트에서 기능을 켜기만 하고 entitlements가 없으면 앱은 에러 없이 로그인 버튼이나 푸시 등록에서 실패한다.

폰에 설치하기 전에 아래 값이 채워져 있어야 한다. Team ID는 이미 들어 있다.

| 값 | 자리 | 비어 있으면 |
| --- | --- | --- |
| Team ID | 맨 위 `settings.base`의 `DEVELOPMENT_TEAM`. 앱과 위젯이 같이 쓴다 | `R829AGX289`가 들어 있다. 비우면 시뮬레이터와 테스트는 돌고 폰에는 설치할 수 없다 |
| staging 주소 | 커밋하지 않는 `ios/Config/Staging.local.xcconfig`. 레포의 `Staging.xcconfig`는 `SUBDOMAIN` 자리 표시자만 둔다 | 앱은 뜨지만 로그인에서 "서버에 닿지 못했어요"가 나온다 |
| prod 주소 | 커밋하지 않는 `ios/Config/Prod.local.xcconfig`. 레포의 `Prod.xcconfig`는 `SUBDOMAIN` 자리 표시자만 둔다 | 빌드가 멈춘다. `https`가 아니거나 주소에 `staging`이 들어 있어도 멈춘다(`ios/scripts/check-local-only.sh`) |

staging 주소는 이렇게 채운다. `.gitignore`가 이 파일을 빼서 `git status`에 보이지 않아야 한다. 보이면 멈추고 `.gitignore`를 본다.

```bash
cd ios
# xcconfig는 // 뒤를 주석으로 읽어서 /$()/로 끊어 적는다. 앱에는 https://로 들어간다
printf 'CHAENPICS_API_BASE_URL = https:/$()/chaenpics-api-staging.%s.workers.dev\n' '<내 workers.dev 서브도메인>' > Config/Staging.local.xcconfig
git status --short Config/   # 아무것도 나오지 않아야 한다
```

채운 뒤 `xcodegen generate`를 하고 Xcode에서 `ChaenpicsStaging` 스킴으로 폰에 설치한다.

### prod 앱으로 바꾸기

prod 앱과 staging 앱은 번들 id가 같은 한 앱이다(소유자 결정 2026-12-26). 폰에는 하나만 깔리고, prod 앱을 설치하면 staging 앱을 덮는다. prod를 연 뒤 staging은 시뮬레이터와 웹으로 시험한다.

덮기 전에 staging 앱에서 두 가지를 끝낸다.

| 할 것 | 어떻게 | 안 하면 |
| --- | --- | --- |
| 업로드 큐 비우기 | 가져오기 화면이 "남은 사진이 없어요"가 될 때까지 둔다. 실패한 사진은 다시 시도하거나 치운다 | 남은 사진은 prod로 가지 않고 폰에 staging 큐로 남는다. 꺼낸 원본 사본이 폰 공간을 차지한 채 staging 앱을 다시 깔기 전까지 올라가지 않는다 |
| 로그아웃 | 설정 탭에서 로그아웃한다. 서버의 기기 줄이 지워진다 | staging의 새벽 실행이 prod 앱에 "백업할 때예요" 같은 알림을 보낸다. 앱 아이콘과 푸시 topic이 같아 prod 알림과 구별되지 않는다 |

> **큐를 비우지 않고 덮어도 사진을 잃지는 않는다.** 업로드 큐는 서버마다 따로 있어서(`UploadQueue.standardDirectory(for:)`), prod 앱은 staging 큐를 열지도 지우지도 않는다. 사진 앱에서 지우기도 prod 서버 목록으로 다시 확인해서, staging에만 올린 사진은 지우지 않는다.

prod 주소는 Worker를 배포하면 생긴다(`chaenpics-api-prod.<내 workers.dev 서브도메인>.workers.dev`). staging처럼 채운다.

```bash
cd ios
printf 'CHAENPICS_API_BASE_URL = https:/$()/chaenpics-api-prod.%s.workers.dev\n' '<내 workers.dev 서브도메인>' > Config/Prod.local.xcconfig
git status --short Config/   # 아무것도 나오지 않아야 한다
xcodegen generate
```

Xcode에서 `ChaenpicsProd` 스킴을 고르고 폰을 대상으로 설치한다. 처음 열면 로그인 화면이 나온다. Keychain의 로그인은 서버마다 따로라 staging 로그인이 prod로 넘어가지 않는다.

푸시는 staging과 같은 sandbox다(`aps-environment: development`, `CHAENPICS_APNS_ENVIRONMENT: sandbox`). prod 앱도 Xcode로 바로 설치하기 때문이다. TestFlight로 바꾸는 날 두 값을 같이 `production`으로 바꾼다(6번 함정).

> **prod 앱도 1년 뒤 열리지 않는다.** 위의 개발용 프로필 만료가 그대로 적용된다. 사진은 서버에 그대로 있고, 맥에 폰을 연결해 `ChaenpicsProd`로 다시 설치하면 된다. 만료 전 알림은 없어서 설치한 날을 달력에 적어 둔다.

## 4. 웹 로그인용 Services ID (웹을 staging에 올린 뒤)

웹 페이지의 Sign in with Apple은 앱의 번들 id가 아니라 Services ID로 로그인한다. 맥 웹 뷰어를 Cloudflare Pages에 올려([STAGING.md](STAGING.md) 9번) `https` 주소가 생긴 뒤에 한다. staging 웹 주소는 그때 나온 바뀌지 않는 `chaenpics-web-staging.pages.dev`이고, 배포마다 바뀌는 `<해시>.` 주소가 아니다.

Identifiers → `+` → Services IDs.

| 항목 | 값 |
| --- | --- |
| Description | `Chaenpics Web` |
| Identifier | `com.pcwadarong.chaenpics.web`. 번들 id와 겹치지 않아야 웹 토큰과 앱 토큰을 `aud`로 가를 수 있다. 이 이름으로 만들 수 없으면 멈추고, 웹(`appleId.ts`)과 `wrangler.jsonc`를 같이 바꾼다 |

만든 뒤 Sign in with Apple → Configure.

| 항목 | 값 |
| --- | --- |
| Primary App ID | 2번의 `com.pcwadarong.chaenpics`. 같은 그룹이어야 앱과 웹이 같은 `sub`를 받는다 |
| Domains and Subdomains | `chaenpics-web-staging.pages.dev`. `https://` 없이 호스트만 |
| Return URLs | `https://chaenpics-web-staging.pages.dev/login`. 경로까지, 끝에 `/` 없이 적는다 |

> **Primary App ID를 다르게 고르면 조용히 깨진다.** 앱과 웹이 서로 다른 `sub`를 받아, 앱에서는 통과하는데 웹에서는 "다른 사람"으로 거절된다. 에러 메시지만 봐서는 원인이 드러나지 않는다.

> **배포마다 바뀌는 `<해시>.chaenpics-web-staging.pages.dev`에서는 로그인되지 않는다.** 웹은 지금 페이지의 출처로 돌아올 주소를 만들어서, 그 주소가 Return URLs에 없으면 Apple이 창에서 거절한다. 늘 바뀌지 않는 주소로 연다.

도메인 확인 파일을 요구하면 화면의 안내대로 웹의 `/.well-known/` 아래에 둔다. 이 파일은 공개 값이라 레포에 넣어도 된다.
prod 웹 주소는 prod를 열 때 같은 Services ID에 도메인과 주소를 하나씩 더한다.

## 5. Sign in with Apple 키 (지금은 만들지 않는다)

앱과 웹이 받은 로그인 토큰(identity token)은 Apple의 공개 키(`https://appleid.apple.com/auth/keys`)로 검증한다. 이 검증에는 비밀 키가 필요 없다.

비밀 키는 Apple 서버에 직접 물어볼 때만 필요하다. 로그인 코드를 refresh token으로 바꾸거나, Apple 쪽 연결을 끊을 때(token revoke)다. 세션은 서버가 따로 주고 탈퇴는 만들지 않기로 해서(위 "정한 것") 둘 다 쓰지 않는다. 쓰게 되면 그때 아래처럼 만든다.

Keys → `+` → Key Name `Chaenpics Sign in with Apple` → **Sign in with Apple**만 체크 → Configure에서 Primary App ID `com.pcwadarong.chaenpics` → Register → Download.

APNs 키와 한 키로 합치지 않는다. 하나가 새면 다른 기능까지 같이 바꿔야 해서다.

## 6. APNs 키

서버가 푸시를 보낼 때 쓰는 키다. 서버 알림(백업, 블로그 대기)을 보내는 `api/src/apns.ts`가 쓴다. 넣은 뒤에는 아래 "APNs에 닿는지 보기"를 한다.

Keys → `+`.

| 항목 | 값 |
| --- | --- |
| Key Name | `Chaenpics APNs` |
| Services | **Apple Push Notifications service (APNs)**만 체크 |
| Environment | Sandbox & Production (화면에 이 항목이 있으면) |
| Key Restriction | Team Scoped (All Topics) (화면에 이 항목이 있으면) |

Register → Download로 `AuthKey_2W2HAJ3XJR.p8`을 받는다. 화면에 보이는 Key ID(`2W2HAJ3XJR`)는 공개 값이라 이미 `api/wrangler.jsonc`에 적어 뒀다.

| 받은 것 | 둘 곳 |
| --- | --- |
| `.p8` 파일 | 비밀번호 관리자에 파일째. 맥의 다운로드 폴더에서는 7번 뒤에 지운다 |
| Key ID | 비밀번호 관리자. 레포의 `env.staging.vars`에도 있다 |

> **개발 빌드와 배포 빌드는 푸시 서버가 다르다.** 이 앱은 Xcode로 소유자 폰에 바로 설치하므로 sandbox로 보낸다. Xcode로 폰에 바로 설치한 앱은 `aps-environment`가 `development`라 기기 토큰이 sandbox(`api.sandbox.push.apple.com`)에서만 통한다. TestFlight 앱은 production(`api.push.apple.com`)이다. 다른 쪽으로 보내면 `BadDeviceToken`으로 거절된다. 키 하나가 둘 다 되도록 Environment를 위처럼 고른다.

## 7. 비밀 값을 Worker에 넣기

`api/`에서, STAGING.md 0번처럼 `npx wrangler login`을 한 창에서 한다. 값은 화면에 띄우지 않고 파일이나 명령의 출력을 그대로 넘긴다.

```bash
cd api
export WRANGLER_SEND_METRICS=false
npx wrangler login

# APNs 키. 파일 내용이 화면과 셸 기록에 남지 않는다
npx wrangler secret put APNS_PRIVATE_KEY --config wrangler.staging.local.jsonc --env staging < ~/Downloads/AuthKey_2W2HAJ3XJR.p8

# 세션 서명 키. 만들자마자 넘기고 어디에도 적지 않는다. 바꾸면 모든 로그인이 풀린다
openssl rand -base64 32 | npx wrangler secret put SESSION_SECRET --config wrangler.staging.local.jsonc --env staging

# 백업 스크립트 토큰. 셸 변수에만 잠깐 두고, Worker에 넣은 뒤 클립보드로 비밀번호 관리자에 옮긴다(화면에 안 보인다)
BACKUP_TOKEN=$(openssl rand -base64 32)
printf '%s' "$BACKUP_TOKEN" | npx wrangler secret put BACKUP_TOKEN --config wrangler.staging.local.jsonc --env staging
printf '%s' "$BACKUP_TOKEN" | pbcopy     # 비밀번호 관리자의 "chaenpics staging BACKUP_TOKEN" 항목에 붙인다
pbcopy < /dev/null; unset BACKUP_TOKEN  # 붙인 뒤 클립보드와 변수를 비운다

npx wrangler secret list --config wrangler.staging.local.jsonc --env staging   # 이름만 보인다
npx wrangler logout
```

- `SESSION_SECRET`과 `BACKUP_TOKEN`은 `api/wrangler.jsonc`의 `secrets.required`에 있어서, 넣기 전에는 staging 배포가 "required secrets have not been set"으로 멈춘다. 둘 다 32자보다 짧으면 서버가 쓰지 않는다
- `OWNER_APPLE_SUB`는 8번에서 넣는다. 첫 로그인 전에는 내 `sub`를 알 수 없다
- staging과 prod는 APNs 키를 같이 써도 되지만 `SESSION_SECRET`과 `BACKUP_TOKEN`은 환경마다 따로 만든다. 같으면 staging의 로그인이나 백업 기록이 prod에서도 통한다
- `BACKUP_TOKEN`을 바꾸려면 위 세 줄을 다시 돌리고 비밀번호 관리자의 값을 새 값으로 바꾼다. 넣는 순간 예전 값은 거절된다. 맥이나 비밀번호 관리자가 샜다고 의심될 때 바꾼다
- 끝나면 `.p8`을 다운로드 폴더에서 지운다(`rm -P`). 사본은 비밀번호 관리자 하나만 둔다

## 8. 내 `sub` 넣기 (서버 로그인을 배포한 뒤)

`OWNER_APPLE_SUB`가 없으면 서버는 모든 로그인을 거절하고, `sub` 밖의 모든 검증을 통과한 토큰에서만 그 `sub`를 Worker 로그에 한 줄 남긴다.

| 남기는 것 | 남기지 않는 것 |
| --- | --- |
| `sub` 한 줄 | identity token 원문, email, 이름, 응답 본문, DB |

- 앱과 웹은 로그인을 요청할 때 scope(이름, 이메일)를 비워 둔다. 그러면 identity token에 email이 아예 들어 있지 않다
- 서명, `iss`, `aud`, `exp`, `nonce`를 모두 통과한 토큰에서만 `sub`를 남긴다. 아무 `sub`나 넣어 지어낸 토큰은 서명에서 걸려 로그에 섞이지 않는다
- `OWNER_APPLE_SUB`를 넣은 뒤에는 다른 계정이 거절돼도 `sub`를 남기지 않는다. 모르는 사람의 id가 로그에 쌓이지 않게 하려는 것이다
- staging과 prod Worker는 로그를 대시보드(Workers Logs)에 7일 남긴다(`api/wrangler.jsonc`의 `observability`). 이 `sub` 줄도 7일 동안 남았다가 지워진다. 그래도 tail을 먼저 켜고 그 상태에서 로그인을 누른다. 누른 때의 줄만 바로 보여서 다른 로그인과 섞였는지 가리기 쉽다

```bash
cd api
npx wrangler login
npx wrangler tail --config wrangler.staging.local.jsonc --env staging   # 이 창을 띄워 둔 채로 앱에서 로그인을 누른다
```

로그에 나온 `sub`가 지금 로그인한 내 계정의 것인지, 그 시각에 다른 로그인이 없었는지 본다. 맞으면 tail을 끄고 넣는다.

```bash
read -rs OWNER_APPLE_SUB && printf '%s' "$OWNER_APPLE_SUB" | npx wrangler secret put OWNER_APPLE_SUB --config wrangler.staging.local.jsonc --env staging
unset OWNER_APPLE_SUB
npx wrangler logout
```

로그인이 거절될 때마다 Worker 로그에 `로그인 거절: <이유>` 한 줄이 남는다. 앱의 "이 Apple 계정은 들어올 수 없어요"는 이 모든 이유에 똑같이 뜨므로, 이유는 tail이나 대시보드의 Workers Logs로만 가를 수 있다. 이 줄에는 이유의 코드값만 있고 토큰 원문, `sub`, email은 없다.

| 로그의 이유 | 뜻 | 볼 곳 |
| --- | --- | --- |
| `subject` | 다른 검사를 모두 넘었다. `OWNER_APPLE_SUB`가 비어 있으면 바로 위에 `sub` 줄이 같이 나오고, 넣은 뒤라면 다른 계정이다 | 비어 있으면 위 순서대로 `sub`를 넣는다 |
| `audience` | 토큰의 `aud`가 Worker vars의 `APPLE_BUNDLE_ID`, `APPLE_SERVICES_ID` 어느 것과도 같지 않다 | 배포한 설정에 `APPLE_BUNDLE_ID`가 있는지. 옛 `wrangler.staging.local.jsonc`로 배포했으면 빠져 있다([STAGING.md](STAGING.md) 6번에서 다시 만들고 다시 배포) |
| `signature` | Apple 키로 서명을 확인하지 못했다 | Apple이 키를 바꾼 직후면 1분 뒤 다시 누른다 |
| `nonce` | 앱이 Apple에 넘긴 값과 서버에 보낸 값이 맞지 않는다 | 앱 코드(`LoginNonce`) |
| `expired`, `issuer`, `malformed` | 토큰이 지났거나 Apple 것이 아니거나 모양이 틀렸다 | 폰 시각, 앱 코드 |

Apple 키 목록을 받지 못하면 이 줄 없이 502로 끝나고, 앱은 "서버에 닿지 못했어요"를 띄운다.

> **로그에 `sub`가 여러 개면 넣지 않는다.** tail을 띄운 동안 다른 사람이 로그인을 시도했다는 뜻이다. 어느 것이 내 것인지 모르면 tail을 다시 띄우고 한 번 더 누른다.

## 다 했는지 보기

| 확인 | 어디서 | 지금 할 수 있나 |
| --- | --- | --- |
| Team ID를 적었다 | 1번 | 됐다. `R829AGX289`가 `project.yml`에 있다 |
| 앱 App ID에 Sign in with Apple, Push Notifications, App Groups가 켜져 있다 | 2번, Identifiers | 된다 |
| 위젯 App ID와 App Group이 있고 둘이 이어져 있다 | 2번 | 된다 |
| 폰에 Xcode로 설치된다 | 3번. `ChaenpicsStaging` 스킴 | 된다(Team ID가 들어 있다) |
| APNs 키(.p8)가 비밀번호 관리자에 있고 Key ID가 `wrangler.jsonc`에 있다 | 6번 | 된다 |
| Worker에 `APNS_PRIVATE_KEY`, `SESSION_SECRET`, `BACKUP_TOKEN`이 들어갔다 | 7번, `secret list` | staging 설정이 있으면 된다 |
| APNs가 Worker의 요청을 받는다 | "APNs에 닿는지 보기" 1 | 된다. 키가 없어도 된다 |
| 내 폰에 서버 알림이 온다 | "APNs에 닿는지 보기" 2 | 키를 넣고 정기 실행을 켠 뒤 |
| 내 계정으로만 로그인된다 | 8번 뒤 앱에서 로그인. 다른 Apple 계정은 거절된다 | 서버 로그인 배포 뒤 |
| Services ID와 돌아올 주소 | 4번 | 된다. 웹은 staging에 올라가 있다 |
| 웹에서 내 계정으로만 로그인된다 | 아래 "웹 로그인 켜기" | 4번과 8번 뒤 |

## 남은 구현

아래 순서로 한 PR씩 붙인다. 앞의 것이 끝나야 뒤의 것을 확인할 수 있다.

| 조각 | 이슈 | 필요한 값 | 먼저 있어야 하는 것 |
| --- | --- | --- | --- |
| 1. 서버: identity token 검증, 서명 토큰 세션, `BACKUP_TOKEN` | #18 | 번들 id, Services ID, Team ID, `OWNER_APPLE_SUB`, `SESSION_SECRET`, `BACKUP_TOKEN` | 없음. 로컬에서 테스트 키로 먼저 만든다. 자세한 규칙은 아래 "조각 1의 규칙" |
| 2. 앱: 로그인 화면과 staging 빌드 | #18 | Team ID, 2번 App ID | 1, 로그인 시안 확인 |
| 3. staging에서 업로드, 삭제, 복구, 백업 확인 | #18 | STAGING.md의 값 | 1, 2 |
| 4. 서버와 앱: `devices` 테이블, 기기 토큰과 APNs 환경 등록, 알림 설정 보내기 | #20 | 2번의 Push Notifications | 1 |
| 5. 서버: APNs 발송(`ApnsSender`). 코드는 있고, staging에서 닿는지 보는 것은 아래 "APNs에 닿는지 보기" | #20 | `APNS_PRIVATE_KEY`, `APNS_KEY_ID`, `APPLE_TEAM_ID` | 4 |
| 6a. 웹: Pages에 staging 배포, `/api`를 Worker로 넘기는 Functions | #21 | 없음 | 1 |
| 6b. 소유자: Services ID와 돌아올 주소 만들기(4번) | #21 | 정했다: `com.pcwadarong.chaenpics.web`, `https://chaenpics-web-staging.pages.dev/login` | 6a. 소유자가 Apple 사이트에서 할 일만 남았다 |
| 6c. 웹: 로그인과 세션 쿠키, 로그아웃 | #21 | 위 두 값(`wrangler.jsonc`, `web/src/auth/appleId.ts`에 넣었다) | 코드는 있다. 실제 로그인은 6b 뒤 아래 "웹 로그인 켜기"로 확인한다 |

### 조각 1의 규칙

identity token은 아래를 모두 통과해야 받는다. 하나라도 어긋나면 401이다.

| 무엇 | 맞아야 하는 값 |
| --- | --- |
| 서명 | `https://appleid.apple.com/auth/keys`의 공개 키 가운데 토큰 머리의 `kid`와 같은 키. 키 목록은 캐시하고, 모르는 `kid`가 오면 한 번만 다시 받는다 |
| `iss` | `https://appleid.apple.com` |
| `aud` | 앱이면 번들 id `com.pcwadarong.chaenpics`, 웹이면 Services ID `com.pcwadarong.chaenpics.web`. 둘 밖의 값은 거절한다 |
| `exp` | 지금보다 뒤 |
| `nonce` | 앱과 웹이 로그인마다 새로 만들어 Apple 요청과 서버 요청에 같이 보내고, 서버가 토큰의 값과 대조한다. 앱과 웹 모두 SHA-256 값(16진수 소문자)을 Apple에 넘기므로 서버도 해시해서 비교한다. 토큰에는 해시만 들어 있어서, 토큰만 빼 간 사람은 원래 값을 모른다 |
| `sub` | `OWNER_APPLE_SUB`와 같음 |

세션 토큰은 이렇게 다룬다.

- **앱인지 웹인지를 토큰에 넣는다.** identity token의 `aud`로 정하고(번들 id면 앱, Services ID면 웹), 갱신할 때도 그대로 옮긴다. 그래서 웹 토큰은 늘 30일짜리이고 갱신하다 1년짜리가 되지 않는다.
- **두는 곳과 갱신이 다르다.** 앱은 Keychain에 두고 `Authorization` 헤더로 보내며, 남은 기간이 절반 아래(6개월)면 서버가 응답 헤더로 새 토큰을 준다. 웹은 쿠키라서, 남은 기간이 절반 아래(15일)면 서버가 `Set-Cookie`로 바꿔 준다. JS는 웹 토큰을 볼 수 없다.
- **웹 쿠키의 CSRF는 두 겹으로 막는다.** `SameSite=Strict`라 다른 사이트에서 시작한 요청에는 쿠키가 붙지 않고, 쓰기 요청(GET 밖)은 `Origin`이 웹의 주소와 같을 때만 받는다.
- **`BACKUP_TOKEN`은 `POST /backups` 하나만 통과한다.** 다른 경로에 보내면 401이다.

> **빼 간 identity token은 `exp` 안에 다시 쓸 수 있다.** `nonce`는 앱과 웹이 만들고 서버는 대조만 해서, 로그인 요청 하나(토큰과 원래 `nonce`)를 통째로 빼 간 사람은 토큰이 만료되기 전(10분 안팎)에 같은 요청을 다시 보내 세션을 받을 수 있다. 혼자 쓰는 앱이고 요청은 HTTPS로만 오가서 지금은 이대로 둔다. 필요해지면 서버가 `nonce`를 내주고 한 번 쓰면 지우는 방식으로 바꾼다.

## 웹 로그인 켜기 (6c를 머지한 뒤)

4번을 마치고, 앱으로 8번(`OWNER_APPLE_SUB`)까지 했다면 아래 순서다. 앱과 웹이 같은 Primary App ID라 같은 `sub`를 받아서, 8번을 웹에서 따로 하지 않는다.

1. api를 다시 배포한다. `env.staging.vars`의 `APPLE_SERVICES_ID`와 `WEB_ORIGIN`이 이때 들어간다. 배포는 `wrangler.staging.local.jsonc`를 읽으므로 먼저 다시 만든다(STAGING.md 6번). secret은 이미 들어 있어 `--secrets-file` 없이 배포한다.

   ```bash
   cd api
   npx wrangler login
   npm run staging:config     # CHAENPICS_STAGING_D1_ID, CHAENPICS_STAGING_BUCKET이 셸에 있어야 한다
   npx wrangler deploy --config wrangler.staging.local.jsonc --env staging
   ```

2. 웹을 다시 배포한다(STAGING.md 9번의 `npm run build`와 `pages deploy --branch main`). 끝나면 `npx wrangler logout`(STAGING.md 10번).
3. `https://chaenpics-web-staging.pages.dev`를 열어 로그인 화면이 뜨는지, "Apple로 로그인"으로 들어가 사진이 보이는지, 왼쪽 위 "로그아웃"을 누르면 로그인 화면으로 돌아오는지 본다.

| 보이는 것 | 뜻 |
| --- | --- |
| 창에 Apple의 `invalid_client`나 돌아올 주소 오류 | Services ID나 Return URLs가 4번과 다르다. 주소창이 `<해시>.` 주소가 아닌지도 본다 |
| "이 Apple 계정은 들어올 수 없어요" | `OWNER_APPLE_SUB`가 비었거나 다른 계정이다. 비었으면 8번을 tail을 띄운 채 웹에서 해도 된다. 앱과 같은 `sub`가 나와야 한다 |
| "로그인하지 못했어요 / 다시 눌러 주세요"가 계속 | api가 403 `origin_mismatch`를 준다. api를 다시 배포했는지 본다 |
| 버튼이 깨지거나 창이 열리지 않고, 브라우저 콘솔에 Content Security Policy 오류 | `web/public/_headers`가 Apple이 쓰는 출처를 막았다. 막힌 주소를 그 파일에 더하고 웹을 다시 배포한다 |

## APNs에 닿는지 보기 (조각 5 뒤)

APNs는 HTTP/2만 받는데, Worker의 `fetch`가 HTTP/2로 나가는지 Cloudflare 문서에는 적혀 있지 않다. 서버는 `fetch`로 보내도록 만들었다(`api/src/apns.ts`). 같은 방식을 쓰는 Worker용 라이브러리([`@fivesheepco/cloudflare-apns2`](https://www.npmjs.com/package/@fivesheepco/cloudflare-apns2))가 있고, Worker에서 APNs로 보냈다는 [커뮤니티 글](https://community.cloudflare.com/t/workers-fetch-and-http-2/389945)이 있지만 직접 확인한 것은 아니다. 그래서 키를 넣기 전에 아래 1을, 알림을 켜기 전에 2를 한다.

### 1. 키 없이 APNs가 받는지 보기

`api/staging/apns-probe/`는 바인딩도 secret도 없는 작은 Worker다. 서명 토큰 없이, 어디에도 없는 기기 토큰(0 64개)으로 sandbox와 production에 하나씩 보낸다. 알림은 어느 폰에도 가지 않고, staging의 DB와 버킷에도 닿지 않는다. `--remote`라 Cloudflare에서 돌고, 끄면 남는 것이 없다.

```bash
cd api
export WRANGLER_SEND_METRICS=false
npx wrangler login
npx wrangler dev --remote --config staging/apns-probe/wrangler.jsonc   # 이 창은 띄워 둔다
curl -s http://localhost:8787   # 다른 창에서
npx wrangler logout              # 확인한 뒤 dev를 끄고
```

| 응답 | 뜻 | 다음 |
| --- | --- | --- |
| `"http2_reached_apns": true`. 두 호스트 모두 JSON `reason`으로 답했다(보통 `403` `MissingProviderToken`, `400` `BadDeviceToken`일 수도 있다) | APNs가 요청을 읽고 답했다. HTTP/2로 닿는다 | 2로 간다 |
| `status: null`(연결이 끊김), JSON `reason`이 없는 답(HTML 본문 등) | HTTP/2로 닿지 못했다 | 멈추고 응답을 이슈 #20에 남긴다. 보내는 방식을 다시 정한다(맥이나 다른 서버가 대신 보내기 등) |

### 2. 내 폰으로 한 번 받기

1. Key ID(`2W2HAJ3XJR`)와 Team ID(`R829AGX289`)는 `api/wrangler.jsonc`의 `env.staging.vars`(`APNS_KEY_ID`, `APPLE_TEAM_ID`)에 이미 커밋했다. 둘 다 공개 값이다. 새 키로 바꾸면 여기서 고친다.
2. 7번대로 `APNS_PRIVATE_KEY`를 secret으로 넣는다. 세 값 중 하나라도 비면 서버는 알림을 판정만 하고 보내지 않는다.
3. 폰의 staging 앱에서 로그인하고, 설정 탭에서 알림을 허용하고 서버 알림을 켠다. 이때 `devices`에 이 폰이 등록된다.
4. 정기 실행을 켜는 것은 [STAGING.md](STAGING.md)의 순서(업로드와 삭제를 확인한 뒤)를 따른다. 켠 뒤 첫 실행에서 백업 기록이 없으면 백업 알림이 간다.
5. `npx wrangler tail --config wrangler.staging.local.jsonc --env staging`을 띄워 두고 실행 로그를 본다.

| 로그 | 뜻 |
| --- | --- |
| `알림: 보냄 [backup_due] ...`, 폰에 "백업할 때예요" | 된다 |
| `보낼 곳 없음 [...]` | 세 값 중 하나가 비었거나, 그 종류를 켠 기기가 없다 |
| `알림 보내기 실패(..., 기기 <id>): APNs 403 InvalidProviderToken` | Key ID, Team ID, 키 셋이 서로 맞지 않는다 |
| `알림 보내기 실패(..., 기기 <id>): APNs에 닿지 못했어요(...)` | 1이 실패한 것과 같다 |
| `받을 수 없어 없앤 기기 1대` | APNs가 410으로 답했다. 앱을 지웠거나 토큰이 바뀌었다. 다시 설치한 앱은 로그인하면 새로 등록된다 |
| `알림 보내기 실패(..., 기기 <id>): APNs 400 BadDeviceToken` | 아래 함정을 본다 |

로그에는 기기 id만 나오고 기기 토큰, 서명 토큰, 키는 나오지 않는다.

> **`BadDeviceToken`이 계속 나오면 앱의 `apns_env`가 엇갈린 것이다.** 앱의 `apns_env`는 빌드 설정 `CHAENPICS_APNS_ENVIRONMENT`를 손으로 맞춘 값이다. TestFlight로 올리며 이 값을 `production`으로 바꾸지 않으면(또는 반대) APNs가 `BadDeviceToken`으로 거절하고 알림이 오지 않는다. 서버는 이 답으로 기기 줄을 지우지 않고 매 실행 로그만 남긴다(지우면 앱이 다시 등록하지 않아 영영 끊긴다). 이 로그가 보이면 빌드 설정을 고쳐 다시 설치하고, 설정 탭에서 서버 알림을 껐다 켜서 다시 등록한다.

## 기기 줄 직접 지우기 (폰을 잃어버렸을 때)

로그인이 풀린 폰도 기기 토큰은 살아 있어서 서버 알림을 계속 받는다(`api/README.md` "기기"). 알림 문구는 종류, 장 수, 지난 날수뿐이다. 폰을 잃어버렸으면 `SESSION_SECRET`을 바꾼 뒤 그 폰의 줄을 지운다. 기기 토큰은 보지 않고 id와 등록 시각으로 고른다.

```bash
cd api
npx wrangler login
npx wrangler d1 execute chaenpics-staging --remote --config wrangler.staging.local.jsonc --env staging \
  --command "SELECT id, apns_env, updated_at FROM devices"
npx wrangler d1 execute chaenpics-staging --remote --config wrangler.staging.local.jsonc --env staging \
  --command "DELETE FROM devices WHERE id = '<잃어버린 폰의 id>'"
npx wrangler logout
```

남은 폰은 다시 로그인하면 새로 등록된다. 어느 줄이 잃어버린 폰인지 모르면 모두 지워도 된다. 사진이 아니라 보낼 곳이다.
