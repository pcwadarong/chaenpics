-- 서버가 보낸 알림. 같은 알림을 일주일에 한 번만 보내려고 남긴다(src/jobs/notify.ts).
--
-- 보낸 줄만 더한다. 고치거나 지우지 않아서, 언제 무엇을 보냈는지가 그대로 남는다.
-- kind는 알림의 종류다(blog_waiting). 값은 API가 정해서 CHECK를 걸지 않는다(0001_init.sql).
-- sent_at은 예약 실행이 잡힌 시각(UTC)이다. 실제로 돈 시각은 매번 몇 초씩 달라서, 그걸로 세면 일주일째 되는 날이 하루 밀린다.
-- photo_count는 보낼 때 센 장 수다. 알림 문구에 쓴 값을 나중에 확인할 수 있게 남긴다.
CREATE TABLE notification_sends (
  id TEXT PRIMARY KEY NOT NULL,
  kind TEXT NOT NULL,
  sent_at TEXT NOT NULL,
  photo_count INTEGER
);

CREATE INDEX notification_sends_kind_sent_at ON notification_sends (kind, sent_at);
