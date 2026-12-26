-- 이 DB가 어느 환경(local, staging, prod)의 것인지 적는 이름표. 추가만 하는 마이그레이션이다(소유자 허락 2026-12-26).
--
-- 휴지통 비우기는 시작할 때 이 값과 버킷의 meta/environment 파일을 견주고, 다르면 아무것도 맡거나 지우지 않는다(src/jobs/purgeTrash.ts).
-- staging DB에 prod 버킷이 묶이면 같은 키의 진짜 원본을 지울 수 있어서다.
--
-- 값은 넣지 않는다. 마이그레이션은 어느 환경에 적용되는지 모른다. 로컬은 시드(seed/run.ts)가, staging과 prod는 소유자가 손으로 한 줄 넣는다(docs/STAGING.md 12번).
-- API는 이 표를 읽기만 한다. 그래서 이름이 정해진 값인지는 CHECK가 아니라 비우기가 본다(0001_init.sql의 CHECK 규칙).
--
-- 한 줄만 두고, 한 번 넣은 값은 바꿀 수 없다. id는 늘 1이고, 줄이 있으면 새로 넣는 것(INSERT OR REPLACE 포함)과 고치는 것을 트리거가 막는다.
-- 줄을 없애는 것은 막지 않는다. 없으면 비우기가 멈출 뿐이라 안전한 쪽이고, 소유자가 잘못 넣은 값을 바로잡을 길로 남긴다.
CREATE TABLE environment (
  id INTEGER PRIMARY KEY NOT NULL CHECK (id = 1),
  name TEXT NOT NULL
);

CREATE TRIGGER environment_written_once BEFORE INSERT ON environment
WHEN EXISTS (SELECT 1 FROM environment)
BEGIN
  SELECT RAISE(ABORT, 'environment name is written once');
END;

CREATE TRIGGER environment_fixed BEFORE UPDATE ON environment
BEGIN
  SELECT RAISE(ABORT, 'environment name is written once');
END;
