-- 휴지통 비우기(src/jobs/purgeTrash.ts)가 쓰는 표시와 기록.

-- 사용자가 "지금 비우기"를 확인한 시각. 있으면 30일을 기다리지 않는다. 복구하면 비운다.
ALTER TABLE photos ADD COLUMN purge_requested_at TEXT;
-- 지우는 중이라는 표시이자 맡은 실행의 id. 있으면 복구하거나 바꿀 수 없다.
-- 원본이 남아 있거나 지우기 시작한 적이 없는 것을 확인했을 때만 비운다. 그냥 비우면 원본이 없는 사진을 복구할 수 있다.
ALTER TABLE photos ADD COLUMN purge_run_id TEXT;
-- 마지막으로 표시한 시각. 표시를 풀어도 남겨서, 계속 실패하는 사진이 다른 사진을 밀어내지 않게 뒤로 보낸다.
ALTER TABLE photos ADD COLUMN purge_attempted_at TEXT;
-- 원본이 있는 것을 보고 지우기 시작한 시각. 원본이 없을 때, 이 값이 있으면 앞 실행이 지운 것이고
-- 없으면 처음부터 없던 것(엉뚱한 버킷에 연결된 경우 등)이라 사진 정보를 지우지 않는다.
ALTER TABLE photos ADD COLUMN purge_erasing_at TEXT;
-- 마지막 실행이 다 지우지 못한 이유.
ALTER TABLE photos ADD COLUMN purge_error TEXT;

CREATE INDEX photos_deleted_at ON photos (deleted_at) WHERE deleted_at IS NOT NULL;

-- 다 지운 사진마다 한 줄. 사진 행이 없어진 뒤에 남는 기록이라 외래 키로 묶지 않는다.
CREATE TABLE purge_log (
  photo_id TEXT PRIMARY KEY NOT NULL,
  run_id TEXT NOT NULL,
  r2_key TEXT NOT NULL,
  bytes INTEGER NOT NULL,
  deleted_at TEXT NOT NULL,
  requested_at TEXT,
  purged_at TEXT NOT NULL
);
