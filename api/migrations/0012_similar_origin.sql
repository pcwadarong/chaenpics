-- 묶음을 누가 정했는지. auto는 폰이 계산해 올린 묶음, manual은 사용자가 직접 만들었거나 풀기, 대표 바꾸기, 한 장 빼기로 손댄 묶음이다.
-- 폰이 다시 계산해 올려도 manual 묶음은 지우지 않는다(routes/similar.ts). 있던 묶음은 모두 auto다.
-- 0013보다 번호가 앞이지만 늦게 들어왔다. 0013에 기대지 않아 어느 순서로 적용돼도 결과가 같다.
ALTER TABLE similar_groups ADD COLUMN origin TEXT NOT NULL DEFAULT 'auto' CHECK (origin IN ('auto', 'manual'));
