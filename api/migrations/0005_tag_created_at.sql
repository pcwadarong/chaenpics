-- 태그를 만든 시각(초까지만 있는 UTC). 정리 화면이 "만든 지 30일이 지났는데 5장 미만인 임시 태그"를 지울지 묻는 데 쓴다.
--
-- 이미 있는 태그는 비워 둔다. 칸을 더한 시각으로 채우면 오래 쓰던 임시 태그도 30일 뒤에 지우라고 권하게 되는데,
-- 그 태그를 언제 만들었는지는 알 수 없다. 앱(ios/Chaenpics/Data/Tag.swift의 needsCleanup)도 빈 태그는 묻지 않는다.
-- 새 태그는 POST /tags가 채운다. 사람과 반려동물은 정리 대상이 아니라 채우지 않는다.
ALTER TABLE tags ADD COLUMN created_at TEXT;
--
-- 임시 태그를 남기고 지운 기록은 표를 새로 만들지 않고 person_changes(0004)에 action 'keep', 'remove_tags'로 남긴다.
-- 없앤 태그를 되살리는 SQL(src/people.ts의 personWrites)과 revision을 그대로 쓸 수 있어서다.
