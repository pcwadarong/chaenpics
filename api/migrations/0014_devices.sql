-- 서버 푸시를 받을 기기(#20, docs/APPLE.md "정한 것"의 기기 등록). 추가만 하는 마이그레이션이다(소유자 결정 2026-12-26).
--
-- id는 앱이 설치될 때 한 번 만든 UUID(소문자)다. 기기 토큰이 바뀌어도 같은 줄을 고친다.
-- apns_token은 APNs가 앱에 준 기기 토큰(16진수 소문자)이다. 같은 토큰은 한 줄만 둔다. 로그에 남기지 않는다.
-- apns_env는 그 토큰이 통하는 APNs다(sandbox, production). 다른 쪽으로 보내면 BadDeviceToken으로 거절된다.
-- 값은 API가 정해서 CHECK를 걸지 않는다(0001_init.sql).
-- notify_*는 설정 탭의 서버 알림을 켜고 끈 값(0, 1)이다. 이름 뒤쪽은 notification_sends.kind와 같다(backup은 backup_due).
-- updated_at은 서버가 마지막으로 등록을 받은 시각(UTC)이다.
-- 로그아웃하면 앱이 이 줄을 지운다. 사진이 아니라 보낼 곳이라 지워도 되돌릴 기록을 남기지 않는다.
CREATE TABLE devices (
  id TEXT PRIMARY KEY NOT NULL,
  apns_token TEXT NOT NULL UNIQUE,
  apns_env TEXT NOT NULL,
  notify_backup INTEGER NOT NULL,
  notify_blog_waiting INTEGER NOT NULL,
  updated_at TEXT NOT NULL
);
