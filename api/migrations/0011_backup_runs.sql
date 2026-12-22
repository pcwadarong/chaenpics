-- 맥의 백업(scripts/backup.sh)이 R2를 외장 디스크로 다 복사한 때. 마지막 백업 뒤 30일이 지나면 백업 알림을 보내려고 남긴다(src/jobs/notify.ts).
--
-- 복사가 성공했을 때만 한 줄씩 더한다. 고치거나 지우지 않아서, 언제 백업했는지가 그대로 남는다.
-- finished_at은 서버가 기록 요청을 받은 시각(UTC)이다. 스크립트는 복사가 끝나자마자 부르므로 끝난 시각으로 본다.
-- 맥의 시계를 믿지 않는 건, 시계가 앞서 있으면 미래 시각이 남아 백업 알림이 오래 오지 않기 때문이다.
CREATE TABLE backup_runs (
  id TEXT PRIMARY KEY NOT NULL,
  finished_at TEXT NOT NULL
);

CREATE INDEX backup_runs_finished_at ON backup_runs (finished_at);
