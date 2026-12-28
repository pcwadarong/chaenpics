-- 폴더 지우기(docs/PLAN.md "폴더 지우기"). 폴더 줄은 지우지 않고 남긴다.
-- 휴지통 사진과 그 아래 폴더가 이 줄을 가리키고(외래 키), 위 폴더를 따라 올라갈 길이 끊기면 안 된다.

-- 지운 시각. 있으면 목록, 옮기기, 새 사진, 새 하위 폴더에서 이 폴더를 없는 것으로 본다.
ALTER TABLE folders ADD COLUMN deleted_at TEXT;
-- "안의 것까지 휴지통으로"의 변경 id. 같은 값을 가진 폴더가 휴지통의 폴더 한 칸이다.
-- 폴더만 지운 폴더와 빈 폴더는 비어 있다(휴지통에 보이지 않는다).
ALTER TABLE folders ADD COLUMN trash_change_id TEXT;
CREATE INDEX folders_trash_change ON folders (trash_change_id) WHERE trash_change_id IS NOT NULL;

-- 이름 겹침은 살아 있는 폴더끼리만 본다. 버린 "제주"가 있어도 같은 자리에 "제주"를 새로 만들 수 있다.
-- 인덱스만 바꾸고 데이터는 건드리지 않는다(소유자 허락 2026-12-29: AGENTS.md 0-5 "추가만"의 예외).
DROP INDEX folders_sibling_name;
CREATE UNIQUE INDEX folders_sibling_name ON folders (ifnull(parent_id, ''), name) WHERE deleted_at IS NULL;
