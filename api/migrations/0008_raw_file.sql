-- RAW와 JPEG(또는 HEIC)를 함께 찍은 사진의 RAW 파일. 함께 찍지 않았으면 둘 다 비어 있다.
-- 라이브 포토의 영상처럼 한 줄에 두어 한 장으로 다룬다. 보이는 사진은 `r2_key`(JPEG)이고 RAW는 함께 보관한다.
--
-- 키는 RAW의 내용 해시로 정한다(`raw/{sha256}.{확장자}`). 원본(`originals/`)과 경로를 나눠서, 같은 RAW를 따로 올린
-- 사진이 있어도 키를 함께 쓰지 않는다. 같은 RAW를 쓰는 사진이 여럿일 수 있어 UNIQUE를 걸지 않는다.
-- `raw_bytes`는 내보내기가 받을 용량과 빈 공간을 미리 셀 때 쓴다. 해시는 키에 들어 있어 칸을 따로 두지 않는다.
ALTER TABLE photos ADD COLUMN raw_key TEXT;
ALTER TABLE photos ADD COLUMN raw_bytes INTEGER;

CREATE INDEX photos_raw_key ON photos (raw_key) WHERE raw_key IS NOT NULL;
