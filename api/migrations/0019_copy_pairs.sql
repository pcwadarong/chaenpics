-- 찍은 날이 달라진 똑같은 사진(메신저로 받거나 다시 저장한 사본)의 짝. 폰이 찾아 올리고(routes/copies.ts) 정리 탭에서만 읽는다.
-- similar_groups에 새 origin을 더하지 않은 까닭: origin에 CHECK가 있어 표를 다시 만들어야 하고(추가만 규칙 위반),
-- 옛 앱과 웹이 그 묶음을 비슷한 사진으로 읽어 그리드에서 한 칸으로 접는다. 날짜가 다른 사진이 그리드에서 사라져 보인다.
--
-- 묶음이 아니라 두 장의 짝으로 둔다. 조금씩 올려도 짝마다 더하거나 고치기만 하면 되고, 자동 묶음 올리기와 서로 지울 일이 없다.
-- 여러 장을 하나로 잇는 일은 읽을 때 한다. photo_a가 photo_b보다 앞이라 같은 짝이 두 줄이 되지 않는다.
-- method는 찾은 방법과 기준값의 번호다. 앱은 읽을 때 어느 번호부터 볼지 정해서, 새 번호를 다 올린 뒤 옛 번호에만 남은 짝을 치운다.
--
-- photos를 외래 키로 묶지 않는다. D1은 외래 키를 지키므로, 묶으면 휴지통 비우기(jobs/purgeTrash.ts)가 사진 줄을 없앨 때 이 표에
-- 막혀 실패한다. 그 파일은 고치지 않는다. 완전히 지운 사진의 짝은 줄이 남고 읽을 때 사진과 이어 걸러진다.
CREATE TABLE copy_pairs (
  photo_a TEXT NOT NULL,
  photo_b TEXT NOT NULL,
  method INTEGER NOT NULL CHECK (method >= 1),
  distance REAL NOT NULL CHECK (distance >= 0),
  found_at TEXT NOT NULL,
  PRIMARY KEY (photo_a, photo_b),
  CHECK (photo_a < photo_b)
);

CREATE INDEX copy_pairs_photo_b ON copy_pairs (photo_b);
