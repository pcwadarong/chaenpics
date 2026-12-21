-- 라이브 포토의 짧은 영상이 R2에 있는 키. 라이브 포토가 아니면 비어 있다.
-- 사진과 영상을 한 줄에 두어 한 장으로 다룬다(구글 포토, 네이버 마이박스와 같은 방식).
--
-- 키는 영상의 내용 해시로 정한다(`live/{sha256}.mov`). 원본(`originals/`)과 경로를 나눠서, 같은 영상을 따로 올린
-- 동영상 사진이 있어도 키를 함께 쓰지 않는다. 라이브 포토끼리는 같은 영상을 함께 쓸 수 있어 UNIQUE를 걸지 않는다.
-- 휴지통 비우기는 다른 사진이 같은 키를 쓰고 있으면 영상을 지우지 않는다(src/jobs/purgeTrash.ts).
ALTER TABLE photos ADD COLUMN live_video_key TEXT;

CREATE INDEX photos_live_video_key ON photos (live_video_key) WHERE live_video_key IS NOT NULL;
