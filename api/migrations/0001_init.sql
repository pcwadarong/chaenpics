-- docs/PLAN.md 데이터 모델의 첫 스키마. 이 파일은 적용한 뒤 고치지 않고, 바뀌는 것은 새 파일로 더한다.
--
-- 시각은 UTC ISO 8601 문자열이고 true/false는 0/1이다.
-- kind, source, status처럼 값이 정해진 컬럼에는 CHECK를 걸지 않는다. SQLite는 CHECK를 바꾸려면
-- 테이블을 새로 만들어야 해서, 값을 하나 더할 때 "추가만 한다"는 규칙을 지킬 수 없다. 값은 API가 검사한다.
--
-- export_presets는 비워도 되는 컬럼이 #7에서 정해지므로 아직 만들지 않는다.

CREATE TABLE folders (
  id TEXT PRIMARY KEY NOT NULL,
  parent_id TEXT REFERENCES folders (id),
  name TEXT NOT NULL,
  sort_order INTEGER NOT NULL,
  cover_photo_id TEXT REFERENCES photos (id),
  offline_pinned INTEGER NOT NULL CHECK (offline_pinned IN (0, 1)),
  updated_at TEXT NOT NULL
);

-- SQLite의 UNIQUE는 null끼리 서로 다르다고 본다. 맨 위 폴더도 막히게 parent_id의 null을 빈 문자열로 바꿔 비교한다.
-- 앞뒤 공백과 한글 자모(NFC)는 SQLite가 맞출 수 없어서 API가 저장하기 전에 맞춘다.
CREATE UNIQUE INDEX folders_sibling_name ON folders (ifnull(parent_id, ''), name);

CREATE TABLE photos (
  id TEXT PRIMARY KEY NOT NULL,
  folder_id TEXT NOT NULL REFERENCES folders (id),
  sha256 TEXT NOT NULL UNIQUE,
  r2_key TEXT NOT NULL UNIQUE,
  thumb_sm_key TEXT NOT NULL,
  thumb_lg_key TEXT NOT NULL,
  mime TEXT NOT NULL,
  bytes INTEGER NOT NULL,
  width INTEGER NOT NULL,
  height INTEGER NOT NULL,
  duration_ms INTEGER,
  kind TEXT NOT NULL,
  favorite INTEGER NOT NULL CHECK (favorite IN (0, 1)),
  film_stock TEXT,
  roll_no TEXT,
  taken_at_original TEXT NOT NULL,
  taken_at_override TEXT,
  tz_offset INTEGER NOT NULL,
  lat REAL,
  lng REAL,
  location_override TEXT CHECK (json_valid(location_override)),
  place_name TEXT,
  source TEXT NOT NULL,
  source_asset_id TEXT,
  file_name TEXT NOT NULL,
  imported_at TEXT NOT NULL,
  exif_json TEXT,
  deleted_at TEXT
);

CREATE INDEX photos_folder_id ON photos (folder_id);

-- 새 사진이 들어올 폴더라서 시드가 없는 실제 DB에도 처음부터 있어야 한다. 앱은 이 id로 찾는다.
-- folders가 photos를 참조하므로 photos를 만든 뒤에 넣는다.
INSERT INTO folders (id, name, sort_order, offline_pinned, updated_at)
VALUES ('folder-inbox', '받은 편지함', 0, 0, strftime('%Y-%m-%dT%H:%M:%SZ', 'now'));

CREATE TABLE memos (
  id TEXT PRIMARY KEY NOT NULL,
  target_kind TEXT NOT NULL,
  -- 날짜 메모는 사진이 아니라 날짜를 가리켜서 외래 키로 묶을 수 없다.
  target_id TEXT NOT NULL,
  body TEXT NOT NULL,
  updated_at TEXT NOT NULL
);

CREATE INDEX memos_target ON memos (target_kind, target_id);

CREATE TABLE links (
  id TEXT PRIMARY KEY NOT NULL,
  photo_id TEXT NOT NULL REFERENCES photos (id),
  url TEXT NOT NULL,
  label TEXT,
  app TEXT
);

CREATE INDEX links_photo_id ON links (photo_id);

CREATE TABLE tags (
  id TEXT PRIMARY KEY NOT NULL,
  kind TEXT NOT NULL,
  name TEXT NOT NULL,
  status TEXT NOT NULL
);

CREATE TABLE photo_tags (
  photo_id TEXT NOT NULL REFERENCES photos (id),
  tag_id TEXT NOT NULL REFERENCES tags (id),
  PRIMARY KEY (photo_id, tag_id)
);

CREATE INDEX photo_tags_tag_id ON photo_tags (tag_id);

CREATE TABLE faces (
  id TEXT PRIMARY KEY NOT NULL,
  photo_id TEXT NOT NULL REFERENCES photos (id),
  tag_id TEXT REFERENCES tags (id),
  bbox TEXT NOT NULL CHECK (json_valid(bbox)),
  embedding BLOB NOT NULL
);

CREATE INDEX faces_photo_id ON faces (photo_id);
CREATE INDEX faces_tag_id ON faces (tag_id);

CREATE TABLE similar_groups (
  id TEXT PRIMARY KEY NOT NULL,
  stacked INTEGER NOT NULL CHECK (stacked IN (0, 1)),
  cover_photo_id TEXT NOT NULL REFERENCES photos (id)
);

CREATE TABLE similar_members (
  group_id TEXT NOT NULL REFERENCES similar_groups (id),
  photo_id TEXT NOT NULL REFERENCES photos (id),
  distance REAL NOT NULL,
  keep INTEGER NOT NULL CHECK (keep IN (0, 1)),
  PRIMARY KEY (group_id, photo_id)
);

CREATE INDEX similar_members_photo_id ON similar_members (photo_id);

CREATE TABLE dismissed_suggestions (
  kind TEXT NOT NULL,
  target_id TEXT NOT NULL,
  dismissed_at TEXT NOT NULL,
  PRIMARY KEY (kind, target_id)
);

-- 한 번의 작업이 바꾼 사진마다 한 줄. before_json과 after_json에는 바뀐 컬럼만 담는다.
-- 작업 전체를 한 줄에 담으면 사진이 많을 때 D1의 한 줄 크기 제한(2MB)에 걸린다.
-- 기록은 사진 행이 없어진 뒤에도 남아야 해서 photo_id를 외래 키로 묶지 않는다.
CREATE TABLE photo_changes (
  change_id TEXT NOT NULL,
  photo_id TEXT NOT NULL,
  action TEXT NOT NULL,
  before_json TEXT NOT NULL CHECK (json_valid(before_json)),
  after_json TEXT NOT NULL CHECK (json_valid(after_json)),
  changed_at TEXT NOT NULL,
  undone_at TEXT,
  PRIMARY KEY (change_id, photo_id)
);
