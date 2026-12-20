-- 나눠 받는 목록(src/page.ts)이 장마다 되돌린 기록의 수를 센다. 인덱스가 없으면 변경 기록 전체를 매번 읽는다.
CREATE INDEX photo_changes_undone ON photo_changes (undone_at) WHERE undone_at IS NOT NULL;
