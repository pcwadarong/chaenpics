-- 라이브 포토의 영상을 끈 시각. 비어 있으면 끄지 않은 것이다. 끈 사진은 목록과 하나 보기에서 보통 사진으로 나간다(src/photo.ts).
--
-- 끄기는 바로 지우지 않는다. 사진의 휴지통처럼 30일 동안은 다시 켜거나 되돌릴 수 있고, 30일이 넘으면
-- 휴지통 비우기(src/jobs/purgeTrash.ts)가 영상 파일만 지우고 live_video_key를 비운다. 사진의 원본과 썸네일은 그대로다.
-- 영상을 지운 뒤에도 이 칸은 남겨서, 영상이 없는 이유가 끄기였다는 것을 알 수 있다.
ALTER TABLE photos ADD COLUMN live_video_off_at TEXT;

CREATE INDEX photos_live_video_off_at ON photos (live_video_off_at) WHERE live_video_off_at IS NOT NULL;
