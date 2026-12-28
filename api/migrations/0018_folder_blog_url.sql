-- 여행 폴더의 블로그 글 주소(docs/PLAN.md "여행 폴더의 블로그 글"). 칸만 더하고 있는 값은 바꾸지 않는다.
-- 비어 있으면 글이 없다. 붙이기는 `여행` 바로 아래 폴더에만 되고, 여행 밖으로 나간 폴더도 값은 그대로 둔다.
ALTER TABLE folders ADD COLUMN blog_url TEXT;
