-- 사진 편집(docs/PHOTO_EDIT.md 1-1). 추가만 하는 마이그레이션이다(소유자 허락 2026-12-27). 있는 줄의 값은 모두 NULL로 시작한다.
--
-- edit_json: 지금 보이는 편집. 서버가 정규화한 JSON 글자이고, 비어 있으면 원본 그대로다. 원본 파일은 바꾸지 않는다(AGENTS.md 0-4).
--   PATCH /photos로만 바꾸고 photo_changes에 남아 되돌릴 수 있다.
-- edited_from_id: "새 사진으로 저장"으로 만든 사진이면 바탕 사진의 id. 외래 키를 걸지 않는다. 걸면 휴지통 비우기가 바탕 사진의 줄을 지울 때 막힌다.
-- edit_save_id: "새 사진으로 저장" 한 번에 앱이 만든 UUID. 처음 기록할 때만 적고 바꾸지 않는다.
--   다시 보낸 POST /photos가 받은 사진이 이 저장으로 만든 것인지 앱이 가린다(PHOTO_EDIT.md 5절).
ALTER TABLE photos ADD COLUMN edit_json TEXT;
ALTER TABLE photos ADD COLUMN edited_from_id TEXT;
ALTER TABLE photos ADD COLUMN edit_save_id TEXT;
