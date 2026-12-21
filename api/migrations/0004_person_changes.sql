-- 인물 탭의 변경 기록(src/people.ts). 얼굴에 이름 붙이기와 합치기는 이 기록으로 되돌린다.
--
-- 사진에 붙은 태그는 photo_changes에 같은 change_id로 남고, 여기에는 사진 밖의 것만 남는다.
-- 사람(tags), 얼굴의 사람(faces.tag_id), 인물 탭에서 숨긴 것(dismissed_suggestions)이다.
-- before_json과 after_json은 photo_changes처럼 테이블 이름 아래에 행의 id마다 값을 담고, 없는 행은 null이다.
-- 이름 바꾸기와 숨기기도 한 줄씩 남는다. 되돌리지는 않고, 나눠 받는 목록의 revision(src/page.ts)을 바꾸려고 남긴다.
-- 기록은 사람이나 얼굴이 없어진 뒤에도 남아야 해서 외래 키로 묶지 않는다.
CREATE TABLE person_changes (
  change_id TEXT PRIMARY KEY NOT NULL,
  action TEXT NOT NULL,
  -- 이름 붙이기와 합치기는 얼굴과 사진이 속하게 된 사람, 이름 바꾸기는 그 사람. 숨기기는 비어 있다.
  tag_id TEXT,
  before_json TEXT NOT NULL CHECK (json_valid(before_json)),
  after_json TEXT NOT NULL CHECK (json_valid(after_json)),
  changed_at TEXT NOT NULL,
  undone_at TEXT
);

CREATE INDEX person_changes_undone ON person_changes (undone_at) WHERE undone_at IS NOT NULL;
