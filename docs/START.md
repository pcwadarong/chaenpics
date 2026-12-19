# 시작하기: 레포 세팅과 Claude Code 첫 요청

## 1. 준비물 (한 번만)

- Xcode 최신 버전, Xcode에 무료 Apple ID 로그인 (Settings › Accounts)
- Homebrew, Node 20 이상
- XcodeGen: `brew install xcodegen`

Apple Developer 유료 계정은 2단계(서버 올리기)부터 필요하다. 1단계는 없어도 된다.

## 2. 레포 만들기

1. GitHub에 private 레포 `chaenpics`를 만들고 맥에 clone한다.
2. 이 키트의 내용(AGENTS.md, CLAUDE.md, README.md, .gitignore, docs/)을 레포 루트에 복사한다.
3. 첫 커밋: `git add . && git commit -m "docs: 기획, 디자인, 작업 규칙"`
4. 레포 폴더에서 `claude`를 실행한다.

## 3. 왜 XcodeGen인가

Xcode 프로젝트 파일(.xcodeproj)은 사람이 읽기 어렵고, AI가 직접 고치다 깨지기 쉽다.
XcodeGen은 `ios/project.yml` 한 파일로 프로젝트를 만들어서 Claude Code가 파일·타깃(나중의 위젯 포함)을 안전하게 추가할 수 있다.
`.xcodeproj`는 생성물이라 커밋하지 않는다.

## 4. Claude Code 요청 순서

한 번에 하나씩, 결과를 시뮬레이터에서 확인하고 커밋한 뒤 다음으로 넘어간다.

### 요청 1. 앱 뼈대 + 목데이터 + 첫 세 화면

```
AGENTS.md, docs/PLAN.md, docs/DESIGN.md를 먼저 읽어줘. 환경은 local이야.

ios/에 XcodeGen(project.yml)으로 SwiftUI 앱 Chaenpics를 만들어줘. iOS 17 이상.
- docs/DESIGN.md 토큰을 Theme 하나로 정리하고, Pretendard·Orbit·Archivo Narrow를 번들해줘.
- PhotoRepository 프로토콜과 MockPhotoRepository를 만들어줘.
  목데이터는 JSON으로: PLAN의 폴더 구조(받은 편지함, 아카이브, 블로그 대기, 여행/2026.10 제주/1일차·2일차, 간직),
  사진 60장(단색 이미지로 생성), 태그, 인물, 메모, 필름 정보, 즐겨찾기, 묶음 하나.
- 화면: 하단 탭(폴더/정리/인물), 01 폴더 홈, 02 폴더 안, 03 사진 정보.
  레이아웃은 docs/mockups/Main, Folder, Viewer.dc.html을 참고해줘.
- 서버, PhotoKit, 로그인은 아직 연결하지 마.
시뮬레이터에서 빌드되는지 확인하고, 만든 파일 목록과 확인 방법을 알려줘.
```

### 요청 2. 선택 모드와 시트

```
02 폴더 안에 선택 모드를 붙여줘: 여러 장 선택, 이동·태그·즐겨찾기·내보내기·삭제.
옮기기 시트(docs/mockups/Move)와 내보내기 시트(Export)는 목데이터 위에서만 동작하게.
여러 장 작업은 AGENTS.md 0-6번대로 개수 확인 후 실행하고, 되돌리기 기록을 남겨줘.
```

### 요청 3. 로컬 서버

```
api/에 Cloudflare Worker(TypeScript, wrangler)를 로컬 모드로 만들어줘. 로그인·배포는 하지 마.
- D1 마이그레이션: PLAN의 데이터 모델 표 기준.
- seed/로 요청 1과 같은 목데이터를 채우는 스크립트.
- 라우트: 폴더·사진 목록, 메타 수정, 업로드 주소 발급(로컬 R2), 휴지통.
- jobs/purgeTrash.ts: 원본을 지우는 유일한 경로. AGENTS.md 0-2번 지켜줘.
- 라우트마다 테스트.
```

### 요청 4. 앱을 로컬 서버에 붙이기

```
HTTPPhotoRepository를 만들어서 앱이 localhost의 Worker를 쓰게 해줘.
Mock/HTTP는 빌드 설정으로 바꿀 수 있게. 로그인은 로컬에선 가짜로 통과.
```

### 그다음

정리 화면, 인물, 날짜별 보기, 검색, 필름 스캔 가져오기(시뮬레이터에 사진 파일을 끌어다 놓아 테스트) 순서로 하나씩.
실제 사진과 staging 서버는 PLAN의 2단계에서 시작한다.
