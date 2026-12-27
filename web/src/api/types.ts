import { listPath } from "./client.ts";

/** `GET /folders`의 항목. 키는 api/README.md와 `library.json`의 것과 같다. */
export type Folder = {
  id: string;
  parent_id: string | null;
  name: string;
  sort_order: number;
  cover_photo_id: string | null;
  offline_pinned: boolean;
  updated_at: string;
};

/** `GET /photos`의 항목에서 화면과 내보내기가 쓰는 값. 목록에는 `exif_json`이 없다. */
export type Photo = {
  id: string;
  folder_id: string;
  /** 원본의 SHA-256(소문자 16진수). 내보낼 때 받은 원본과 맞춰 본다. */
  sha256: string;
  /** 원본의 저장 키. 확장자는 올릴 때 정한 것이라 내보내는 파일의 확장자로 쓴다. */
  r2_key: string;
  mime: string;
  bytes: number;
  width: number;
  height: number;
  duration_ms: number | null;
  kind: "photo" | "video" | "live" | "screenshot" | "screen_recording" | "film_scan";
  /**
   * 라이브 포토의 영상 키 `live/{영상의 sha256}.mov`. 라이브 포토가 아니거나 라이브를 끈 사진이면 `null`이다(api/src/photo.ts `toPhoto`).
   * 서버는 늘 주지만 목데이터에는 라이브 포토에만 있어서 비어 있을 수 있다.
   */
  live_video_key?: string | null;
  /** RAW와 JPEG를 함께 찍은 묶음 번호. 같은 번호의 사진은 앱의 그리드에서 한 칸이다. 혼자인 사진이면 `null`. */
  bundle_id: string | null;
  favorite: boolean;
  film_stock: string | null;
  roll_no: string | null;
  /** 초까지만 있는 UTC. `2026-10-02T14:30:00Z` */
  taken_at_original: string;
  taken_at_override: string | null;
  /** 찍은 곳의 UTC 기준 시차(분). */
  tz_offset: number;
  lat: number | null;
  lng: number | null;
  location_override: { lat: number; lng: number } | null;
  place_name: string | null;
  source: "photo_library" | "film_scan";
  file_name: string;
  imported_at: string;
  /**
   * 편집 내용. 서버가 정규화한 글자 그대로다(docs/PHOTO_EDIT.md 1-3). 편집이 없으면 `null`.
   * 서버는 늘 주지만 0016 전의 서버와 목데이터에는 없을 수 있다.
   */
  edit_json?: string | null;
  /** "새 사진으로 저장"으로 만든 사진이면 바탕 사진의 id. */
  edited_from_id?: string | null;
};

export type Tag = {
  id: string;
  kind: "person" | "pet" | "topic" | "occasion" | "mood";
  name: string;
  status: "fixed" | "temporary";
};

export type PhotoTag = { photo_id: string; tag_id: string };

/** 사진 메모(`target_kind: "photo"`, `target_id`는 사진 id)와 하루 메모(`"day"`, `target_id`는 `2026-10-02`). */
export type Memo = {
  id: string;
  target_kind: "photo" | "day";
  target_id: string;
  body: string;
  updated_at: string;
};

export type PhotoLink = { id: string; photo_id: string; url: string; label: string | null; app: string | null };

/** `GET /people/hidden`의 항목. 인물 탭에서 숨긴 사람은 `kind`가 `hidden_person`이고 `target_id`가 태그 id다. */
export type HiddenEntry = { kind: string; target_id: string };

export const FOLDERS = listPath<Folder>("/folders");
export const PHOTOS = listPath<Photo>("/photos");
export const TAGS = listPath<Tag>("/tags");
export const PHOTO_TAGS = listPath<PhotoTag>("/photo-tags");
export const MEMOS = listPath<Memo>("/memos");
export const LINKS = listPath<PhotoLink>("/links");
export const HIDDEN_PEOPLE = listPath<HiddenEntry>("/people/hidden");
